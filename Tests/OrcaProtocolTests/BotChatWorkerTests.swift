import OrcaProtocol
import XCTest

final class BotChatWorkerTests: XCTestCase {
  func testChatTreeKeepsAllWorkerFieldsAndFoldsRoomsUnderHome() throws {
    let live: JSONValue = [
      "key": "alive", "title": "Test", "branch": "fix", "state": "running", "startedAt": 10,
      "worktreeId": "workspace", "placedWorktreeId": "placed", "paneKey": "pane",
      "note": "handed-over", "waitsOnBackground": true, "dispatchId": "active",
      "hostId": "runtime:other", "host": "remote", "agent": "codex", "summary": "Test",
      "whose": ["accountId": "person", "name": "Alex"]
    ]
    let home: JSONValue = [
      "chatId": "root", "origin": "home", "liveSessionId": "new", "running": [live], "runningTotal": 1,
      "finished": [
        ["key": "done", "title": "A", "state": "done", "startedAt": 0, "settledAt": 4, "whose": "owner"]
      ], "finishedTotal": 11, "failedTotal": 2
    ]
    let room: JSONValue = [
      "chatId": "bot-group-member-test", "runningTotal": 2,
      "running": [
        ["key": "ask", "title": "B", "state": "needs-you", "startedAt": 11],
        ["key": "asking", "title": "C", "state": "asking-bot", "startedAt": 12]
      ],
      "finished": [
        [
          "key": "failed", "state": "failed", "title": "D", "startedAt": 8, "settledUndated": true,
          "neverStarted": true, "dispatchId": "gone", "run": ["automationId": "job", "runId": "run"]
        ]
      ], "finishedTotal": 4, "failedTotal": 3
    ]
    let rows = try OrcaSidebarIndex.botChats(["botId": "bot", "chats": [home, room]], botID: "bot")
    XCTAssertEqual(rows.map(\.id), ["root"])
    XCTAssertEqual(rows.first?.sessionID, "new")
    let tree = try XCTUnwrap(rows.first?.workers)
    XCTAssertEqual(tree.chatId, "root")
    XCTAssertEqual(tree.running.map(\.id), ["ask", "alive", "asking"])
    XCTAssertEqual(tree.runningTotal, 3)
    XCTAssertTrue(tree.needsYou)
    XCTAssertTrue(tree.working)
    XCTAssertEqual(tree.finished.map(\.id), ["failed", "done"])
    XCTAssertEqual(tree.finishedTotal, 12)
    XCTAssertEqual(tree.failedTotal, 3)
    XCTAssertNil(tree.finished.first?.link)
    XCTAssertEqual(tree.finished.first?.run?.automationId, "job")
    XCTAssertEqual(tree.finished.first?.settledUndated, true)
    XCTAssertEqual(tree.finished.last?.whose, .owner)
    let worker = tree.running[1]
    XCTAssertEqual(worker.note, .handedOver)
    XCTAssertEqual(worker.host, .remote)
    XCTAssertTrue(worker.waitsOnBackground)
    XCTAssertEqual(worker.placedWorktreeId, "placed")
    XCTAssertEqual(worker.whose, .person(accountId: "person", name: "Alex"))
    XCTAssertEqual(worker.link?.address, "dispatch:active")
    XCTAssertNil(tree.running[0].link)
  }

  func testNewPageWinsOverOldHistoryAndResumedWorkersNeverDuplicate() throws {
    let raw: JSONValue = [
      "running": [
        ["key": "r", "state": "running", "title": "Reopened", "startedAt": 5, "idle": true],
        ["key": "old", "state": "unreachable", "title": "Offline", "startedAt": 4]
      ],
      "finished": [["key": "s", "state": "done", "title": "Newest", "startedAt": 3]],
      "finishedTotal": 4
    ]
    let earlier = BotChatWorkers(
      chatId: "c",
      raw: [
        "finished": [
          ["key": "r", "state": "done", "title": "Stale", "startedAt": 2],
          ["key": "s", "state": "failed", "title": "Old", "startedAt": 1],
          ["key": "a", "state": "done", "title": "A", "startedAt": 1],
          ["key": "b", "state": "done", "title": "B", "startedAt": 1]
        ]
      ])
    let tree = BotChatWorkers(chatId: "c", raw: raw)
    let merged = tree.mergedFinished(earlier.finished)
    XCTAssertFalse(tree.working)
    XCTAssertEqual(merged.map(\.key), ["s", "b", "a"])
    XCTAssertEqual(merged.first?.title, "Newest")
    XCTAssertNil(BotChatTreeWorker(["key": "row", "title": "A", "state": "unknown", "startedAt": 1]))
  }

  func testEarlierWorkersAreAskedForAfterTheLastOneShown() async throws {
    let tree = BotChatWorkers(
      chatId: "root",
      raw: [
        "finished": [["key": "one", "state": "done", "title": "A", "startedAt": 3, "settledAt": 7]],
        "finishedTotal": 3
      ])
    let page: JSONValue = [
      "chatId": "root",
      "finished": [
        ["key": "two", "state": "done", "title": "B", "startedAt": 1, "settledAt": 4],
        ["key": "three", "state": "failed", "title": "C", "startedAt": 0, "settledAt": 2]
      ]
    ]
    let host = CompanionRPCFixture([
      "bots.chatTree": [
        ["botId": "bot", "chats": [["chatId": "other", "finished": []], page]],
        ["botId": "another", "chats": [page]]
      ]
    ])
    let earlier = try await tree.readEarlier(botId: "bot", after: tree.finished.last, on: host)
    XCTAssertEqual(tree.mergedFinished(earlier).map(\.key), ["one", "two", "three"])
    let sent = await host.calls.map(\.params)
    XCTAssertEqual(
      sent, [["botId": "bot", "chatId": "root", "finishedAfter": ["at": .double(7), "key": "one"]]])
    // An answer about another Bot is no answer.
    do {
      _ = try await tree.readEarlier(botId: "bot", after: nil, on: host)
      XCTFail("It took another Bot's workers")
    } catch {}
  }
}
