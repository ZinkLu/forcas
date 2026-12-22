import Foundation
import Observation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

/// The composer's context ring must follow every route by which Orca restates a chat's context.
@MainActor
final class ChatContextUsageTests: XCTestCase {
  private func makeStore(_ client: MockWebSocketTransport? = nil) -> ForcasStore {
    let store = ForcasStore(credentialStore: SessionCredentials())
    if let client {
      store.connectionStatus = .liveWebSocket(endpoint: "wss://localhost")
      store.wsClient = client
    }
    store.activeSessionId = "a"
    return store
  }

  private func waitFor(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !(await condition()) {
      guard ContinuousClock.now < deadline else { throw OrcaRpcError.timeout }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  private func expect(
    _ store: ForcasStore, _ percent: Int?, _ tokens: Int? = nil, of window: Int? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let usage = store.activeDraft.contextUsage
    XCTAssertEqual(usage?.percent, percent, file: file, line: line)
    XCTAssertEqual(usage?.tokens, tokens, file: file, line: line)
    XCTAssertEqual(usage?.window, window, file: file, line: line)
  }

  // MARK: - Wire shapes

  private func report(_ tokens: Int64, of window: Int64 = 200_000, at time: Int64) -> JSONValue {
    [
      "used": [
        "kind": "report", "model": "unknown", "usedTokens": .int(tokens), "windowTokens": .int(window),
        "percentage": .double((Double(tokens) / Double(window) * 100).rounded()), "categories": [],
        "capturedAt": .int(time)
      ]
    ]
  }

  private func estimate(_ tokens: Int64, window: Int64? = nil, at time: Int64) -> JSONValue {
    var facts: [String: JSONValue] = [
      "used": [
        "kind": "estimate", "capturedAt": .int(time),
        "usage": [
          "inputTokens": 1, "cacheCreationInputTokens": 0, "cacheReadInputTokens": .int(tokens - 1),
          "outputTokens": 500
        ]
      ]
    ]
    if let window { facts["window"] = ["tokens": .int(window), "capturedAt": .int(time)] }
    return .object(facts)
  }

  private func unknown(window: Int64? = nil, at time: Int64) -> JSONValue {
    var facts: [String: JSONValue] = ["used": ["kind": "unknown", "capturedAt": .int(time)]]
    if let window { facts["window"] = ["tokens": .int(window), "capturedAt": .int(time)] }
    return .object(facts)
  }

  private func lifecycle(_ id: String, _ state: String, _ context: JSONValue?) -> JSONValue {
    var turn: [String: JSONValue] = ["kind": "turn", "turnId": .string(id), "state": .string(state)]
    turn["contextUsage"] = context
    return .object(turn)
  }

  /// The host revises a turn's row in place, so its sequence never moves.
  private func turn(
    _ id: String, at sequence: Int64, revision: Int64 = 1, state: String = "running",
    _ context: JSONValue? = nil
  ) -> JSONValue {
    [
      "itemId": .string("turn-" + id), "sequence": .int(sequence), "revision": .int(revision),
      "body": lifecycle(id, state, context)
    ]
  }

  private func latest(_ id: String, state: String = "running", _ context: JSONValue? = nil) -> JSONValue {
    ["itemId": .string("turn-" + id), "observedAt": 1, "turn": lifecycle(id, state, context)]
  }

  private func answer(_ id: String, at sequence: Int64) -> JSONValue {
    [
      "itemId": .string(id), "sequence": .int(sequence), "revision": 1,
      "body": ["kind": "message", "role": "assistant", "blocks": [["type": "text", "text": "Done"]]]
    ]
  }

  private func clear(at sequence: Int64) -> JSONValue {
    [
      "itemId": "clear", "sequence": .int(sequence), "revision": 1,
      "body": ["kind": "status", "text": "Context cleared", "contextClear": ["command": "clear"]]
    ]
  }

  private func page(
    _ rows: [JSONValue] = [], latest: JSONValue? = nil, session: String = "a", epoch: String = "e",
    sequence: Int64 = 9, working: Bool = true
  ) -> JSONValue {
    var page: [String: JSONValue] = [
      "sessionId": .string(session), "epoch": .string(epoch), "items": .array(rows),
      "working": .bool(working), "actionablePromptIds": [],
      "liveCursor": ["epoch": .string(epoch), "sequence": .int(sequence)]
    ]
    page["latestTurn"] = latest
    return .object(page)
  }

  private func poll(_ store: ForcasStore, _ page: JSONValue) {
    store.installChatPage(
      page, items: BotStatusReducer.sortChatItems(OrcaHistoryPage.parse(page).items), polling: true)
  }

  private func stream(
    _ store: ForcasStore, _ page: JSONValue, type: String = "snapshot", as chat: String = "a"
  ) {
    store.handleChatStreamFrame(["type": .string(type), "page": page], expectedSessionId: chat)
  }

  /// `outer` holds the fields beside the journal batch. A live push is one of them on an empty batch.
  private func batch(
    _ store: ForcasStore, _ outer: [String: JSONValue] = [:], rows: [JSONValue] = [], sequence: Int64 = 9
  ) {
    var frame = outer
    frame["type"] = "batch"
    frame["batch"] = [
      "cursor": ["epoch": "e", "sequence": .int(sequence)], "items": .array(rows), "removedItemIds": [],
      "submissions": []
    ]
    store.handleChatStreamFrame(.object(frame), expectedSessionId: "a")
  }

  // MARK: - Opening a chat

  func testTheFirstPageAloneShowsTheCount() async {
    let client = MockWebSocketTransport()
    let streamed = makeStore(client)
    expect(streamed, nil)
    stream(streamed, page([turn("1", at: 4, revision: 3, report(109_107, of: 258_400, at: 10))]))
    expect(streamed, 42, 109_107, of: 258_400)

    let polled = makeStore(client)
    poll(polled, page([answer("m", at: 90)], latest: latest("1", report(109_107, of: 258_400, at: 10))))
    expect(polled, 42, 109_107, of: 258_400)
    let calls = await client.calls
    XCTAssertFalse(
      calls.contains { $0.method == "agentSession.options" }, "The ring must not wait for the model menu")
  }

  func testTheOptionsAnswerCoversTurnsAboveThePage() async {
    let client = MockWebSocketTransport()
    let whole = estimate(60000, window: 200_000, at: 5)
    await client.on("agentSession.options") { _ in ["sessionId": "a", "contextUsage": ["current": whole]] }
    let store = makeStore(client)
    stream(store, page([answer("m", at: 90)], latest: latest("2")))
    expect(store, nil)
    await store.loadModels(for: store.activeDraft)
    expect(store, 30, 60000, of: 200_000)
    // Later rows state only what changed. The window still comes from the answer.
    batch(store, rows: [turn("2", at: 80, revision: 2, estimate(80000, at: 20))], sequence: 91)
    expect(store, 40, 80000, of: 200_000)
  }

  // MARK: - A running turn

  func testLivePushesMoveTheCountBetweenJournalWrites() {
    let store = makeStore()
    stream(store, page([turn("1", at: 4, report(92900, of: 258_400, at: 10))]))
    expect(store, 36, 92900, of: 258_400)

    batch(store, ["contextUsage": report(94018, of: 258_400, at: 20)])
    expect(store, 36, 94018, of: 258_400)
    batch(store, ["contextUsage": report(131_000, of: 258_400, at: 30)])
    expect(store, 51, 131_000, of: 258_400)
    batch(store, ["activity": ["turnId": "1", "text": "Reading"]])
    expect(store, 51, 131_000, of: 258_400)

    // The host writes a newer count down, then retracts the push. Neither step may flicker backwards.
    batch(store, rows: [turn("1", at: 4, revision: 2, report(140_000, of: 258_400, at: 40))], sequence: 10)
    expect(store, 54, 140_000, of: 258_400)
    batch(store, ["contextUsage": nil], sequence: 10)
    expect(store, 54, 140_000, of: 258_400)
    batch(store, ["contextUsage": report(131_500, of: 258_400, at: 35)], sequence: 10)
    expect(store, 54, 140_000, of: 258_400)

    // A retracted push that was never written down gives way to the journal.
    batch(store, ["contextUsage": report(150_000, of: 258_400, at: 50)], sequence: 10)
    expect(store, 58, 150_000, of: 258_400)
    batch(store, ["contextUsage": nil], sequence: 10)
    expect(store, 54, 140_000, of: 258_400)
  }

  func testTheTurnsEndAndItsLateReportBothArrive() {
    let store = makeStore()
    stream(store, page([turn("1", at: 4, estimate(100_000, window: 200_000, at: 10))]))
    let last = estimate(120_000, at: 20)
    batch(
      store, ["working": false, "latestTurn": latest("1", state: "completed", last)],
      rows: [answer("m", at: 10), turn("1", at: 4, revision: 2, state: "completed", last)], sequence: 10)
    XCTAssertFalse(store.liveTurn.working)
    expect(store, 60, 120_000, of: 200_000)

    // Claude measures its context once the turn has settled. No new turn follows to announce it.
    let settled: JSONValue = [
      "used": [
        "kind": "report", "model": "opus", "usedTokens": 124_000, "windowTokens": 200_000, "percentage": 62,
        "categories": [["name": "Messages", "tokens": 124_000]], "capturedAt": 30
      ]
    ]
    batch(store, rows: [turn("1", at: 4, revision: 3, state: "completed", settled)], sequence: 11)
    XCTAssertEqual(
      store.activeDraft.contextUsage,
      .init(
        percent: 62, tokens: 124_000, window: 200_000,
        categories: [.init(name: "Messages", tokens: 124_000)]))
  }

  // MARK: - Compaction and model changes

  func testCompactionRetiresTheCountUntilASmallerOneArrives() {
    let store = makeStore()
    stream(store, page([turn("1", at: 4, estimate(291_396, window: 1_048_576, at: 10))]))
    expect(store, 28, 291_396, of: 1_048_576)
    batch(store, ["contextUsage": estimate(300_000, at: 15)])
    expect(store, 29, 300_000, of: 1_048_576)
    batch(
      store, ["contextUsage": nil], rows: [turn("1", at: 4, revision: 2, unknown(at: 20))], sequence: 10)
    expect(store, nil)
    batch(store, rows: [turn("1", at: 4, revision: 3, estimate(105_051, at: 30))], sequence: 11)
    expect(store, 10, 105_051, of: 1_048_576)
  }

  func testAModelChangeNeverMixesTwoWindows() {
    let store = makeStore()
    poll(store, page(latest: latest("1", report(78031, of: 128_000, at: 10))))
    expect(store, 61, 78031, of: 128_000)
    poll(store, page(latest: latest("1", unknown(window: 1_000_000, at: 20))))
    expect(store, nil)
    poll(store, page(latest: latest("2", report(43011, of: 1_000_000, at: 30))))
    expect(store, 4, 43011, of: 1_000_000)
    // Back to the smaller model. Its first count states no window of its own.
    poll(store, page(latest: latest("2", unknown(window: 128_000, at: 40))))
    poll(store, page(latest: latest("3", estimate(64000, at: 50))))
    expect(store, 50, 64000, of: 128_000)
  }

  // MARK: - Switching chats

  func testChatsNeverShareACount() async throws {
    let client = MockWebSocketTransport()
    let late = report(20000, at: 90)
    await client.on("agentSession.options") { params in
      ["sessionId": params?["sessionId"] ?? .null, "contextUsage": ["current": late]]
    }
    await client.setDelay(method: "agentSession.options", duration: .milliseconds(60))
    let store = makeStore(client)
    stream(store, page([turn("1", at: 4, report(84000, at: 10))]))
    expect(store, 42, 84000, of: 200_000)
    let first = store.activeDraft
    let read = Task { await store.loadModels(for: first) }
    try await waitFor { await client.calls.contains { $0.method == "agentSession.options" } }

    store.activeSessionId = "b"
    expect(store, nil)
    batch(store, ["contextUsage": report(180_000, at: 20)])
    expect(store, nil)
    stream(store, page([answer("m", at: 2)], session: "b"), as: "b")
    expect(store, nil)
    await read.value
    expect(store, nil)
    stream(store, page([turn("7", at: 3, report(16000, at: 5))], session: "b"), as: "b")
    expect(store, 8, 16000, of: 200_000)

    // The chat left behind still shows its own last count, then catches up with its next page.
    store.activeSessionId = "a"
    XCTAssertTrue(store.activeDraft === first)
    expect(store, 42, 84000, of: 200_000)
    stream(store, page([turn("1", at: 4, revision: 5, report(90000, at: 30))]))
    expect(store, 45, 90000, of: 200_000)
  }

  // MARK: - Polling

  func testPollingFollowsALongTurnWhoseRowHasLeftThePage() {
    let store = makeStore()
    let tail = [answer("m", at: 127)]
    poll(store, page(tail, latest: latest("1", report(109_107, of: 258_400, at: 10))))
    expect(store, 42, 109_107, of: 258_400)
    poll(store, page(tail, latest: latest("1", report(111_783, of: 258_400, at: 20))))
    expect(store, 43, 111_783, of: 258_400)
    poll(store, page(tail, latest: latest("2")))
    expect(store, 43, 111_783, of: 258_400)
  }

  func testPollingRecountsATurnThatEndedBetweenTwoPages() async throws {
    let client = MockWebSocketTransport()
    let opening = report(100_000, at: 10)
    let last = report(130_000, at: 30)
    await client.on("agentSession.options") { _ in ["sessionId": "a", "contextUsage": ["current": opening]] }
    let store = makeStore(client)
    let draft = store.activeDraft
    poll(store, page(latest: latest("1", opening)))
    await store.loadModels(for: draft)
    let request = draft.models.request
    poll(store, page(latest: latest("1", report(120_000, at: 20))))
    expect(store, 60, 120_000, of: 200_000)

    // The queue starts the next turn at once, so no page ever shows the final count.
    await client.on("agentSession.options") { _ in ["sessionId": "a", "contextUsage": ["current": last]] }
    poll(store, page(latest: latest("2")))
    expect(store, 60, 120_000, of: 200_000)
    try await waitFor { draft.contextUsage?.tokens == 130_000 }
    XCTAssertEqual(draft.models.request, request, "A recount must not void a send that checks this ticket")
    XCTAssertFalse(draft.models.loading)

    poll(store, page(latest: latest("2", report(135_000, at: 40))))
    poll(store, page(latest: latest("3", report(140_000, at: 50))))
    try await Task.sleep(for: .milliseconds(30))
    expect(store, 70, 140_000, of: 200_000)
    let reads = await client.calls.filter { $0.method == "agentSession.options" }.count
    XCTAssertEqual(reads, 2, "Only a turn that opens without a count needs a recount")
  }

  func testAgentsThatNeverReportTheirContextAreNeverAsked() async throws {
    let client = MockWebSocketTransport()
    await client.on("agentSession.options") { _ in ["sessionId": "a"] }
    let store = makeStore(client)
    poll(store, page(latest: latest("1")))
    await store.loadModels(for: store.activeDraft)
    poll(store, page(latest: latest("2")))
    poll(store, page(latest: latest("3")))
    try await Task.sleep(for: .milliseconds(30))
    let reads = await client.calls.filter { $0.method == "agentSession.options" }.count
    XCTAssertEqual(reads, 1)
    expect(store, nil)
  }

  // MARK: - Answers and streams that overtake each other

  func testALateOptionsAnswerNeverReplacesANewerCount() async throws {
    let client = MockWebSocketTransport()
    let stale = report(100_000, at: 10)
    await client.on("agentSession.options") { _ in ["sessionId": "a", "contextUsage": ["current": stale]] }
    await client.setDelay(method: "agentSession.options", duration: .milliseconds(60))
    let store = makeStore(client)
    stream(store, page())
    let read = Task { await store.loadModels(for: store.activeDraft) }
    try await waitFor { await client.calls.contains { $0.method == "agentSession.options" } }
    batch(store, rows: [turn("1", at: 4, report(120_000, at: 20))], sequence: 10)
    await read.value
    expect(store, 60, 120_000, of: 200_000)
  }

  func testAClearStartsOver() async {
    let client = MockWebSocketTransport()
    let before = report(100_000, at: 10)
    await client.on("agentSession.options") { _ in ["sessionId": "a", "contextUsage": ["current": before]] }
    let store = makeStore(client)
    stream(store, page([turn("1", at: 4, before)]))
    batch(store, ["contextUsage": report(110_000, at: 20)])
    expect(store, 55, 110_000, of: 200_000)
    batch(store, ["latestTurn": nil, "working": false], rows: [clear(at: 10)], sequence: 10)
    expect(store, nil)
    // Neither the old row nor an answer that doesn't know of the clear brings the count back.
    stream(store, page([turn("1", at: 4, before), clear(at: 10)], sequence: 10))
    expect(store, nil)
    await store.loadModels(for: store.activeDraft)
    expect(store, nil)

    let after = report(12000, at: 30)
    await client.on("agentSession.options") { _ in
      [
        "sessionId": "a",
        "contextUsage": ["current": after, "contextFloor": ["epoch": "e", "sequence": 10]]
      ]
    }
    await store.loadModels(for: store.activeDraft)
    expect(store, 6, 12000, of: 200_000)
  }

  func testARewindBringsBackTheEarlierCount() async throws {
    let client = MockWebSocketTransport()
    let before = report(100_000, at: 20)
    await client.on("agentSession.options") { _ in ["sessionId": "a", "contextUsage": ["current": before]] }
    await client.setDelay(method: "agentSession.options", duration: .milliseconds(60))
    let store = makeStore(client)
    stream(store, page([turn("1", at: 4, report(40000, at: 10)), turn("2", at: 7, before)]))
    expect(store, 50, 100_000, of: 200_000)
    let read = Task { await store.loadModels(for: store.activeDraft) }
    try await waitFor { await client.calls.contains { $0.method == "agentSession.options" } }
    // The rewound journal is a new epoch. The answer in flight describes the one it replaced.
    stream(store, page([turn("1", at: 4, report(40000, at: 10))], epoch: "rewound"), type: "reset")
    expect(store, 20, 40000, of: 200_000)
    await read.value
    expect(store, 20, 40000, of: 200_000)
  }

  func testOnlyAResetDropsALivePush() {
    let store = makeStore()
    let written = page([turn("1", at: 4, report(100_000, at: 10))])
    stream(store, written)
    batch(store, ["contextUsage": report(110_000, at: 20)])
    stream(store, written)
    expect(store, 55, 110_000, of: 200_000)
    poll(store, written)
    expect(store, 55, 110_000, of: 200_000)
    stream(store, written, type: "reset")
    expect(store, 50, 100_000, of: 200_000)
  }

  func testViewsHearOnlyRealChanges() {
    let store = makeStore()
    let draft = store.activeDraft
    let count = report(100_000, at: 10)
    stream(store, page([turn("1", at: 4, count)]))
    let changes = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = draft.contextUsage
    } onChange: {
      changes.withLock { $0 += 1 }
    }
    batch(store, ["latestTurn": latest("1", count)], rows: [answer("m", at: 10)], sequence: 10)
    batch(store, ["contextUsage": report(100_000, at: 20)], sequence: 10)
    batch(store, ["contextUsage": nil], sequence: 10)
    XCTAssertEqual(changes.withLock { $0 }, 0)
    batch(store, ["contextUsage": report(100_001, at: 30)], sequence: 10)
    XCTAssertEqual(changes.withLock { $0 }, 1)
  }
}
