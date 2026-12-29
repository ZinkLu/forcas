import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class SessionRenameTests: XCTestCase {
  private let key = OrcaWorkspace.Key(host: "local", worktree: "main")

  private func processes(_ title: String) -> JSONValue {
    [
      "worktrees": [
        [
          "worktreeId": "main", "hostId": "local", "projectId": "github:team/App",
          "displayName": "main", "path": "/srv/app",
          "agents": [
            [
              "orcaSessionId": "review-chat", "address": "orca_session_id:review-chat", "agentType": "codex",
              "conversationName": .string(title), "state": "working"
            ]
          ]
        ]
      ]
    ]
  }

  func testProjectRenameUpdatesSelectionBackgroundAndBothIndexesWithoutOpeningAnotherChat() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let east = rig.east
    let store = try rig.store(east)
    await app.select(east.session)
    let draft = store.activeDraft
    draft.text = "Keep this"
    let item = try XCTUnwrap(app.renameItem(for: east.session))
    XCTAssertEqual(item.title, "Review")
    XCTAssertFalse(item.accepts(" \n"))
    await east.peer.on("agentSession.rename") { _ in ["name": "Server name", "applied": true] }
    let saved = processes("Server name")
    await east.peer.on("worktree.ps") { _ in saved }
    let problem = await app.rename(item, to: "  Server   name  ")
    XCTAssertNil(problem)
    XCTAssertEqual(app.selected?.title, "Server name")
    XCTAssertEqual(store.navigation.currentTabs.first?.title, "Server name")
    XCTAssertEqual(store.navigation.worktree?.sessions.first?.title, "Server name")
    XCTAssertEqual(store.navigation.catalog?.workspaces.first?.sessions.first?.title, "Server name")
    XCTAssertEqual(app.snapshot.row(rig.west.session)?.title, "Review")
    XCTAssertTrue(store.activeDraft === draft)
    XCTAssertEqual(draft.text, "Keep this")
    let calls = await east.peer.calls.filter { $0.method == "agentSession.rename" }
    XCTAssertEqual(calls.map(\.params), [["sessionId": "review-chat", "name": "Server   name"]])

    await app.select(rig.west.session)
    let next = processes("External")
    await east.peer.on("worktree.ps") { _ in next }
    await store.reloadWorkspaces(metadata: false)
    try await until { app.snapshot.row(east.session)?.title == "External" }
    XCTAssertEqual(store.outline.tabs[key]?.first?.title, "External")
    XCTAssertEqual(app.selection, rig.west.session)
    await east.peer.on("agentSession.rename") { _ in ["name": "External", "applied": false] }
    let refused = await app.rename(item, to: "Refused")
    XCTAssertNotNil(refused)
    XCTAssertEqual(app.snapshot.row(east.session)?.title, "External")
    XCTAssertEqual(app.selected?.title, "Review")
    await app.select(east.session)
    XCTAssertEqual(app.selected?.title, "External", "The tab list still predates both renames")
  }

  func testUnixSummaryAndAgentListFallbackUseSavedNameWithoutChangingSelection() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let target = CompanionTarget.worktree(source: "primary", key: key, tab: .chat("review-chat"))
    let app = rig.app
    await app.select(rig.east.session)
    let item = try XCTUnwrap(app.renameItem(for: target))
    await rig.unix.on("agentSession.rename") { _ in ["applied": true, "name": "Unix"] }
    await rig.unix.on("session.tabs.list") { _ in throw OrcaRpcError.invalidResponse }
    await rig.unix.on("agent.list") { _ in
      [
        "agents": [
          [
            "kind": "chat", "worktreeId": "main", "orcaSessionId": "review-chat", "title": "Old",
            "conversationName": "Unix"
          ]
        ]
      ]
    }
    let problem = await app.rename(item, to: "Unix")
    XCTAssertNil(problem)
    XCTAssertEqual(app.snapshot.row(target)?.title, "Unix")
    XCTAssertNil(app.primary.outline.tabs[key])
    await app.loadChildren(target)
    XCTAssertEqual(app.primary.outline.tabs[key]?.first?.title, "Unix")
    XCTAssertEqual(app.snapshot.row(target)?.title, "Unix")
    XCTAssertEqual(app.selection, rig.east.session)
    let wrong = await rig.east.peer.calls.filter { $0.method == "agentSession.rename" }
    XCTAssertTrue(wrong.isEmpty)
  }

  func testDelayedIndexesCannotUndoAConfirmedNameOrDiscardOtherChanges() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let east = rig.east
    let store = try rig.store(east)
    await app.loadChildren(east.tree)
    await east.peer.on("agentSession.rename") { _ in ["name": "Saved", "applied": true] }
    let count = await east.peer.calls.filter { $0.method == "session.tabs.list" }.count
    let reply = await east.peer.holdNextReply(to: "session.tabs.list")
    let loading = Task { await app.loadChildren(east.tree) }
    try await until { await east.peer.calls.filter { $0.method == "session.tabs.list" }.count > count }
    let item = try XCTUnwrap(app.renameItem(for: east.session))
    let problem = await app.rename(item, to: "Saved")
    XCTAssertNil(problem)
    reply.yield([
      "worktree": "main",
      "tabs": [
        ["type": "agent-session", "sessionId": "review-chat", "title": "Review"],
        ["type": "agent-session", "sessionId": "new", "title": "Other"]
      ]
    ])
    reply.finish()
    await loading.value
    XCTAssertEqual(store.outline.tabs[key]?.compactMap(\.chat).map(\.title), ["Saved", "Other"])
    await store.reloadWorkspaces(metadata: false)
    XCTAssertEqual(store.navigation.catalog?.workspaces.first?.sessions.first?.title, "Saved")
    await app.select(rig.west.session)
    await app.select(east.session)
    XCTAssertEqual(app.selected?.title, "Saved")
    try await until { await east.peer.subscribedMethods.contains("session.tabs.subscribe") }
    await east.peer.emit(
      method: "session.tabs.subscribe",
      result: [
        "type": "updated", "worktree": "main",
        "tabs": [
          ["type": "agent-session", "sessionId": "review-chat", "title": "Latest"]
        ]
      ])
    try await until { app.selected?.title == "Latest" }
    XCTAssertEqual(store.navigation.currentTabs.first?.title, "Latest")
  }

  func testSideChatUsesLiveSessionAndProtectsHomeEvenIfTheDialogIsAlreadyOpen() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let store = try rig.store(rig.east)
    let peer = rig.east.peer
    let side = CompanionTarget.bot(source: rig.east.id, bot: "bot", chat: "live")
    let chats: JSONValue = [
      "chats": [
        ["chatId": "daily", "origin": "home"],
        ["chatId": "root", "liveSessionId": "live", "title": "Before"]
      ]
    ]
    await peer.on("bots.chatTree") { _ in chats }
    await peer.on("agentSession.history") { params in
      ["page": ["sessionId": params?["sessionId"] ?? "", "items": [], "fence": 1]]
    }
    await app.loadChildren(rig.east.bot)
    await app.select(side)
    XCTAssertNil(app.renameItem(for: rig.east.bot))
    XCTAssertNil(app.renameItem(for: rig.east.chat))
    let item = try XCTUnwrap(app.renameItem(for: side))
    await peer.on("agentSession.rename") { _ in
      throw OrcaRpcError.rpcError(code: "runtime_error", message: "Please reconnect")
    }
    let refused = await app.rename(item, to: "Next")
    XCTAssertEqual(refused, "Please reconnect")
    XCTAssertEqual(app.selected?.title, "Before")
    await peer.on("agentSession.rename") { _ in ["name": "Next", "applied": true] }
    let problem = await app.rename(item, to: "Next")
    XCTAssertNil(problem)
    XCTAssertEqual(store.activeBotChats.first { $0.id == "root" }?.title, "Next")
    XCTAssertEqual(app.selected?.title, "Next")
    XCTAssertEqual(app.group?.main?.title, "Main Chat")
    await app.loadChildren(rig.east.bot)
    XCTAssertEqual(app.selected?.title, "Next", "A lagging chatTree still carries the earlier title")
    await peer.on("bots.chatTree") { _ in
      ["chats": [["chatId": "root", "liveSessionId": "live", "origin": "home"]]]
    }
    await app.loadChildren(rig.east.bot)
    XCTAssertNil(app.renameItem(for: side))
    let blocked = await app.rename(item, to: "Wrong")
    XCTAssertNotNil(blocked)
    let writes = await peer.calls.filter { $0.method == "agentSession.rename" }
    XCTAssertEqual(writes.map { $0.params?["sessionId"] }, ["live", "live"])
    XCTAssertTrue(app.group?.carries(side) == true)
  }

  func testNameOnlySnapshotsUpdateBotAndInactiveProjectWithoutLosingStatusesOrCreatingRows() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let store = try rig.store(rig.east)
    let peer = rig.east.peer
    let side = CompanionTarget.bot(source: rig.east.id, bot: "bot", chat: "side")
    await peer.on("bots.chatTree") { _ in
      ["chats": [["chatId": "daily", "origin": "home"], ["chatId": "side", "title": "Old"]]]
    }
    await app.loadChildren(rig.east.bot)
    await app.loadChildren(rig.east.tree)
    await app.select(side)
    let method = "agentSession.subscribeStatus"
    try await until { await peer.subscribedMethods.contains(method) }
    await peer.emit(
      method: method,
      result: [
        "type": "snapshot",
        "sessions": [
          ["sessionId": "side", "workspaceId": "home", "status": "working", "updatedAt": 91],
          ["sessionId": "daily", "workspaceId": "home", "status": "attention", "updatedAt": 90]
        ]
      ])
    try await until { store.sessionStatuses.count == 2 }
    let old = store.sessionStatuses["daily"]
    await peer.emit(method: method, result: ["type": "snapshot", "sessions": []])
    await peer.emit(
      method: method,
      result: [
        "type": "snapshot", "sessions": [],
        "conversationNames": [
          ["sessionId": "side", "conversationName": "Side", "conversationNameSource": "user"],
          ["sessionId": "review-chat", "conversationName": "Background"],
          ["sessionId": "missing", "conversationName": "Closed"],
          ["sessionId": "daily", "conversationName": nil]
        ]
      ])
    try await until {
      app.selected?.title == "Side" && app.snapshot.row(rig.east.session)?.title == "Background"
    }
    XCTAssertEqual(store.sessionStatuses.count, 2)
    XCTAssertEqual(store.sessionStatuses["daily"], old)
    XCTAssertEqual(store.sessionStatuses["side"]?.status, .working)
    XCTAssertEqual(store.sessionStatuses["side"]?.conversationName, "Side")
    XCTAssertEqual(store.activeBotChats.first { $0.sessionID == "side" }?.title, "Side")
    XCTAssertEqual(app.snapshot.parent(rig.east.bot)?.entries.count, 2)
    XCTAssertEqual(app.snapshot.row(rig.west.session)?.title, "Review")
    await peer.emit(method: method, result: ["type": "removed", "sessionIds": ["daily"]])
    try await until { store.sessionStatuses["daily"] == nil }
    XCTAssertNotNil(store.sessionStatuses["side"])
  }
}
