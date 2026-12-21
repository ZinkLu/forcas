import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

extension WorkerFeedTests {
  func testWorkerReadMarkersRequireRealCompletionAndRespectVisibility() throws {
    var reads = ReadMarkers()
    let live = BotChatWorkers(
      chatId: "chat",
      raw: [
        "running": [["key": "d", "state": "running", "title": "Run", "startedAt": 2]]
      ])
    let settled = BotChatWorkers(
      chatId: "chat",
      raw: [
        "finished": [["key": "d", "state": "done", "title": "Run", "startedAt": 2, "settledAt": 3]]
      ])
    let historic = SidebarWorkers(tree: settled, key: "other", reads: &reads, viewing: false)
    XCTAssertEqual(historic.activity, .idle)
    let current = SidebarWorkers(tree: live, key: "source", reads: &reads, viewing: false)
    XCTAssertEqual(current.activity, .working)
    let unread = SidebarWorkers(tree: settled, key: "source", reads: &reads, viewing: false)
    XCTAssertEqual(unread.activity, .unread)
    XCTAssertEqual(unread.activity(of: try XCTUnwrap(settled.finished.first)), .unread)
    let opened = SidebarWorkers(tree: settled, key: "source", reads: &reads, viewing: true)
    XCTAssertEqual(opened.activity, .idle)
    let read = SidebarWorkers(tree: settled, key: "source", reads: &reads, viewing: false)
    XCTAssertEqual(read.activity, .idle)
  }

  func testTreePagesUseStableRootCursorAndDoNotReplaceTheSelectedChat() async throws {
    let client = MockWebSocketTransport()
    let store = connected(client)
    store.bots = [.init(id: "b", name: "Bot", agent: "codex", folderWorkspaceId: "w")]
    let row = try XCTUnwrap(
      OrcaBotChatRow.parse([
        "chatId": "home", "liveSessionId": .string(session), "origin": "home", "live": "idle",
        "running": [["key": "r", "state": "running", "title": "Test", "startedAt": 10]],
        "finished": [["key": "one", "state": "done", "title": "A", "startedAt": 3, "settledAt": 7]],
        "runningTotal": 1, "finishedTotal": 3
      ]))
    store.outline.install([row], botID: "b")
    let app = CompanionStore(primary: store)
    app.rebuild()
    let chat = try XCTUnwrap(app.snapshot.bots.first?.rows.first)
    XCTAssertEqual(chat.activity, .working)
    XCTAssertEqual(chat.workers?.tree.chatId, "home")
    await client.on("bots.chatTree") { _ in
      [
        "chats": [
          [
            "chatId": "home",
            "finished": [
              ["key": "two", "state": "done", "title": "B", "startedAt": 1, "settledAt": 4],
              ["key": "three", "state": "failed", "title": "C", "startedAt": 0, "settledAt": 2]
            ]
          ]
        ]
      ]
    }
    let pages = SidebarWorkerPages()
    await pages.more(for: chat, in: app)
    XCTAssertEqual(pages.finished(for: chat).map(\.key), ["one", "two", "three"])
    XCTAssertEqual(store.outline.chats["b"], [row])
    XCTAssertEqual(store.activeSessionId, session)
    await pages.more(for: chat, in: app)
    let requests = await client.calls.filter { $0.method == "bots.chatTree" }
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(
      requests.first?.params,
      [
        "botId": "b", "chatId": "home", "finishedAfter": ["at": .double(7), "key": "one"]
      ])
  }
}
