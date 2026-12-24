import OrcaProtocol
import XCTest

@testable import ForcasCore

/// The Workers of a Bot's chat that are done, one page at a time.
@MainActor
final class WorkerHistoryTests: XCTestCase {
  private nonisolated static func row(_ key: String, at time: Int64) -> JSONValue {
    ["key": .string(key), "title": .string(key), "state": "done", "startedAt": 0, "settledAt": .int(time)]
  }

  private func tree(_ rows: [JSONValue], total: Int64) -> BotChatWorkers {
    BotChatWorkers(chatId: "root", raw: ["finished": .array(rows), "finishedTotal": .int(total)])
  }

  private func serve(_ client: MockWebSocketTransport, _ rows: [JSONValue]) async {
    await client.on("bots.chatTree") { _ in
      ["botId": "bot", "chats": [["chatId": "root", "finished": .array(rows)]]]
    }
  }

  func testTheFirstPageIsTheOneTheSidebarHas() async throws {
    let client = MockWebSocketTransport()
    await serve(client, [Self.row("b", at: 5), Self.row("c", at: 3)])
    let history = WorkerHistory(tree([Self.row("a", at: 9)], total: 3), bot: "bot", client: client)
    XCTAssertTrue(history.rows.isEmpty)
    XCTAssertTrue(history.hasMore)

    await history.load()
    XCTAssertEqual(history.rows.map(\.key), ["a"])
    XCTAssertTrue(history.hasMore)
    var calls = await client.calls
    XCTAssertTrue(calls.isEmpty)

    await history.load()
    XCTAssertEqual(history.rows.map(\.key), ["a", "b", "c"])
    XCTAssertFalse(history.hasMore)
    calls = await client.calls
    XCTAssertEqual(calls.map(\.method), ["bots.chatTree"])
    XCTAssertEqual(calls.first?.params?["finishedAfter"]?["key"], "a")

    await history.load()
    calls = await client.calls
    XCTAssertEqual(calls.count, 1, "There is nothing more to ask for")
  }

  func testAFailureKeepsTheRowsAndCanBeTriedAgain() async throws {
    let client = MockWebSocketTransport()
    await client.on("bots.chatTree") { _ in throw OrcaRpcError.invalidResponse }
    let history = WorkerHistory(tree([Self.row("a", at: 9)], total: 2), bot: "bot", client: client)
    await history.load()
    await history.load()
    XCTAssertTrue(history.failed)
    XCTAssertFalse(history.isLoading)
    XCTAssertTrue(history.hasMore)
    XCTAssertEqual(history.rows.map(\.key), ["a"])

    await serve(client, [Self.row("b", at: 5)])
    await history.load()
    XCTAssertFalse(history.failed)
    XCTAssertEqual(history.rows.map(\.key), ["a", "b"])
  }

  func testAPageWithNothingNewEndsTheList() async {
    let client = MockWebSocketTransport()
    await serve(client, [Self.row("a", at: 9)])
    let history = WorkerHistory(tree([Self.row("a", at: 9)], total: 8), bot: "bot", client: client)
    await history.load()
    await history.load()
    XCTAssertEqual(history.rows.map(\.key), ["a"])
    XCTAssertFalse(history.hasMore)
  }
}
