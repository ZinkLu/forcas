import Foundation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

/// Closing chats, the notice about it, and bringing one back.
@MainActor
final class ClosedChatTests: XCTestCase {
  /// The tabs of East's worktree or of its Bot's folder, as Orca keeps them.
  private final class Tabs: Sendable {
    private struct State {
      var open: [String]
      var closed: [String] = []
    }
    private let state: OSAllocatedUnfairLock<State>

    init(_ open: String...) { state = OSAllocatedUnfairLock(initialState: State(open: open)) }

    var rows: JSONValue {
      .array(
        state.withLock { $0.open }.map {
          [
            "type": "agent-session", "id": .string("tab-" + $0), "sessionId": .string($0), "agent": "codex",
            "title": .string($0)
          ]
        })
    }
    func has(_ session: String) -> Bool { state.withLock { $0.open.contains(session) } }
    func close(_ tab: String) {
      state.withLock { state in
        state.open.removeAll { "tab-" + $0 == tab }
        state.closed.append(String(tab.dropFirst(4)))
      }
    }
    func reopen() -> Bool {
      state.withLock { state in
        guard let last = state.closed.popLast() else { return false }
        state.open.append(last)
        return true
      }
    }
  }

  private func serve(_ tabs: Tabs, in worktree: String, on rig: Rig) async {
    let peer = rig.east.peer
    await peer.on("session.tabs.list") { params in
      guard params?["worktree"]?.stringValue == worktree else { throw OrcaRpcError.invalidResponse }
      return ["worktree": .string(worktree), "hostId": "local", "tabs": tabs.rows]
    }
    await peer.on("session.tabs.close") { params in
      tabs.close(params?["tabId"]?.stringValue ?? "")
      return ["closed": true, "retirementConfirmed": true]
    }
    await peer.on("session.tabs.reopenClosed") { _ in
      tabs.reopen() ? ["reopened": true, "tabId": "new"] : ["reopened": false]
    }
    await peer.on("agentSession.close") { _ in ["ok": true] }
    await peer.on("agentSession.history") { params in
      ["page": ["sessionId": params?["sessionId"] ?? "", "items": [], "working": false, "fence": 1]]
    }
  }

  private func calls(_ rig: Rig, _ method: String) async -> [[String: JSONValue]] {
    await rig.east.peer.calls.filter { $0.method == method }.map { $0.params ?? [:] }
  }

  func testAClosedChatComesBackWhereItWas() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let tabs = Tabs("review-chat", "second-chat")
    await serve(tabs, in: "main", on: rig)
    rig.app.start()
    try await until { rig.isLive(rig.east) && rig.rows(rig.east.id).tabs == 1 }
    await rig.app.loadChildren(rig.east.tree)
    await rig.app.select(rig.east.session)
    XCTAssertEqual(rig.app.closeStep, .tab(rig.east.session))
    try rig.store(rig.east).activeDraft.text = "Half a sentence"
    let closed = await rig.app.close(rig.east.session)
    XCTAssertTrue(closed)
    let sent = await calls(rig, "session.tabs.close")
    XCTAssertEqual(sent, [["worktree": "main", "tabId": "tab-review-chat", "reason": "user"]])
    XCTAssertEqual(rig.app.closedChat?.title, "Chat closed")
    XCTAssertEqual(rig.app.closedChat?.canUndo, true)
    XCTAssertEqual(rig.app.selection, rig.east.target(.chat("second-chat")))
    XCTAssertFalse(rig.app.snapshot.row(rig.east.session) != nil)
    XCTAssertEqual(try rig.store(rig.east).activeDraft.text, "")

    await rig.app.undoClose()
    let undone = await calls(rig, "session.tabs.reopenClosed")
    XCTAssertEqual(undone, [["worktree": "main"]])
    XCTAssertNil(rig.app.closedChat)
    XCTAssertNil(rig.app.error)
    XCTAssertEqual(rig.app.selection, rig.east.session)
    XCTAssertEqual(try rig.store(rig.east).activeSessionId, "review-chat")
    XCTAssertEqual(try rig.store(rig.east).activeDraft.text, "Half a sentence")
  }

  /// The notice is there at once, while a slow host still answers for the chat that comes next.
  func testUndoNeedNotWaitForTheNextChat() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let tabs = Tabs("review-chat", "second-chat")
    await serve(tabs, in: "main", on: rig)
    await rig.east.peer.setDelay(sessionID: "second-chat", duration: .seconds(3))
    rig.app.start()
    try await until { rig.isLive(rig.east) && rig.rows(rig.east.id).tabs == 1 }
    await rig.app.loadChildren(rig.east.tree)
    await rig.app.select(rig.east.session)
    let closing = Task { await rig.app.close(rig.east.session) }
    try await until { rig.app.closedChat != nil }
    XCTAssertEqual(rig.app.selection, rig.east.target(.chat("second-chat")))
    XCTAssertFalse(rig.app.busy)

    await rig.app.undoClose()
    XCTAssertNil(rig.app.error)
    XCTAssertEqual(rig.app.selection, rig.east.session)
    let closed = await closing.value
    XCTAssertTrue(closed)
    XCTAssertNil(rig.app.closedChat)
    XCTAssertEqual(rig.app.selection, rig.east.session, "the next chat comes too late")
    XCTAssertEqual(try rig.store(rig.east).activeSessionId, "review-chat")
  }

  func testUndoLeavesSomebodyWhoWentElsewhereAlone() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let tabs = Tabs("review-chat", "second-chat")
    await serve(tabs, in: "main", on: rig)
    rig.app.start()
    try await until { rig.isLive(rig.east) && rig.isLive(rig.west) && rig.rows(rig.east.id).tabs == 1 }
    await rig.app.loadChildren(rig.east.tree)
    await rig.app.select(rig.east.session)
    await rig.app.close(rig.east.session)
    await rig.app.select(rig.west.session)
    await rig.app.undoClose()
    XCTAssertEqual(rig.app.selection, rig.west.session)
    XCTAssertNotNil(rig.app.snapshot.row(rig.east.session))

    // Another client closed a tab after this one. Orca brings that one back.
    await rig.app.close(rig.east.session)
    tabs.close("tab-second-chat")
    await rig.app.undoClose()
    XCTAssertEqual(rig.app.error, "Couldn’t reopen this chat")
    XCTAssertFalse(tabs.has("review-chat"))
  }

  func testAChatWithoutAVerifiedTabStaysOpen() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await serve(Tabs(), in: "main", on: rig)
    rig.app.noticeTime = .milliseconds(80)
    rig.app.start()
    try await until { rig.isLive(rig.east) && rig.app.snapshot.row(rig.east.session) != nil }
    let store = try rig.store(rig.east)
    let row = OrcaBotChatRow(
      id: "review-chat", title: "Review", lastActivityAt: 0, lastAsked: nil, lastSaid: nil, home: false,
      closed: false, agent: "codex")
    store.outline.install([.init(chat: row)], tree: .init(host: "local", worktree: "main"))
    rig.app.rebuild()
    let closed = await rig.app.close(rig.east.session)
    XCTAssertFalse(closed)
    let sessions = await calls(rig, "agentSession.close")
    XCTAssertTrue(sessions.isEmpty)
    XCTAssertEqual(rig.app.error, "Couldn’t verify this chat tab")
    XCTAssertNotNil(rig.app.snapshot.row(rig.east.session))
    XCTAssertNil(rig.app.closedChat)
    await rig.app.undoClose()
    let undone = await calls(rig, "session.tabs.reopenClosed")
    XCTAssertTrue(undone.isEmpty)
    try await until { rig.app.closedChat == nil }
  }

  func testAClosedBotChatLeadsToMainChatWhichStays() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let tabs = Tabs("side-chat")
    let bots: JSONValue = [
      "bots": [
        [
          "id": "bot", "name": "forcass", "agent": "codex", "folderWorkspaceId": "home",
          "chatSessionId": "daily"
        ]
      ]
    ]
    await rig.east.peer.on("bots.list") { _ in bots }
    await rig.east.peer.on("bots.chatTree") { _ in
      let main: JSONValue = ["chatId": "daily", "origin": "home", "title": "Main", "lastActiveAt": 1]
      let side: JSONValue = ["chatId": "side-chat", "origin": "chat", "title": "Side", "lastActiveAt": 9]
      return ["botId": "bot", "chats": tabs.has("side-chat") ? [main, side] : [main]]
    }
    await serve(tabs, in: "folder:home", on: rig)
    rig.app.start()
    try await until { rig.isLive(rig.east) && rig.rows(rig.east.id).bots == 1 }
    let side = CompanionTarget.bot(source: rig.east.id, bot: "bot", chat: "side-chat")
    await rig.app.loadChildren(rig.east.bot)
    await rig.app.select(side)
    XCTAssertEqual(rig.app.selection, side)
    let store = try rig.store(rig.east)
    store.sessionStatuses["side-chat"] = OrcaSessionStatus.parse([
      "sessionId": "side-chat", "agent": "codex", "status": "working", "keepRunningOnClose": true
    ])
    let closed = await rig.app.close(side)
    XCTAssertEqual(store.sessionStatuses["side-chat"]?.status, .working)
    let ended = await calls(rig, "agentSession.close")
    XCTAssertTrue(ended.isEmpty)
    XCTAssertTrue(closed)
    let sent = await calls(rig, "session.tabs.close")
    XCTAssertEqual(sent, [["worktree": "folder:home", "tabId": "tab-side-chat", "reason": "user"]])
    XCTAssertEqual(rig.app.selection, rig.east.chat)
    XCTAssertFalse(rig.app.canClose(rig.east.chat))
    XCTAssertEqual(rig.app.closeStep, .window)
    let refused = await rig.app.close(rig.east.chat)
    XCTAssertFalse(refused)

    await rig.app.undoClose()
    XCTAssertNil(rig.app.error)
    XCTAssertEqual(rig.app.selection, side)
  }
}
