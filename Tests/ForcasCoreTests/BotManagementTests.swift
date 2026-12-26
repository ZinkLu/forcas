import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class BotManagementTests: XCTestCase {
  private func picture() throws -> OrcaBotPicture {
    try XCTUnwrap(
      OrcaBotPicture(
        png: Data([
          137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
          0, 0, 2, 0, 0, 0, 2, 0
        ])))
  }

  private func changed(_ avatar: String) -> JSONValue {
    [
      "id": "bot", "name": "East bot", "agent": "claude", "folderWorkspaceId": "home",
      "avatar": .string(avatar), "avatarRevision": 2
    ]
  }

  func testPickerExcludesRetiredMascotAndShuffleChangesPicture() throws {
    XCTAssertEqual(OrcaBotMascot.choices.count, 19)
    XCTAssertFalse(OrcaBotMascot.choices.contains { $0.id == "S2" })
    var draft = BotAvatarDraft()
    XCTAssertFalse(draft.changed)
    draft.shuffle(current: "mascot:A1")
    let first = try XCTUnwrap(draft.mascot)
    XCTAssertNotEqual(first.avatar, "mascot:A1")
    draft.choose(try picture())
    XCTAssertEqual(draft.mascot, first, "Used if the new Bot cannot accept an upload")
    draft.shuffle()
    XCTAssertNil(draft.upload)
    XCTAssertNotEqual(draft.mascot, first)
  }

  func testUploadAndPresetUpdateOnlyTheOwningHostsLivePicture() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let store = try rig.store(rig.east)
    let root = rig.root.appending(path: "Assets/BotMascots")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let bytes = Data("Mascot".utf8)
    try bytes.write(to: root.appending(path: "A1.webp"))
    store.artwork = SidebarArtwork(
      cache: .init(directory: rig.root.appending(path: "cache")), resources: rig.root)
    await app.select(rig.east.chat)
    let other = app.snapshot.row(rig.west.bot)
    let bot = try XCTUnwrap(app.managedBot(rig.east.bot))
    let photo = try picture()
    var draft = BotAvatarDraft()
    draft.choose(photo)
    let uploaded = changed("upload:x")
    await rig.east.peer.on("bots.avatar.upload") { _ in ["bot": uploaded] }
    let saved = await app.saveAvatar(draft, for: bot)
    XCTAssertTrue(saved)
    XCTAssertEqual(app.selection, rig.east.chat)
    XCTAssertEqual(app.group?.header.icon, .bot(data: photo.png, avatar: "upload:x", color: "#b3dbf4"))
    XCTAssertEqual(app.snapshot.row(rig.west.bot), other)
    let cached = await store.artwork.bot(
      try XCTUnwrap(store.selectedBot), scope: try XCTUnwrap(store.currentIdentity), client: rig.east.peer)
    XCTAssertEqual(cached, photo.png)
    let reads = await rig.east.peer.calls.filter { $0.method == "bots.avatar.read" }
    XCTAssertTrue(reads.isEmpty)
    let mascot = changed("mascot:A1")
    await rig.east.peer.on("bots.update") { _ in ["bot": mascot] }
    draft.choose(try XCTUnwrap(OrcaBotMascot.choices.first))
    let set = await app.saveAvatar(draft, for: try XCTUnwrap(app.managedBot(rig.east.bot)))
    XCTAssertTrue(set)
    XCTAssertEqual(app.group?.header.icon, .bot(data: bytes, avatar: "mascot:A1", color: "#b3dbf4"))
    XCTAssertEqual(store.botAvatarData["bot"], bytes)
    XCTAssertEqual(app.snapshot.row(rig.west.bot), other)
    XCTAssertEqual(app.selection, rig.east.chat)
  }

  func testCreateWithAFileShowsTheUploadedPictureAsSoonAsTheBotOpens() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("status.get") { _ in ["runtimeId": "East", "capabilities": ["bots.create.v1"]] }
    try await rig.start()
    let store = try rig.store(rig.east)
    store.artwork = SidebarArtwork(cache: .init(directory: rig.root.appending(path: "cache")))
    let form = BotForm(in: rig.app)
    form.choose(host: rig.east.id)
    form.name = "Notes"
    let photo = try picture()
    form.avatar.choose(photo)
    let made = changed("mascot:A1")
    let saved = changed("upload:blue")
    await rig.east.peer.on("bots.create") { _ in ["bot": made] }
    await rig.east.peer.on("bots.avatar.upload") { _ in ["bot": saved] }
    await rig.east.peer.on("bots.list") { _ in ["bots": [saved]] }
    let bot = await form.create()
    XCTAssertEqual(bot?.avatar, "upload:blue")
    XCTAssertEqual(rig.app.selection, rig.east.chat)
    XCTAssertEqual(rig.app.group?.header.icon, .bot(data: photo.png, avatar: "upload:blue", color: "#b3dbf4"))
    XCTAssertNil(rig.app.error)
    let reads = await rig.east.peer.calls.filter { $0.method == "bots.avatar.read" }
    XCTAssertTrue(reads.isEmpty)
  }

  func testCreateUploadsAfterCommitAndFailureDoesNotRepeatCreation() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("status.get") { _ in ["runtimeId": "East", "capabilities": ["bots.create.v1"]] }
    try await rig.start()
    let form = BotForm(in: rig.app)
    form.choose(host: rig.east.id)
    form.name = "Notes"
    form.avatar.choose(try XCTUnwrap(OrcaBotMascot.choices.first))
    form.avatar.choose(try picture())
    let made = changed("mascot:A1")
    await rig.east.peer.on("bots.create") { _ in ["bot": made] }
    await rig.east.peer.on("bots.list") { _ in ["bots": [made]] }
    await rig.east.peer.on("bots.avatar.upload") { _ in throw OrcaRpcError.timeout }
    let bot = await form.create()
    XCTAssertEqual(bot?.id, "bot")
    XCTAssertNil(form.problem)
    XCTAssertEqual(rig.app.selection, rig.east.chat)
    XCTAssertTrue(rig.app.error?.contains("Bot created") == true)
    let writes = await rig.east.peer.calls.filter {
      ["bots.create", "bots.avatar.upload"].contains($0.method)
    }
    XCTAssertEqual(writes.map(\.method), ["bots.create", "bots.avatar.upload"])
    XCTAssertEqual(writes.first?.params?["avatar"], "mascot:A1")
    XCTAssertNil(writes.first?.params?["png"])
    XCTAssertEqual(writes.last?.params?["botId"], "bot")
  }

  func testDeleteActiveBotRetiresItsChatsDrawerAndAvatarAndOpensNextBot() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let store = try rig.store(rig.east)
    let item = try XCTUnwrap(app.managedBot(rig.east.bot))
    app.reorder(rig.west.bot, onto: .bot(source: "primary", bot: "bot", chat: nil))
    await app.select(rig.east.chat)
    store.botAvatarData["bot"] = Data([1])
    store.botItems.open("item", of: "bot")
    store.botItems.setPane(.items, of: "bot")
    store.navigation.botSession["bot"] = "daily"
    store.sessionStatuses["daily"] = .init(
      sessionId: "daily", workspaceId: "folder:home", agent: "claude", status: .attention, updatedAt: 9)
    app.announce(.init(rig.east.chat, canUndo: true, wasOpen: true))
    await rig.east.peer.on("bots.delete") { _ in ["deleted": true] }
    await rig.east.peer.on("bots.list") { _ in ["bots": []] }
    let deleted = await app.deleteBot(item)
    XCTAssertTrue(deleted)
    XCTAssertEqual(app.selection, rig.west.chat)
    XCTAssertNil(app.snapshot.row(rig.east.bot))
    XCTAssertNil(app.snapshot.row(rig.east.chat))
    XCTAssertNotNil(app.snapshot.row(rig.west.bot))
    XCTAssertNil(store.selectedBotId)
    XCTAssertNil(store.activeSessionId)
    XCTAssertTrue(store.activeBotChats.isEmpty)
    XCTAssertNil(store.outline.chats["bot"])
    XCTAssertFalse(store.outline.expanded.contains(.bot("bot")))
    XCTAssertNil(store.botAvatarData["bot"])
    XCTAssertNil(store.needsYouCounts["bot"])
    XCTAssertNil(store.sessionStatuses["daily"])
    XCTAssertNil(store.navigation.botSession["bot"])
    XCTAssertNil(store.botItems.openItem(of: "bot"))
    XCTAssertNil(app.closedChat)
    XCTAssertFalse(app.order.ids(.bots).contains(rig.east.bot.orderKey))
    let writes = await rig.east.peer.calls.filter { $0.method == "bots.delete" }
    XCTAssertEqual(writes.compactMap(\.params), [["botId": "bot"]])
    let other = await rig.west.peer.calls.filter { $0.method == "bots.delete" }
    XCTAssertTrue(other.isEmpty)
  }

  func testDeleteRefusalAndLateSuccessPreserveNewSelection() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let bot = try XCTUnwrap(app.managedBot(rig.east.bot))
    await app.select(rig.east.chat)
    await rig.east.peer.on("bots.delete") { _ in
      throw OrcaRpcError.rpcError(code: "invalid_argument", message: "Unsaved files")
    }
    let refused = await app.deleteBot(bot)
    XCTAssertFalse(refused)
    XCTAssertEqual(app.error, "Unsaved files")
    XCTAssertEqual(app.selection, rig.east.chat)
    XCTAssertNotNil(app.snapshot.row(rig.east.bot))
    await rig.east.peer.setDelay(method: "bots.delete", duration: .milliseconds(160))
    await rig.east.peer.on("bots.delete") { _ in ["deleted": true] }
    let removal = Task { await app.deleteBot(bot) }
    try await until { await rig.east.peer.calls.filter { $0.method == "bots.delete" }.count == 2 }
    await app.select(rig.west.session)
    let success = await removal.value
    XCTAssertTrue(success)
    XCTAssertEqual(app.selection, rig.west.session)
    XCTAssertEqual(app.mode, .projects)
    XCTAssertNil(app.previous[.bots])
  }

  func testLostDeleteReplyReconcilesFromTheHostWithoutResending() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    await rig.app.select(rig.east.chat)
    let item = try XCTUnwrap(rig.app.managedBot(rig.east.bot))
    await rig.east.peer.on("bots.delete") { _ in throw OrcaRpcError.timeout }
    await rig.east.peer.on("bots.list") { _ in ["bots": []] }
    let deleted = await rig.app.deleteBot(item)
    XCTAssertTrue(deleted)
    XCTAssertNil(rig.app.snapshot.row(rig.east.bot))
    XCTAssertNotEqual(rig.app.selection, rig.east.chat)
    let writes = await rig.east.peer.calls.filter { $0.method == "bots.delete" }
    XCTAssertEqual(writes.count, 1)
  }

  func testLocalDeletionNeverFallsBackToAnUnpairedSocket() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let target = CompanionTarget.bot(source: "primary", bot: "bot", chat: nil)
    let item = try XCTUnwrap(rig.app.managedBot(target))
    await rig.unix.on("pairing.createOffer") { _ in ["available": false] }
    let deleted = await rig.app.deleteBot(item)
    XCTAssertFalse(deleted)
    XCTAssertNotNil(rig.app.snapshot.row(target))
    XCTAssertEqual(rig.app.error, "Connect to Orca as the owner to manage Bots")
    let calls = await rig.unix.calls.map(\.method)
    XCTAssertTrue(calls.contains("pairing.createOffer"))
    XCTAssertFalse(calls.contains("bots.delete"))
  }

  func testDeletingLastBotLeavesNoStaleSession() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    await rig.unix.on("bots.list") { _ in ["bots": []] }
    await rig.west.peer.on("bots.list") { _ in ["bots": []] }
    await rig.app.primary.refreshBots()
    try await rig.store(rig.west).refreshBots()
    await rig.app.select(rig.east.chat)
    await rig.east.peer.on("bots.delete") { _ in ["deleted": true] }
    let bot = try XCTUnwrap(rig.app.managedBot(rig.east.bot))
    let deleted = await rig.app.deleteBot(bot)
    XCTAssertTrue(deleted)
    XCTAssertTrue(rig.app.snapshot.bots.isEmpty)
    XCTAssertNil(rig.app.selection)
    XCTAssertNil(rig.app.shownSession)
    XCTAssertNil(rig.app.previous[.bots])
    XCTAssertFalse(rig.app.busy)
  }
}
