import CryptoKit
import Foundation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

/// Finding a Worker on one host.
@MainActor
final class WorkerPlaceTests: XCTestCase {
  private func connected(_ client: MockWebSocketTransport) -> ForcasStore {
    let store = ForcasStore()
    store.connectionStatus = .liveWebSocket(endpoint: "wss://localhost")
    store.wsClient = client
    return store
  }

  private func link() throws -> WorkerLink {
    try XCTUnwrap(WorkerLink(address: "dispatch:d1", messageIds: ["mail"]))
  }

  private func serve(
    _ client: MockWebSocketTransport, location: JSONValue, opened: JSONValue? = nil, terminals: [String] = []
  ) async {
    await client.on("orchestration.partyLocation") { _ in location }
    await client.on("orchestration.partyOpen") { _ in
      guard let opened else { throw OrcaRpcError.rpcError(code: "worker_asleep", message: "Asleep") }
      return opened
    }
    await client.on("terminal.list") { params in
      let asked = params?["handles"]?.stringArrayValue ?? []
      let rows = terminals.filter(asked.contains).map { handle -> JSONValue in
        [
          "handle": .string(handle), "ptyId": "pty", "worktreeId": "w", "executionHostId": "local",
          "connected": true
        ]
      }
      return ["terminals": .array(rows)]
    }
  }

  func testAChatIsFoundWithoutStartingAnything() async throws {
    let client = MockWebSocketTransport()
    await serve(client, location: ["location": ["kind": "chat", "sessionId": "s", "worktreeId": "w"]])
    let place = try await connected(client).findWorker(try link())
    XCTAssertEqual(place, .chat(session: "s", worktree: "w"))
    let calls = await client.calls
    XCTAssertEqual(calls.map(\.method), ["orchestration.partyLocation"])
    XCTAssertEqual(calls.first?.params, ["address": "dispatch:d1", "messageIds": ["mail"]])
  }

  func testATerminalThatOrcaClosedIsResumedInANewOne() async throws {
    let client = MockWebSocketTransport()
    await serve(
      client, location: ["location": nil, "lost": "terminal"],
      opened: ["location": ["kind": "terminal", "handle": "term_b"]], terminals: ["term_b"])
    guard case .terminal(let terminal) = try await connected(client).findWorker(try link()) else {
      return XCTFail("It should be open again")
    }
    XCTAssertEqual(terminal.id, "term_b")
    let calls = await client.calls.map(\.method)
    XCTAssertEqual(calls, ["orchestration.partyLocation", "orchestration.partyOpen", "terminal.list"])
  }

  func testAHandleAloneIsNoProofOfATerminal() async throws {
    let client = MockWebSocketTransport()
    let known: JSONValue = ["location": ["kind": "terminal", "handle": "term_a"]]
    await serve(client, location: known, opened: known)
    let gone = try await connected(client).findWorker(try link())
    XCTAssertEqual(gone, .gone)

    await serve(client, location: known, terminals: ["term_a"])
    guard case .terminal = try await connected(client).findWorker(try link()) else {
      return XCTFail("A live terminal opens even when nothing can be resumed")
    }
  }

  func testAnotherServersWorkerIsLeftToThatServer() async throws {
    let client = MockWebSocketTransport()
    await serve(client, location: ["location": nil, "pairedServer": "env", "pairedServerFingerprint": "key"])
    guard case .elsewhere(let peer, handle: nil) = try await connected(client).findWorker(try link()) else {
      return XCTFail("It runs on another server")
    }
    XCTAssertEqual(peer.id, "env")
    XCTAssertEqual(peer.fingerprint, "key")
    await serve(
      client,
      location: [
        "location": [
          "kind": "terminal", "handle": "term_r", "environmentId": "env", "peerFingerprint": "key"
        ]
      ])
    let terminal = try await connected(client).findWorker(try link())
    XCTAssertEqual(terminal, .elsewhere(peer, handle: "term_r"))
    let calls = await client.calls.map(\.method)
    XCTAssertFalse(calls.contains("orchestration.partyOpen"))
  }

  func testAChatThatWasDeletedIsGone() async throws {
    let client = MockWebSocketTransport()
    await serve(client, location: ["location": nil, "lost": "chat"])
    let place = try await connected(client).findWorker(try link())
    XCTAssertEqual(place, .gone)
  }
}

/// A Worker in the middle column, on real stores and mock servers.
@MainActor
final class WorkerViewTests: XCTestCase {
  private nonisolated static func page(_ session: String, _ text: String) -> JSONValue {
    let message: JSONValue = [
      "itemId": .string(session + "-1"), "sequence": 1,
      "body": [
        "kind": "message", "role": "assistant", "blocks": [["type": "text", "text": .string(text)]]
      ]
    ]
    return ["page": ["sessionId": .string(session), "items": [message], "working": false, "fence": 1]]
  }

  /// East's project chat, with one Worker in a chat and one in a terminal.
  private func opened(_ rig: Rig) async throws -> ForcasStore {
    for peer in [rig.east.peer, rig.west.peer] {
      await peer.on("agentSession.history") { params in
        Self.page(
          params?["sessionId"]?.stringValue ?? "", "From " + (params?["sessionId"]?.stringValue ?? ""))
      }
    }
    await rig.east.peer.on("orchestration.sessionWorkers") { _ in
      func row(_ id: String, _ fields: [String: JSONValue]) -> JSONValue {
        let base: [String: JSONValue] = [
          "dispatchId": .string(id), "taskId": "t", "runId": "r", "title": .string("Do " + id),
          "agent": "codex", "state": "working", "liveness": "live", "host": "local", "worktreeId": "main",
          "startedAt": 1
        ]
        return .object(base.merging(fields) { _, new in new })
      }
      return ["workers": [row("chat", ["chatSessionId": "worker-chat"]), row("tty", ["paneKey": "t:1"])]]
    }
    try await rig.start()
    await rig.app.select(rig.east.session)
    let store = try rig.store(rig.east)
    try await until { store.chatReady && store.activeSessionId == "review-chat" }
    store.beginWorkerObservation(visit: UUID(), for: store.activeDraft)
    let feeds = try XCTUnwrap(store.chat.workerFeeds)
    try await until { feeds.sessionWorkers.workers.count == 2 }
    feeds.dock.accept(Self.dock)
    return store
  }

  private nonisolated static let dock: JSONValue = [
    "revision": 1, "currentOnly": true,
    "identities": [
      ["id": "1", "dispatchId": "chat", "state": "running"],
      ["id": "2", "dispatchId": "tty", "state": "running"]
    ],
    "rows": [
      [
        "id": "1", "dispatchId": "chat", "source": "review-chat", "name": "Atlas", "title": "Write tests",
        "state": "running", "agent": "codex"
      ]
    ]
  ]

  private func link(_ dispatch: String) throws -> WorkerLink { try XCTUnwrap(WorkerLink(dispatch: dispatch)) }

  private func texts(_ store: ForcasStore) -> [String] {
    store.chatItems.compactMap { if case .assistantMessage(let text, _) = $0.kind { text } else { nil } }
  }

  private func methods(_ server: PairedServer) async -> [String] { await server.peer.calls.map(\.method) }

  func testWorkerButtonPagesItsOwnHistoryWhileTheTailMoves() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let parent = store.activeDraft
    @Sendable func page(_ range: ClosedRange<Int>) -> JSONValue {
      let items = range.map { index -> JSONValue in
        let id = JSONValue.string("worker-\(index)")
        return [
          "sequence": .int(Int64(index)), "itemId": id,
          "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": id]]]
        ]
      }
      return [
        "sessionId": "worker-chat", "epoch": "worker", "items": .array(items),
        "window": ["oldest": ["epoch": "worker", "sequence": .int(Int64(range.lowerBound))]],
        "hasOlder": .bool(range.lowerBound > 1), "liveCursor": ["epoch": "worker", "sequence": 7]
      ]
    }
    await rig.east.peer.on("agentSession.history") { params in
      guard params?["sessionId"] == "worker-chat" else { return Self.page("review-chat", "Parent") }
      switch params?["cursor"]?["sequence"]?.intValue {
      case 5: return ["page": page(3...4)]
      case 3: return ["page": page(2...2)]
      case 2: return ["page": page(1...1)]
      default: return ["page": page(5...6)]
      }
    }
    await rig.app.openWorker(try link("chat"), source: rig.east.id)
    XCTAssertEqual(rig.app.shownSession, "worker-chat")
    let worker = store.activeDraft
    XCTAssertFalse(parent === worker)
    let stale = await store.loadEarlier(for: parent)
    XCTAssertFalse(stale)
    XCTAssertTrue(store.canLoadEarlier)
    await rig.east.peer.setDelay(sessionID: "worker-chat", duration: .milliseconds(150))
    let read = Task { await store.loadEarlier(for: worker) }
    try await until { await rig.east.peer.calls.contains { $0.params?["direction"] == "before" } }
    store.handleChatStreamFrame(
      ["type": "snapshot", "page": page(6...7)], expectedSessionId: "worker-chat")
    let loaded = await read.value
    XCTAssertTrue(loaded)
    XCTAssertEqual(store.chatItems.map(\.sequence), Array(3...7))
    await rig.east.peer.setDelay(sessionID: "worker-chat", duration: .zero)
    // A live revision can already have installed every item in a short older page.
    store.handleChatStreamFrame(
      ["type": "batch", "batch": ["items": page(2...2)["items"] ?? []]], expectedSessionId: "worker-chat")
    let advanced = await store.loadEarlier(for: worker)
    XCTAssertTrue(advanced, "An advancing cursor is progress even with no new row")
    XCTAssertTrue(store.canLoadEarlier)
    let first = await store.loadEarlier(for: worker)
    XCTAssertTrue(first)
    XCTAssertFalse(store.canLoadEarlier)
    XCTAssertEqual(store.presentedRows.map(\.id), (1...7).map { "worker-\($0)" })
    let calls = await rig.east.peer.calls.filter {
      $0.method == "agentSession.history" && $0.params?["sessionId"] == "worker-chat"
    }
    XCTAssertEqual(calls.map { $0.params?["direction"] }, ["tail", "before", "before", "before"])
    XCTAssertEqual(calls.compactMap { $0.params?["cursor"]?["sequence"]?.intValue }, [5, 3, 2])
    XCTAssertEqual(store.batchWindow.cursor?.sequence, 7)
    await rig.app.closeWorker()
    XCTAssertTrue(store.activeDraft === parent)
    XCTAssertEqual(texts(store), ["Parent"])
  }

  func testAWorkersChatReplacesItsParentAndBackRestoresTheDraft() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let app = rig.app
    let parent = store.activeDraft
    parent.text = "Unsent"
    parent.readingOffset = 120
    XCTAssertEqual(app.workers.running, 2)

    await app.openWorker(try link("chat"), source: rig.east.id)
    let view = try XCTUnwrap(app.workerView)
    XCTAssertEqual(view.content, .chat(session: "worker-chat"))
    XCTAssertEqual(view.title, "Write tests")
    XCTAssertEqual(view.worker?.name, "Atlas")
    XCTAssertEqual(view.host, "East")
    XCTAssertEqual(view.workspace, .init(host: "local", worktree: "main"))
    XCTAssertFalse(view.isReadOnly)
    XCTAssertEqual(app.selection, rig.east.session, "The sidebar stays on the parent")
    XCTAssertEqual(app.shownSession, "worker-chat")
    XCTAssertEqual(store.activeSessionId, "worker-chat")
    XCTAssertEqual(texts(store), ["From worker-chat"])
    XCTAssertNil(store.readOnlyReason)
    XCTAssertEqual(store.chatModelContext.agent, "codex")
    XCTAssertTrue(store.activeDraft.text.isEmpty)
    XCTAssertEqual(app.workers.workers.map(\.dispatchId).sorted(), ["chat", "tty"], "The list never blinks")
    XCTAssertEqual(app.workers.running, 2)
    let subscribed = await rig.east.peer.subscriptions.last { $0.method == "agentSession.subscribe" }
    XCTAssertEqual(subscribed?.params?["sessionId"], "worker-chat")

    await app.closeWorker()
    XCTAssertNil(app.workerView)
    XCTAssertNil(store.guest)
    XCTAssertEqual(app.selection, rig.east.session)
    XCTAssertEqual(store.activeSessionId, "review-chat")
    XCTAssertTrue(store.activeDraft === parent)
    XCTAssertEqual(store.activeDraft.text, "Unsent")
    XCTAssertEqual(store.activeDraft.readingOffset, 120)
    let calls = await methods(rig.east)
    XCTAssertFalse(calls.contains("agentSession.reveal"))
    XCTAssertFalse(calls.contains("terminal.focus"))
    XCTAssertFalse(calls.contains("orchestration.partyOpen"))
  }

  func testTheParentsWorkersStayListedWhileOneIsOpen() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    store.chat.observeWorkers(
      backgroundTasks: ["state": "monitoring", "workerDock": ["revision": "dock:1", "open": true]],
      roster: nil, newRow: false)
    await rig.app.openWorker(try link("chat"), source: rig.east.id)
    let dock = "orchestration.workerDockSubscribe"
    try await until {
      await rig.east.peer.emit(method: dock, result: Self.dock)
      return rig.app.workers.running == 2
        && rig.app.workers.workers.contains { $0.chatSessionId == "worker-chat" }
    }
    let party = await rig.east.peer.subscriptions.last { $0.method == dock }?.params?["party"]
    XCTAssertEqual(party, "orca_session_id:review-chat")

    let before = await methods(rig.east).filter { $0 == "orchestration.sessionWorkers" }.count
    await rig.east.peer.emit(
      method: "runtime.clientEvents.subscribe",
      result: ["type": "orchestrationSessionWorkersChanged", "sessionId": "review-chat"])
    try await until { await methods(rig.east).filter { $0 == "orchestration.sessionWorkers" }.count > before }

    await rig.app.closeWorker()
    XCTAssertNil(rig.app.parentWorkers)
  }

  func testTheParentsRowLeadsBackAndTabChangesLeaveTheWorkerAlone() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    await rig.app.openWorker(try link("chat"), source: rig.east.id)
    let tree = try XCTUnwrap(store.navigation.catalog?.workspaces.first)
    await store.loadProjectTabs(tree, replacing: true)
    XCTAssertEqual(store.activeSessionId, "worker-chat", "It has no tab there, and is not gone")
    XCTAssertNil(store.lastErrorMessage)
    await rig.app.select(rig.east.session)
    XCTAssertNil(rig.app.workerView)
    XCTAssertEqual(store.activeSessionId, "review-chat")
  }

  func testAHiddenWindowComesBackToTheWorker() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    await rig.app.openWorker(try link("chat"), source: rig.east.id)
    rig.app.setVisible(false)
    XCTAssertTrue(store.workspaceSuspended)
    rig.app.setVisible(true)
    try await until { !store.workspaceSuspended && store.chatReady }
    XCTAssertEqual(store.activeSessionId, "worker-chat")
    XCTAssertNotNil(rig.app.workerView)
    XCTAssertEqual(rig.app.selection, rig.east.session)
  }

  func testATerminalWorkerIsShownAsATerminal() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    _ = try await opened(rig)
    await rig.east.peer.on("orchestration.partyLocation") { _ in
      ["location": ["kind": "terminal", "handle": "tty"]]
    }
    await rig.east.peer.on("orchestration.partyOpen") { _ in
      ["location": ["kind": "terminal", "handle": "tty"]]
    }
    XCTAssertFalse(rig.app.showsTerminal)
    await rig.app.openWorker(try link("tty"), source: rig.east.id)
    XCTAssertEqual(rig.app.workerView?.terminal?.id, "tty")
    XCTAssertTrue(rig.app.showsTerminal)
    XCTAssertNil(rig.app.shownSession)
    XCTAssertNotNil(rig.app.terminalIdentity)
    XCTAssertEqual(rig.app.selection, rig.east.session)
    await rig.app.closeWorker()
    XCTAssertFalse(rig.app.showsTerminal)
    XCTAssertEqual(rig.app.shownSession, "review-chat")
  }

  func testWhatIsLeftOfAWorkerIsReadOnlyAndAsksTheHostNothingMore() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    await rig.east.peer.on("orchestration.partyLocation") { _ in ["location": nil, "lost": "terminal"] }
    await rig.east.peer.on("orchestration.partyOpen") { _ in ["location": nil, "lost": "terminal"] }
    await rig.east.peer.on("orchestration.workerRead") { _ in
      [
        "dispatchId": "tty", "source": "terminal", "warnings": [], "cursor": nil,
        "terminal": ["tail": ["", "``` swift", "ok", ""], "truncated": false]
      ]
    }
    let before = await methods(rig.east).filter { $0 == "agentSession.history" }.count
    await rig.app.openWorker(try link("tty"), source: rig.east.id)
    let view = try XCTUnwrap(rig.app.workerView)
    XCTAssertTrue(view.isReadOnly)
    XCTAssertEqual(view.session, store.activeSessionId)
    XCTAssertEqual(texts(store), ["````text\n``` swift\nok\n````"])
    XCTAssertEqual(store.readOnlyReason, "This worker has closed")
    XCTAssertFalse(store.canRetryHistory)
    XCTAssertFalse(store.canSubmitDraft)
    rig.app.setVisible(false)
    rig.app.setVisible(true)
    try await until { !store.workspaceSuspended && store.chatReady }
    XCTAssertEqual(texts(store).count, 1)
    let after = await methods(rig.east).filter { $0 == "agentSession.history" }.count
    XCTAssertEqual(after, before)
    XCTAssertNil(rig.app.workerClosing)
  }

  func testAWorkerOnAnotherServerOpensOnItsOwnConnection() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let key = Data(SHA256.hash(data: Data(repeating: rig.west.seed, count: 32))).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    await rig.east.peer.on("orchestration.partyLocation") { _ in
      ["location": nil, "pairedServer": "some-id-of-easts", "pairedServerFingerprint": .string(key)]
    }
    await rig.west.peer.on("orchestration.partyLocation") { _ in
      ["location": ["kind": "chat", "sessionId": "far-chat", "worktreeId": "main"]]
    }
    await rig.app.openWorker(try link("remote"), source: rig.east.id)
    XCTAssertEqual(rig.app.workerView?.source, rig.west.id)
    XCTAssertEqual(rig.app.workerView?.host, "West")
    let west = try rig.store(rig.west)
    XCTAssertTrue(rig.app.session === west)
    XCTAssertEqual(texts(west), ["From far-chat"])
    XCTAssertTrue(store.workspaceSuspended)
    XCTAssertEqual(rig.app.selection, rig.east.session)

    await rig.app.closeWorker()
    XCTAssertTrue(rig.app.session === store)
    XCTAssertEqual(store.activeSessionId, "review-chat")
    XCTAssertNil(west.activeSessionId, "The other host does not keep showing it")
  }

  func testThisMacsOwnIdsNameAServerButAnotherHostsDoNot() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    _ = try await opened(rig)
    let far: JSONValue = ["location": nil, "pairedServer": "West"]
    await rig.unix.on("orchestration.partyLocation") { _ in far }
    await rig.east.peer.on("orchestration.partyLocation") { _ in far }
    await rig.west.peer.on("orchestration.partyLocation") { _ in
      ["location": ["kind": "chat", "sessionId": "far-chat", "worktreeId": "main"]]
    }
    let record: JSONValue = [
      "dispatchId": "remote", "source": "transcript", "warnings": [],
      "transcript": [
        "messages": [["id": "m", "role": "assistant", "blocks": [["type": "text", "text": "Done"]]]]
      ]
    ]
    await rig.east.peer.on("orchestration.workerRead") { _ in record }
    await rig.app.openWorker(try link("remote"), source: rig.east.id)
    XCTAssertEqual(rig.app.workerView?.isReadOnly, true, "East's \"West\" can be any server")
    XCTAssertEqual(rig.app.workerView?.host, "East")
    XCTAssertEqual(texts(rig.app.session), ["Done"])
    await rig.app.openWorker(try link("remote"), source: "primary")
    XCTAssertEqual(rig.app.workerView?.content, .chat(session: "far-chat"))
    XCTAssertEqual(rig.app.workerView?.source, rig.west.id)
  }

  func testAFailureLeavesTheParentOnScreen() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    await rig.east.peer.on("orchestration.partyLocation") { _ in ["location": nil, "lost": "chat"] }
    await rig.east.peer.on("orchestration.workerRead") { _ in
      throw OrcaRpcError.rpcError(code: "worker_never_started", message: "claude is not installed")
    }
    await rig.app.openWorker(try link("broken"), source: rig.east.id)
    XCTAssertNil(rig.app.workerView)
    XCTAssertNil(rig.app.openingWorker)
    XCTAssertEqual(rig.app.error, "claude is not installed")
    XCTAssertEqual(store.activeSessionId, "review-chat")
    XCTAssertTrue(store.chatReady)

    try await rig.drop(rig.east)
    await rig.app.openWorker(try link("chat"), source: rig.east.id)
    XCTAssertNil(rig.app.workerView)
    XCTAssertEqual(rig.app.error, "Host unavailable")
  }

  func testKeepOpenStopsTheCountdownAndCanBeTriedAgain() async throws {
    let client = MockWebSocketTransport()
    let end = Date.now.addingTimeInterval(100)
    let closes: JSONValue = ["autoClose": ["kept": false, "closesAt": .string(end.ISO8601Format())]]
    await client.on("orchestration.workerAutoClose") { _ in closes }
    await client.on("orchestration.workerKeepOpen") { _ in throw OrcaRpcError.timeout }
    let feed = WorkerClosingFeed(.session("worker-chat"), client: client, interval: .milliseconds(20))
    defer { feed.stop() }
    feed.start()
    try await until { feed.closing.countdown() != nil }
    await feed.keepOpen()
    XCTAssertTrue(feed.failed)
    XCTAssertNotNil(feed.closing.countdown(), "It still closes")
    await client.on("orchestration.workerKeepOpen") { _ in ["autoClose": ["kept": true]] }
    await client.on("orchestration.workerAutoClose") { _ in ["autoClose": ["kept": true]] }
    await feed.keepOpen()
    XCTAssertFalse(feed.failed)
    XCTAssertEqual(feed.closing, .kept)
    let keep = await client.calls.last { $0.method == "orchestration.workerKeepOpen" }
    XCTAssertEqual(keep?.params, ["sessionId": "worker-chat", "keep": true])
  }

  func testAnOldHostIsAskedOnceAboutClosing() async throws {
    let client = MockWebSocketTransport()
    await client.on("orchestration.workerAutoClose") { _ in
      throw OrcaRpcError.rpcError(code: "method_not_found", message: "Unknown method")
    }
    let feed = WorkerClosingFeed(.terminal("t"), client: client, interval: .milliseconds(5))
    defer { feed.stop() }
    feed.start()
    try await until { await client.calls.count == 1 }
    try await Task.sleep(for: .milliseconds(40))
    let count = await client.calls.count
    XCTAssertEqual(count, 1)
    XCTAssertEqual(feed.closing, .never)
  }
}
