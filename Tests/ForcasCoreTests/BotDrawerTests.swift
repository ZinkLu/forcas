import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// The right column of a Bot's chat, on servers whose Bots have the same ids.
@MainActor
final class BotDrawerTests: XCTestCase {
  private func rig() async throws -> Rig {
    let rig = try await Rig()
    let capabilities: JSONValue = [
      "bots.items.v1", "bots.item-comment-question-id.v1", "bots.item-comment-request-id.v1"
    ]
    for (server, name) in [(rig.east, "East"), (rig.west, "West")] {
      await server.peer.on("status.get") { _ in
        ["runtimeId": .string(name), "capabilities": capabilities]
      }
      await server.peer.on("files.readDir") { _ in
        [
          "entries": [
            ["name": "AGENTS.md", "isDirectory": false], ["name": "MEMORY.md", "isDirectory": false],
            ["name": "notes", "isDirectory": true]
          ]
        ]
      }
      await server.peer.on("files.stat") { _ in ["size": 5, "isDirectory": false, "mtime": 1] }
      await server.peer.on("files.readChunk") { _ in
        ["contentBase64": .string(Data("hello".utf8).base64EncodedString()), "bytesRead": 5, "eof": true]
      }
      await server.peer.on("bots.items.owner.list") { _ in
        ["items": [ItemsHost.item(1, "working", at: 1)], "counts": ["working": 1]]
      }
    }
    try await rig.start()
    return rig
  }

  private func calls(_ server: PairedServer, _ method: String) async -> [[String: JSONValue]] {
    await server.peer.calls.filter { $0.method == method }.map { $0.params ?? [:] }
  }

  func testLocalBotUsesOwnerConnectionForQuestionsAndDrawer() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let offer = OrcaPairingOffer(
      endpoint: PairedServer.address(rig.movedPort), deviceToken: "fixture", publicKeyB64: "fixture")
    let code = try JSONEncoder().encode(offer).base64EncodedString()
    await rig.unix.on("pairing.createOffer") { _ in
      ["available": true, "pairingUrl": .string("orca://pair?code=" + code)]
    }
    var mac = pairedAnswers("Mac", project: "Site")
    mac["status.get"] = [
      "runtimeId": "mac", "capabilities": ["bots.items.v1", "bots.item-comment-question-id.v1"]
    ]
    mac["bots.chatTree"] = ["botId": "bot", "chats": [["chatId": "daily-chat", "origin": "home"]]]
    mac["agentSession.history"] = ["page": ["sessionId": "daily-chat", "items": [], "fence": 1]]
    for (method, reply) in mac {
      await rig.unix.on(method) { _ in reply }
      await rig.moved.on(method) { _ in reply }
    }
    let item = ItemsHost.asking(1, "e41")
    await rig.moved.on("bots.items.owner.show") { _ in ["item": item] }
    await rig.moved.on("bots.items.owner.list") { _ in ["items": [item]] }
    try await rig.start()
    await rig.app.select(.bot(source: "primary", bot: "bot", chat: "daily-chat"))
    let store = rig.app.primary
    store.beginWorkerObservation(visit: UUID(), for: store.activeDraft)
    let feeds = try XCTUnwrap(store.chat.workerFeeds)
    let state = await store.botQuestionState(for: "u1", in: feeds)
    let unixReads = await rig.unix.calls.filter { $0.method.hasPrefix("bots.items.owner.") }
    XCTAssertTrue(unixReads.isEmpty)
    XCTAssertTrue(store.botItems.access.canAnswer)
    let question = try XCTUnwrap(state?.question)
    XCTAssertEqual(question.text, "When?")
    XCTAssertEqual(question.decisions.first?.replies.map(\.label), ["Now", "Friday"])

    await rig.app.toggleFiles()
    await rig.app.showDrawer(.items)
    XCTAssertEqual(rig.app.drawerPane, .items)
    try await until { store.botItems.board(of: "bot")?.open.first?.id == "u1" }
    store.botItems.open("u1", of: "bot")
    try await until { store.botItems.page(of: "u1")?.question == question }

    await store.connectBestAvailable()
    XCTAssertEqual(store.connectionStatus, .liveWebSocket(endpoint: offer.endpoint))
    XCTAssertFalse(store.hasSavedPairingCredential)
    XCTAssertEqual(rig.app.drawerPane, .items)
  }

  func testABotsFolderOpensAndWhatOrcaWritesThereIsReadOnly() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.east.chat)
    XCTAssertFalse(rig.app.showingFiles)
    await rig.app.toggleFiles()
    XCTAssertTrue(rig.app.showingFiles)
    XCTAssertNil(rig.app.error)
    XCTAssertEqual(rig.app.files.visibleFiles.map(\.name), ["notes", "AGENTS.md", "MEMORY.md"])
    let folder = await calls(rig.east, "files.readDir").first
    XCTAssertEqual(folder?["worktree"], "folder:home")

    let files = rig.app.files.visibleFiles
    await rig.app.files.select(files[1])
    let generated = try XCTUnwrap(rig.app.files.document)
    XCTAssertEqual(generated.text, "hello")
    XCTAssertTrue(generated.isReadOnly)
    let saved = await rig.app.files.save(id: generated.id, text: "mine")
    XCTAssertFalse(saved)
    let writes = await calls(rig.east, "files.write")
    XCTAssertTrue(writes.isEmpty)
    await rig.app.files.select(files[2])
    XCTAssertEqual(rig.app.files.document?.isReadOnly, false)
  }

  func testTheColumnFollowsTheSelectedBotAndItsHost() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.east.chat)
    await rig.app.toggleFiles()
    await rig.app.select(rig.west.chat)
    XCTAssertTrue(rig.app.showingFiles)
    XCTAssertEqual(rig.app.files.visibleFiles.count, 3)
    let west = await calls(rig.west, "files.readDir")
    XCTAssertEqual(west.count, 1)
    // A project has its own folder, and its own idea of whether the column is open.
    await rig.app.select(rig.east.session)
    XCTAssertFalse(rig.app.showingFiles)
    XCTAssertNil(rig.app.drawerBot)
  }

  func testStickyNavigationKeepsTheWindowDrawerAndEachBotsPane() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let app = rig.app
    let items = try rig.store(rig.east).botItems
    await app.select(rig.east.chat)
    await app.toggleFiles()
    await app.showDrawer(.items)
    XCTAssertEqual(items.watched, "bot")

    app.didEnterNotch()
    XCTAssertNil(items.watched)
    XCTAssertNil(app.didLeaveNotch(inPanel: true, opening: rig.east.chat))
    await app.select(rig.west.chat)
    XCTAssertEqual(app.drawerPane, .files, "The other host has its own choice for the same Bot id")
    await app.changeMode(.projects)
    XCTAssertTrue(app.showingFiles)
    XCTAssertFalse(app.drawerVisible)
    XCTAssertFalse(app.files.isBound)

    // A reply can switch the small panel back to Bots while the window stays folded.
    app.didEnterNotch()
    let reply = try XCTUnwrap(app.didLeaveNotch(inPanel: true, opening: rig.east.chat))
    await app.select(reply)
    XCTAssertEqual(app.drawerPane, .items)
    XCTAssertNil(items.watched)
    app.didLeaveNotch()
    XCTAssertTrue(app.drawerVisible)
    XCTAssertEqual(items.watched, "bot")
    XCTAssertEqual(app.drawerPane, .items)

    app.closeFilesDrawer()
    app.didEnterNotch()
    app.didLeaveNotch()
    XCTAssertFalse(app.showingFiles)
    XCTAssertNil(items.watched)
    await app.toggleFiles()
    XCTAssertEqual(app.drawerPane, .items)
    XCTAssertEqual(items.watched, "bot")
  }

  func testFilesBindToTheNewSelectionWhenTheSmallPanelExpands() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let app = rig.app
    await app.select(rig.east.session)
    await app.toggleFiles()
    app.didEnterNotch()
    let reply = try XCTUnwrap(app.didLeaveNotch(inPanel: true, opening: rig.west.chat))
    await app.select(reply)
    XCTAssertFalse(app.files.isBound)
    let hiddenReads = await calls(rig.west, "files.readDir")
    XCTAssertTrue(hiddenReads.isEmpty)
    app.didLeaveNotch()
    XCTAssertTrue(app.drawerVisible)
    XCTAssertEqual(app.drawerPane, .files)
    try await until { app.files.visibleFiles.count == 3 }
    let reads = await calls(rig.west, "files.readDir")
    XCTAssertEqual(reads.count, 1)
    XCTAssertEqual(reads.first?["worktree"], "folder:home")
  }

  func testItemsAreReadOnlyWhileTheColumnShowsThem() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.east.chat)
    let items = try rig.store(rig.east).botItems
    XCTAssertEqual(items.access, .hidden)
    await rig.app.toggleFiles()
    XCTAssertEqual(items.access, .answers(namesRequest: true, skips: false))
    XCTAssertEqual(rig.app.drawerPane, .files)
    var lists = await calls(rig.east, "bots.items.owner.list")
    XCTAssertTrue(lists.isEmpty)

    await rig.app.showDrawer(.items)
    try await until { items.board(of: "bot")?.open.count == 1 }
    XCTAssertEqual(rig.app.drawerPane, .items)
    let other = await calls(rig.west, "bots.items.owner.list")
    XCTAssertTrue(other.isEmpty)

    let notice: JSONValue = ["type": "botsChanged", "kinds": ["items"], "botIds": ["bot"]]
    await rig.app.toggleFiles()
    await rig.east.peer.emit(method: "runtime.clientEvents.subscribe", result: notice)
    try await Task.sleep(for: .milliseconds(250))
    lists = await calls(rig.east, "bots.items.owner.list")
    XCTAssertEqual(lists.count, 1)

    await rig.app.toggleFiles()
    // Each Bot comes back to the side it was left on.
    XCTAssertEqual(rig.app.drawerPane, .items)
    try await until { await calls(rig.east, "bots.items.owner.list").count == 2 }
    await rig.east.peer.emit(method: "runtime.clientEvents.subscribe", result: notice)
    try await until { await calls(rig.east, "bots.items.owner.list").count == 3 }
    rig.app.setVisible(false)
    await rig.east.peer.emit(method: "runtime.clientEvents.subscribe", result: notice)
    try await Task.sleep(for: .milliseconds(250))
    lists = await calls(rig.east, "bots.items.owner.list")
    XCTAssertEqual(lists.count, 3)
  }

  func testALinkedFileOpensOnlyFromTheBotsOwnFolder() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("files.resolveTerminalPath") { params in
      switch params?["pathText"]?.stringValue {
      case "/srv/bots/b/notes/plan.md":
        ["worktree": "folder:home", "relativePath": "notes/plan.md", "exists": true, "isDirectory": false]
      case "/srv/bots/b/gone.md":
        ["worktree": "folder:home", "relativePath": "gone.md", "exists": false, "isDirectory": false]
      default: ["worktree": .null, "relativePath": .null, "exists": true, "isDirectory": false]
      }
    }
    await rig.app.select(rig.east.chat)
    await rig.app.toggleFiles()
    await rig.app.showDrawer(.items)
    let listed = await calls(rig.east, "files.readDir").count

    for path in ["../secrets", "~root/x", "C:x"] {
      let result = await rig.app.openLinkedFile(path)
      XCTAssertEqual(result, .outside, path)
    }
    let asked = await calls(rig.east, "files.resolveTerminalPath")
    XCTAssertTrue(asked.isEmpty)
    let elsewhere = await rig.app.openLinkedFile("/etc/hosts")
    XCTAssertEqual(elsewhere, .outside)
    XCTAssertNil(rig.app.files.document)
    let gone = await rig.app.openLinkedFile("/srv/bots/b/gone.md")
    XCTAssertNotNil(gone.problem)
    XCTAssertNotEqual(gone, .outside)

    let absolute = await rig.app.openLinkedFile("/srv/bots/b/notes/plan.md:12")
    XCTAssertEqual(absolute, .opened)
    XCTAssertEqual(rig.app.files.document?.path, ["notes", "plan.md"])
    rig.app.dismissPreview()
    let relative = await rig.app.openLinkedFile("notes/plan.md")
    XCTAssertEqual(relative, .opened)
    // The folder itself was not on screen.
    let after = await calls(rig.east, "files.readDir").count
    XCTAssertEqual(after, listed)
    await rig.app.showDrawer(.files)
    XCTAssertEqual(rig.app.files.visibleFiles.count, 3)
  }

  func testAnAnswerFromTheChatReachesTheHostOfTheBot() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("bots.items.owner.show") { _ in ["item": ItemsHost.asking(1, "e41")] }
    await rig.east.peer.on("bots.items.owner.comment") { _ in ["eventId": "e42"] }
    let store = try rig.store(rig.east)
    let question = BotItemQuestion(
      eventId: "e41", text: "When?",
      decisions: [.init(question: "When?", replies: [.init(label: "Now"), .init(label: "Friday")])])
    await store.answerItem("u1", question, [.init(picks: [0])])
    let sent = await calls(rig.east, "bots.items.owner.comment")
    XCTAssertEqual(sent.count, 1)
    XCTAssertEqual(sent.first?["text"], "Now")
    // This Mac is reached over its local socket only, where Orca takes Forcas for an Agent.
    await rig.app.primary.answerItem("u1", question, [.init(picks: [0])])
    XCTAssertEqual(rig.app.primary.botItems.answer(to: question, of: "u1"), .failed(.offline))
    let local = await rig.unix.calls.filter { $0.method.hasPrefix("bots.items.owner") }
    XCTAssertTrue(local.isEmpty)
  }

  /// Agents link files by whole paths, by paths of the project, and with a line.
  func testAPathInAMessageOpensFromTheFolderOfItsChat() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.east.session)
    for path in ["/etc/hosts", "../secrets", "/srv/application/a.md", "/srv/app"] {
      await rig.app.openPath(path)
      XCTAssertEqual(rig.app.error, "This file is outside the folder", path)
      XCTAssertNil(rig.app.files.document, path)
      rig.app.error = nil
    }
    for path in ["/srv/app/Sources/App.swift:12", "Sources/App.swift", "./Sources/App.swift:3:4"] {
      await rig.app.openPath(path)
      XCTAssertNil(rig.app.error, path)
      XCTAssertEqual(rig.app.files.document?.path, ["Sources", "App.swift"], path)
      rig.app.dismissPreview()
    }

    // In the chat of a Bot, only the host says what lies in the folder of the Bot.
    await rig.east.peer.on("files.resolveTerminalPath") { _ in
      ["worktree": .null, "relativePath": .null, "exists": true, "isDirectory": false]
    }
    await rig.app.select(rig.east.chat)
    await rig.app.openPath("/etc/hosts")
    XCTAssertNotNil(rig.app.error)
    XCTAssertNil(rig.app.files.document)
  }
}
