import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class WorkerFeedTests: XCTestCase {
  let session = "session_a"
  let party = "orca_session_id:session_a"
  let dock = "orchestration.workerDockSubscribe"
  let approval = "orchestration.workerApprovalsSubscribe"
  let state: JSONValue = ["state": "monitoring", "workerDock": ["revision": "dock:1", "open": true]]

  func connected(_ client: MockWebSocketTransport) -> ForcasStore {
    let store = ForcasStore()
    store.connectionStatus = .liveWebSocket(endpoint: "wss://localhost")
    store.wsClient = client
    store.activeSessionId = session
    store.chatReady = true
    return store
  }

  func waitFor(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !(await condition()) {
      guard ContinuousClock.now < deadline else { throw OrcaRpcError.timeout }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  func snapshot(
    _ revision: Int64, state: JSONValue = "running", detail: Bool = true,
    settlement: JSONValue = .null
  ) -> JSONValue {
    let row: JSONValue = [
      "id": "r1", "dispatchId": "d1", "state": "running", "name": "Atlas", "title": "Test",
      "source": "root", "progressNote": "Building", "stoppable": true
    ]
    return [
      "revision": .int(revision), "currentOnly": true, "expired": false,
      "identities": [["id": "r1", "dispatchId": "d1", "state": state, "settlement": settlement]],
      "rows": detail ? [row] : [],
      "elsewhere": [["source": "root-b", "sessionId": "session_b", "running": 3]]
    ]
  }

  func approvalFrame(
    state: JSONValue = "open", decision: JSONValue = .null, version: JSONValue = 1, expires: Date? = nil
  ) -> JSONValue {
    var value: [String: JSONValue] = [
      "v": version, "approvalId": "prompt", "state": state, "allowedActions": ["allow", "deny"],
      "allowForSession": true, "worker": ["handle": "term_a", "dispatchId": "d1", "taskId": "t1"],
      "summary": ["title": "Run command", "tool": "Shell"]
    ]
    if let expires { value["expiresAt"] = .string(expires.ISO8601Format()) }
    if decision != .null { value["outcome"] = ["by": "person", "decision": decision] }
    return [
      "type": "approval",
      "entry": [
        "at": "2026-12-01T00:00:00Z", "approval": .object(value),
        "worker": ["label": "Atlas", "agentKind": "codex"]
      ]
    ]
  }

  func testSparseBackgroundStateSurvivesIdleTurnAndEmptyBatches() async throws {
    let client = MockWebSocketTransport()
    let store = connected(client)
    let roster: JSONValue = [
      [
        "itemId": "a", "sequence": 2, "revision": 1,
        "entry": ["id": "agent-a", "label": "A", "state": "working"]
      ]
    ]
    let page: JSONValue = [
      "epoch": "journal", "sessionId": .string(session), "items": [], "backgroundTasks": nil,
      "subagentRoster": roster, "liveCursor": ["epoch": "journal", "sequence": 3]
    ]
    store.handleChatStreamFrame(
      ["type": "snapshot", "page": page, "backgroundTasks": state, "working": false],
      expectedSessionId: session)
    XCTAssertFalse(store.liveTurn.working)
    XCTAssertEqual(store.chat.backgroundTasks?.workerDock?.open, true)
    XCTAssertEqual(store.chat.subagentRoster.first?.entry.id, "agent-a")
    XCTAssertEqual(store.chat.journalEpoch, "journal")
    store.handleChatStreamFrame(["type": "batch", "batch": [:], "working": true], expectedSessionId: session)
    store.handleChatStreamFrame(
      ["type": "batch", "batch": [:], "working": false],
      expectedSessionId: session)
    XCTAssertTrue(store.chat.backgroundTasksKnown)
    XCTAssertEqual(store.chat.backgroundTasks?.workerDock?.open, true)
    store.handleChatStreamFrame(
      [
        "type": "batch", "batch": ["cursor": ["epoch": "journal", "sequence": 1]], "backgroundTasks": nil
      ], expectedSessionId: session)
    XCTAssertEqual(store.chat.backgroundTasks?.workerDock?.open, true)
    store.handleChatStreamFrame(
      ["type": "batch", "batch": [:], "backgroundTasks": nil], expectedSessionId: session)
    XCTAssertNil(store.chat.backgroundTasks)
    store.handleChatStreamFrame(
      [
        "type": "reset", "page": ["backgroundTasks": state], "working": false
      ], expectedSessionId: session)
    store.installChatPage(["working": false], items: [], polling: true)
    XCTAssertEqual(store.chat.backgroundTasks?.workerDock?.open, true)
    store.installChatPage(["working": false, "backgroundTasks": nil], items: [], polling: true)
    XCTAssertNil(store.chat.backgroundTasks)
    store.installChatPage(["working": false, "backgroundTasks": state], items: [], polling: true)
    XCTAssertEqual(store.chat.backgroundTasks?.workerDock?.open, true)
    store.handleChatStreamFrame(
      [
        "type": "reset", "page": ["backgroundTasks": state], "backgroundTasks": nil
      ], expectedSessionId: session)
    XCTAssertNil(store.chat.backgroundTasks)
    store.activeSessionId = "session_b"
    store.handleChatStreamFrame(
      ["type": "batch", "batch": [:], "backgroundTasks": state], expectedSessionId: session)
    XCTAssertFalse(store.chat.backgroundTasksKnown)
    XCTAssertTrue(store.chat.subagentRoster.isEmpty)
    let methods = await client.subscribedMethods
    XCTAssertTrue(methods.isEmpty)
  }

  func testSingleSeedAndSubscriptionForVisibleVisitWithTearDown() async throws {
    let client = MockWebSocketTransport()
    let store = connected(client)
    let visit = UUID()
    store.beginWorkerObservation(visit: visit, for: store.activeDraft)
    store.beginWorkerObservation(visit: visit, for: store.activeDraft)
    let feeds = try XCTUnwrap(store.chat.workerFeeds)
    try await waitFor { await client.calls.contains { $0.method == "orchestration.workerDockRead" } }
    store.stageBatch(["backgroundTasks": nil], batch: [:])
    store.stageBatch(["backgroundTasks": state, "working": false], batch: [:])
    store.stageBatch(["backgroundTasks": state], batch: [:])
    try await waitFor { await client.subscriptions.count == 2 }
    let reads = await client.calls.filter { $0.method == "orchestration.workerDockRead" }
    XCTAssertEqual(reads.count, 1)
    XCTAssertEqual(
      reads.first?.params,
      [
        "party": .string(party), "seed": true, "includeRows": false, "currentOnly": true
      ])
    let subscriptions = await client.subscriptions
    XCTAssertEqual(
      subscriptions.first { $0.method == dock }?.params,
      [
        "party": .string(party), "includeRows": true, "currentOnly": true
      ])
    XCTAssertEqual(subscriptions.first { $0.method == approval }?.params, ["party": .string(party)])
    await client.emit(method: dock, result: snapshot(8))
    try await waitFor { feeds.dock.rows.count == 1 }
    XCTAssertEqual(feeds.dock.rows.first?.progressNote, "Building")
    XCTAssertEqual(feeds.dock.elsewhere.first?.running, 3)
    XCTAssertFalse(store.liveTurn.working)
    await client.emit(method: dock, result: snapshot(9, state: "needs-you", detail: false))
    await client.emit(method: dock, result: snapshot(7, state: "failed"))
    try await waitFor { feeds.dock.revision == 9 }
    XCTAssertEqual(feeds.dock.rows.first?.state, .needsYou)
    XCTAssertEqual(feeds.dock.rows.first?.progressNote, "Building")
    store.endWorkerObservation(visit: UUID())
    XCTAssertNotNil(store.chat.workerFeeds)
    store.stageBatch(["backgroundTasks": nil], batch: [:])
    XCTAssertTrue(feeds.dock.rows.isEmpty)
    store.suspendWorkspace()
    XCTAssertNil(store.chat.workerFeeds)
    try await waitFor {
      await client.calls.filter { $0.method == "orchestration.workerApprovalsUnsubscribe" }.count == 2
    }
    let removed = await client.calls.compactMap { $0.params?["subscriptionId"]?.stringValue }
    XCTAssertEqual(Set(removed).count, 2)
    await client.emit(method: dock, result: snapshot(10))
    XCTAssertNil(feeds.dock.revision)
    XCTAssertFalse(feeds.approvals.available)
  }

  func testSuccessfulColdSeedIsSharedAcrossVisitsButNotConnections() async throws {
    let client = MockWebSocketTransport()
    let store = connected(client)
    let read = "orchestration.workerDockRead"
    let first = UUID()
    store.beginWorkerObservation(visit: first, for: store.activeDraft)
    try await waitFor { await client.calls.contains { $0.method == read } }
    store.endWorkerObservation(visit: first)
    XCTAssertTrue(store.chat.workerDockSeeds.completed.isEmpty)

    let seeded: JSONValue = ["revision": 0, "expired": false, "identities": [], "rows": []]
    await client.on(read) { _ in seeded }
    let second = UUID()
    store.beginWorkerObservation(visit: second, for: store.activeDraft)
    try await waitFor { store.chat.workerDockSeeds.completed.contains(self.party) }
    store.endWorkerObservation(visit: second)
    let third = UUID()
    store.beginWorkerObservation(visit: third, for: store.activeDraft)
    try await waitFor { await client.subscribedMethods.count == 3 }
    store.endWorkerObservation(visit: third)
    let warmReads = await client.calls.filter { $0.method == read }
    XCTAssertEqual(warmReads.count, 2)

    store.connectionID = UUID()
    let fourth = UUID()
    store.beginWorkerObservation(visit: fourth, for: store.activeDraft)
    try await waitFor { store.chat.workerDockSeeds.completed.contains(self.party) }
    store.endWorkerObservation(visit: fourth)
    let reads = await client.calls.filter { $0.method == read }
    XCTAssertEqual(reads.count, 3)
  }

  func testDockEpochChangeInvalidatesOldConfirmationsAndAcceptsLowerRevision() async throws {
    let client = MockWebSocketTransport()
    let feed = WorkerDockFeed(party: party, client: client)
    defer { feed.stop() }
    feed.observe(WorkerDockPresence(["revision": "first:10", "open": true]))
    try await waitFor { await client.subscribedMethods.count == 1 }
    await client.emit(method: dock, result: snapshot(80))
    try await waitFor { feed.revision == 80 }
    let generation = feed.generation
    feed.observe(WorkerDockPresence(["revision": "first:12", "open": true]))
    XCTAssertEqual(feed.revision, 80)
    XCTAssertEqual(feed.generation, generation)
    feed.observe(WorkerDockPresence(["revision": "next:1", "open": true]))
    XCTAssertFalse(feed.available)
    XCTAssertNil(feed.revision)
    XCTAssertNotEqual(feed.generation, generation)
    try await waitFor { await client.subscribedMethods.count == 2 }
    await client.emit(method: dock, result: snapshot(1, state: "needs-you"))
    try await waitFor { feed.revision == 1 }
    XCTAssertEqual(feed.rows.first?.state, .needsYou)
  }

  func testSubscriptionRetriesTransportLossAndStopsAtRefusal() async throws {
    let client = MockWebSocketTransport()
    let feed = WorkerDockFeed(party: party, client: client, retry: .milliseconds(10))
    let presence = try XCTUnwrap(BackgroundTaskState(state)?.workerDock)
    feed.observe(presence)
    try await waitFor { await client.subscribedMethods.count == 1 }
    await client.emit(method: dock, result: snapshot(1))
    try await waitFor { feed.available }
    await client.finish(method: dock)
    try await waitFor { await client.subscribedMethods.count == 2 }
    XCTAssertFalse(feed.available)
    XCTAssertEqual(feed.rows.first?.dispatchId, "d1")
    XCTAssertEqual(feed.revision, 1)
    await client.emit(method: dock, result: snapshot(0, state: "failed"))
    await client.emit(method: dock, result: snapshot(1))
    try await waitFor { feed.available }
    XCTAssertEqual(feed.rows.first?.state, .running)
    await client.refuse(method: dock, code: "forbidden")
    try await waitFor { feed.refused }
    XCTAssertTrue(feed.rows.isEmpty)
    XCTAssertTrue(feed.identities.isEmpty)
    feed.observe(presence)
    try await Task.sleep(for: .milliseconds(35))
    let methods = await client.subscribedMethods
    XCTAssertEqual(methods, [dock, dock])
    feed.stop()
  }

  func testIdentityWindowIsVisibleBeforeDetailsAndRequestsTheSameRevision() async throws {
    let client = MockWebSocketTransport()
    let feed = WorkerDockFeed(party: party, client: client)
    let detail = snapshot(7, state: "needs-you")
    await client.on("orchestration.workerDockRead") { _ in detail }
    let metadata = snapshot(7, state: "needs-you", detail: false)
    XCTAssertTrue(feed.accept(metadata))
    XCTAssertTrue(feed.accept(metadata))
    XCTAssertTrue(feed.rows.isEmpty)
    XCTAssertEqual(feed.identities.first?.state, .needsYou)
    try await waitFor { feed.rows.first?.dispatchId == "d1" }
    XCTAssertEqual(feed.rows.first?.state, .needsYou)
    let reads = await client.calls.filter { $0.method == "orchestration.workerDockRead" }
    XCTAssertEqual(reads.count, 1)
    XCTAssertEqual(
      reads.first?.params,
      [
        "party": .string(party), "includeRows": true, "currentOnly": true, "anchor": "r1", "revision": 7
      ])
    feed.stop()
    XCTAssertTrue(feed.identities.isEmpty)
  }

  func testOlderDockExpiresOnlyStaleRecordsAndKeepsFourNewestFailures() throws {
    let now = 100_000_000.0
    func member(_ id: String, _ state: String, age: Int = 0) -> JSONValue {
      [
        "id": .string(id), "dispatchId": .string(id), "state": .string(state),
        "changedAt": .int(Int64(now) - Int64(age)), "settlement": "s"
      ]
    }
    let identities =
      (0..<6).map { member("f\($0)", "failed", age: $0) } + [
        member("unverified", "unavailable", age: 86_399_999),
        member("stale", "unavailable", age: 86_400_000),
        member("saved", "saving"), member("live", "running"),
        member("old", "unexpected", age: 14_400_000)
      ]
    let legacy = try XCTUnwrap(
      WorkerDockSnapshot(["revision": 1, "identities": .array(identities), "rows": []]))
    let kept = WorkerDockMembership(legacy, now: now)
    XCTAssertEqual(kept.identities.map(\.id), ["f0", "f1", "f2", "f3", "unverified", "live"])
    XCTAssertEqual(kept.nextExpiry, now + 1)
    let current = try XCTUnwrap(
      WorkerDockSnapshot([
        "revision": 2, "currentOnly": true, "identities": .array(identities), "rows": []
      ]))
    XCTAssertEqual(WorkerDockMembership(current, now: now).identities, current.identities)
    XCTAssertNil(WorkerDockMembership(current, now: now).nextExpiry)
  }

  func testSessionWorkersPollOnlyDuringVisibleOpenDispatch() async throws {
    let client = MockWebSocketTransport()
    let method = "orchestration.sessionWorkers"
    let open: JSONValue = [
      "workers": [
        [
          "dispatchId": "d1", "taskId": "t1", "runId": "r", "title": "Test", "host": "local",
          "liveness": "live", "state": "working", "startedAt": 1
        ]
      ], "workerNotices": true
    ]
    await client.on(method) { _ in open }
    let feed = SessionWorkersFeed(session: session, client: client, interval: .milliseconds(20))
    feed.refresh()
    try await waitFor { await client.calls.count >= 2 }
    let call = await client.calls.first
    XCTAssertEqual(call?.params, ["session": .string(session)])
    await client.on(method) { _ in ["workers": [], "workerNotices": true] }
    try await waitFor { feed.workers.isEmpty }
    let count = await client.calls.count
    feed.refresh(newRow: true)
    try await Task.sleep(for: .milliseconds(55))
    let quiet = await client.calls.count
    XCTAssertEqual(quiet, count)
    await client.on(method) { _ in open }
    feed.refresh()
    try await waitFor { !feed.workers.isEmpty }
    feed.stop()
    let stopped = await client.calls.count
    try await Task.sleep(for: .milliseconds(55))
    let finalCount = await client.calls.count
    XCTAssertEqual(stopped, finalCount)
    XCTAssertTrue(feed.workers.isEmpty)
  }

  func testApprovalRefusalClearsOldEntryAndUnsupportedVersionCannotPoisonPublication() async throws {
    let client = MockWebSocketTransport()
    let feed = WorkerApprovalsFeed()
    feed.start(client: client, party: party)
    try await waitFor { await client.subscribedMethods.contains(approval) }
    await client.emit(method: approval, result: ["type": "begin"])
    await client.emit(method: approval, result: approvalFrame(version: 2))
    await client.emit(method: approval, result: approvalFrame())
    await client.emit(method: approval, result: ["type": "complete"])
    try await waitFor { feed.available && feed.pinned.count == 1 }
    let prompt = try XCTUnwrap(feed.pinned.first)
    await client.refuse(method: approval, code: "forbidden")
    try await waitFor { !feed.available && feed.entries.isEmpty }
    await feed.answer(prompt, decision: .allow)
    let writes = await client.calls.filter { $0.method == "orchestration.approvalAnswer" }
    XCTAssertTrue(writes.isEmpty)
    feed.stop()
  }

  func testExpiredApprovalsCannotBeAnsweredAndLapseWithoutHidingReceipts() async throws {
    let client = MockWebSocketTransport()
    let feed = WorkerApprovalsFeed()
    feed.start(client: client, party: party)
    defer { feed.stop() }
    let expired = Date().addingTimeInterval(-2)
    func publish(_ raw: JSONValue) throws {
      feed.accept(.begin)
      feed.accept(try XCTUnwrap(WorkerApprovalsFrame(raw)))
      feed.accept(.complete)
    }
    try publish(approvalFrame(expires: expired))
    let prompt = try XCTUnwrap(feed.pinned.first)
    await feed.answer(prompt, decision: .allow)
    let writes = await client.calls.filter { $0.method == "orchestration.approvalAnswer" }
    XCTAssertTrue(writes.isEmpty)
    let older = expired.addingTimeInterval(-20)
    try publish(approvalFrame(expires: older))
    XCTAssertTrue(feed.entries.isEmpty)
    try publish(approvalFrame(state: "expired", expires: older))
    XCTAssertEqual(feed.receipts.first?.approval.state, .expired)
  }

  func testApprovalAtomicReplacementAndOnlyExplicitDecisions() async throws {
    let client = MockWebSocketTransport()
    await client.on("orchestration.approvalAnswer") { params in
      ["dispatchId": "d1", "approvalId": "prompt", "decision": params?["decision"] ?? .null]
    }
    let feed = WorkerApprovalsFeed()
    feed.start(client: client, party: party)
    try await waitFor { await client.subscribedMethods.contains(approval) }
    await client.emit(method: approval, result: ["type": "begin"])
    await client.emit(method: approval, result: approvalFrame())
    XCTAssertFalse(feed.available)
    await client.emit(method: approval, result: ["type": "complete"])
    try await waitFor { feed.pinned.count == 1 }
    let entry = try XCTUnwrap(feed.pinned.first)
    await feed.answer(entry, decision: .allowForSession)
    await feed.answer(entry, decision: .deny)
    let calls = await client.calls
    XCTAssertEqual(calls.count, 1)
    XCTAssertEqual(calls[0].params, ["dispatch": "d1", "prompt": "prompt", "decision": "allowForSession"])
    XCTAssertEqual(feed.confirmed[entry.id], .allowForSession)
    await client.emit(method: approval, result: ["type": "begin"])
    await client.emit(method: approval, result: approvalFrame(state: "answered", decision: "allow"))
    await client.emit(method: approval, result: ["type": "complete"])
    try await waitFor { feed.receipts.count == 1 }
    XCTAssertTrue(feed.pinned.isEmpty)
    XCTAssertTrue(feed.confirmed.isEmpty)
    await feed.answer(entry, decision: .deny)
    let count = await client.calls.count
    XCTAssertEqual(count, 1)
    await client.finish(method: approval)
    try await waitFor { !feed.available }
    feed.stop()
  }
}
