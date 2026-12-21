import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

extension WorkerFeedTests {
  private func capabilities(_ flags: [JSONValue], on store: ForcasStore) {
    let draft = store.activeDraft
    draft.followUps = .init(
      agent: store.followUpAgent, inventory: nil, capabilities: .init(status: ["capabilities": .array(flags)])
    )
    draft.followUpEpoch = store.connectionID
    draft.followUpAgent = store.followUpAgent
  }

  func testOwnerWritesNeedLiveVisitHostCapabilityAndCurrentIdentity() async throws {
    let client = MockWebSocketTransport()
    await client.on("orchestration.workerDockStop") { _ in ["dispatchId": "d1", "state": "stopped"] }
    await client.on("orchestration.workerDockAcknowledge") { _ in ["acknowledged": true] }
    await client.on("orchestration.workerDockResult") { _ in
      ["id": "r1", "dispatchId": "d1", "outcome": "failed", "body": "Run tests", "settlement": "s"]
    }
    let store = connected(client)
    store.installChatPage(["backgroundTasks": state], items: [], polling: false)
    store.beginWorkerObservation(visit: UUID(), for: store.activeDraft)
    let feeds = try XCTUnwrap(store.chat.workerFeeds)
    defer { store.suspendWorkspace() }
    feeds.dock.accept(snapshot(1))
    let running = try XCTUnwrap(feeds.dock.rows.first)
    XCTAssertFalse(store.canControlWorkerDock)
    await store.stopWorker(running, for: feeds)
    capabilities(["orchestration.paired-worker-dock-owner.v1"], on: store)
    XCTAssertTrue(store.canControlWorkerDock)
    XCTAssertFalse(store.canAnswerWorkerApproval)
    await store.stopWorker(running, for: feeds)
    feeds.dock.accept(snapshot(2, state: "failed", settlement: "first"))
    await store.stopWorker(running, for: feeds)
    let failed = try XCTUnwrap(feeds.dock.rows.first)
    feeds.dock.accept(snapshot(3, state: "failed", settlement: "s"))
    await store.clearWorker(failed, for: feeds)
    let latest = try XCTUnwrap(feeds.dock.rows.first)
    await store.clearWorker(latest, for: feeds)
    let report = await store.workerResult(dispatch: "d1", for: feeds)
    XCTAssertEqual(report?.body, "Run tests")
    let mismatch = await store.workerResult(dispatch: "other", for: feeds)
    XCTAssertNil(mismatch)
    store.activeSessionId = "session_b"
    await store.clearWorker(latest, for: feeds)
    let stops = await client.calls.filter { $0.method == "orchestration.workerDockStop" }
    let clears = await client.calls.filter { $0.method == "orchestration.workerDockAcknowledge" }
    XCTAssertEqual(stops.count, 1)
    XCTAssertEqual(stops.first?.params?["dispatch"], "d1")
    XCTAssertEqual(stops.first?.params?["party"], .string(party))
    XCTAssertNotNil(stops.first?.params?["requestId"]?.stringValue)
    XCTAssertEqual(clears.count, 1)
    XCTAssertEqual(
      clears.first?.params,
      [
        "party": .string(party), "acknowledged": true,
        "settlements": [["dispatchId": "d1", "settlement": "s"]]
      ])
  }

  func testAnswerRequiresSeparateApprovalCapabilityAndLivePrompt() async throws {
    for decision in WorkerApprovalDecision.allCases {
      let client = MockWebSocketTransport()
      let store = connected(client)
      store.beginWorkerObservation(visit: UUID(), for: store.activeDraft)
      let feeds = try XCTUnwrap(store.chat.workerFeeds)
      let entry = try XCTUnwrap(WorkerApprovalsFrame(approvalFrame()))
      feeds.approvals.accept(.begin)
      feeds.approvals.accept(entry)
      feeds.approvals.accept(.complete)
      let prompt = try XCTUnwrap(feeds.approvals.pinned.first)
      capabilities(["orchestration.paired-worker-dock-owner.v1"], on: store)
      XCTAssertFalse(store.canAnswerWorkerApproval)
      await store.answerWorkerApproval(prompt, decision: decision, for: feeds)
      capabilities(["orchestration.paired-worker-approvals.v1"], on: store)
      XCTAssertTrue(store.canAnswerWorkerApproval)
      await client.on("orchestration.approvalAnswer") { _ in
        ["approvalId": "prompt", "dispatchId": "d1", "decision": .string(decision.rawValue)]
      }
      await store.answerWorkerApproval(prompt, decision: decision, for: feeds)
      feeds.approvals.accept(.end)
      await store.answerWorkerApproval(prompt, decision: decision, for: feeds)
      let writes = await client.calls.filter { $0.method == "orchestration.approvalAnswer" }
      XCTAssertEqual(writes.count, 1)
      XCTAssertEqual(writes.first?.params?["decision"], .string(decision.rawValue))
      XCTAssertNil(writes.first?.params?["from"])
      XCTAssertEqual(writes.first?.params?["reason"] != nil, decision == .deny)
      store.chat.clearTransientForDisconnect()
      XCTAssertNil(store.chat.workerFeeds)
      XCTAssertFalse(store.canAnswerWorkerApproval)
    }
  }

  func testProviderRowStopCannotFallBackToSessionOrAllTasks() async throws {
    let client = MockWebSocketTransport()
    await client.on("agentSession.cancel") { _ in
      ["ok": true, "value": ["turnId": "background-tasks", "cancelled": true]]
    }
    let store = connected(client)
    var background: [String: JSONValue] = [
      "state": "monitoring", "supportsTaskStop": true, "supportsStopAll": false,
      "tasks": [["id": "one", "kind": "agent"], ["id": "two", "kind": "command", "stoppable": false]]
    ]
    store.installChatPage(["backgroundTasks": .object(background)], items: [], polling: false)
    store.beginWorkerObservation(visit: UUID(), for: store.activeDraft)
    let feeds = try XCTUnwrap(store.chat.workerFeeds)
    defer { store.suspendWorkspace() }
    capabilities(["agent-session.background-task-stop.v1"], on: store)
    await store.stopBackgroundTask("one", for: feeds)
    capabilities(
      ["agent-session.background-task-stop.v1", "agent-session.background-task-row-stop.v1"], on: store)
    await store.stopBackgroundTask("one", for: feeds)
    await store.stopBackgroundTask("two", for: feeds)
    await store.stopBackgroundTask("", for: feeds)
    await store.stopAllBackgroundTasks(for: feeds)
    background["supportsStopAll"] = true
    store.stageBatch(["backgroundTasks": .object(background)], batch: [:])
    await store.stopAllBackgroundTasks(for: feeds)
    store.stageBatch(["backgroundTasks": nil], batch: [:])
    await store.stopBackgroundTask("one", for: feeds)
    let writes = await client.calls.filter { $0.method == "agentSession.cancel" }
    XCTAssertEqual(writes.count, 2)
    XCTAssertEqual(writes.first?.params?["taskId"], "one")
    XCTAssertNil(writes.last?.params?["taskId"])
    for call in writes {
      XCTAssertEqual(call.params?["scope"], "background-tasks")
      XCTAssertEqual(call.params?["turnId"], "background-tasks")
      XCTAssertEqual(call.params?["envelope"]?["sessionId"], .string(session))
      XCTAssertNotNil(call.params?["envelope"]?["payloadFingerprint"])
    }
  }

  func testCommandReadDropsLateReplyEvenIfTupleReappears() async throws {
    let client = MockWebSocketTransport()
    let method = "agentSession.backgroundCommand"
    await client.on(method) { _ in ["command": "swift test"] }
    let store = connected(client)
    let background: JSONValue = [
      "state": "monitoring",
      "children": [
        [
          "id": "child", "kind": "command", "membership": "live", "state": "working",
          "invocation": ["invocationId": "id", "generation": 1]
        ]
      ],
      "commandDetailsAvailable": [["childWorkId": "child", "invocationId": "id", "generation": 1]]
    ]
    store.installChatPage(["backgroundTasks": background], items: [], polling: false)
    store.beginWorkerObservation(visit: UUID(), for: store.activeDraft)
    defer { store.suspendWorkspace() }
    let feeds = try XCTUnwrap(store.chat.workerFeeds)
    let invocation = try XCTUnwrap(store.chat.backgroundTasks?.commandDetailsAvailable.first)
    capabilities(["agent-session.background-task-child-views.v1"], on: store)
    let valid = await store.backgroundCommand(invocation, for: feeds)
    XCTAssertEqual(valid, "swift test")
    await client.setDelay(method: method, duration: .milliseconds(60))
    let read = Task { await store.backgroundCommand(invocation, for: feeds) }
    try await waitFor { await client.calls.filter { $0.method == method }.count == 2 }
    store.stageBatch(["backgroundTasks": nil], batch: [:])
    store.stageBatch(["backgroundTasks": background], batch: [:])
    let stale = await read.value
    XCTAssertNil(stale)
    let request = await client.calls.first { $0.method == method }
    XCTAssertEqual(
      request?.params,
      [
        "sessionId": .string(session), "childWorkId": "child",
        "invocation": ["invocationId": "id", "generation": 1]
      ])
  }

  func testPartyLookupReopensOnlyExplicitLocalTerminal() async throws {
    let client = MockWebSocketTransport()
    await client.on("orchestration.partyLocation") { _ in ["location": nil, "lost": "terminal"] }
    await client.on("orchestration.partyOpen") { _ in ["location": ["kind": "terminal", "handle": "term_a"]] }
    let store = connected(client)
    let link = try XCTUnwrap(WorkerLink(address: "dispatch:d1", messageIds: ["mail-id"]))
    let lost = try await store.locateWorker(link, allowReopen: false)
    XCTAssertEqual(lost, .lost(kind: "terminal", pairedServer: nil))
    let opened = try await store.locateWorker(link, allowReopen: true)
    XCTAssertEqual(opened, .terminal(handle: "term_a", environment: nil))
    let calls = await client.calls
    XCTAssertEqual(
      calls.map(\.method),
      ["orchestration.partyLocation", "orchestration.partyLocation", "orchestration.partyOpen"])
    XCTAssertTrue(calls.allSatisfy { $0.params == ["address": "dispatch:d1", "messageIds": ["mail-id"]] })
    XCTAssertNil(WorkerLink(address: "dispatch:d1", messageIds: Array(repeating: "x", count: 51)))
  }

  func testRewindUsesOnlyTurnOpenersAndGuardsConfirmedEpoch() async throws {
    let client = MockWebSocketTransport()
    let store = connected(client)
    let draft = store.activeDraft
    let page: JSONValue = [
      "epoch": "before", "working": false, "liveCursor": ["epoch": "before", "sequence": 7]
    ]
    func user(_ id: String, sequence: Int64, turn: JSONValue = .null, from: JSONValue? = nil) throws
      -> OrcaChatItem
    {
      var body: [String: JSONValue] = [
        "kind": "message", "role": "user", "blocks": [["type": "text", "text": "Review"]]
      ]
      body["from"] = from
      return try XCTUnwrap(
        OrcaChatItem.parse([
          "itemId": .string(id), "sequence": .int(sequence), "turnScope": turn, "body": .object(body)
        ]))
    }
    let turn: JSONValue = ["kind": "turn", "turnItemId": "turn"]
    let opener = try user("root", sequence: 3, turn: turn)
    let lifecycle = try XCTUnwrap(
      OrcaChatItem.parse([
        "itemId": "turn", "sequence": 4, "body": ["kind": "turn", "state": "completed", "userItemId": "root"]
      ]))
    let items = [
      try user("old", sequence: 1), opener, lifecycle,
      try user("steer", sequence: 5, turn: turn), try user("agent", sequence: 6, from: ["name": "A"]),
      try user("unproven", sequence: 7, turn: ["kind": "unknown"])
    ]
    store.installChatPage(page, items: items, polling: false)
    store.beginWorkerObservation(visit: UUID(), for: draft)
    defer { store.suspendWorkspace() }
    draft.models.epoch = store.connectionID
    draft.models.catalog = .init([
      "rewind": ["supported": true], "contextUsage": ["contextFloor": ["epoch": "before", "sequence": 2]]
    ])
    capabilities(["agent-session.rewind.v1"], on: store)
    XCTAssertTrue(store.rewindableItems.isEmpty)
    capabilities(["agent-session.rewind.v1", "agent-session.rewind-recovery.v1"], on: store)
    XCTAssertEqual(store.rewindableItems, ["root"])
    let stale = try XCTUnwrap(store.rewindRequest(for: opener))
    store.stageBatch([:], batch: ["cursor": ["epoch": "before", "sequence": 8]])
    await store.rewind(stale, in: draft)
    let request = try XCTUnwrap(store.rewindRequest(for: opener))
    await client.on("agentSession.rewind") { _ in ["ok": true, "value": ["itemId": "root", "epoch": "after"]]
    }
    await client.on("agentSession.history") { _ in ["page": ["epoch": "after", "items": []]] }
    draft.text = "Draft"
    await store.rewind(request, in: draft)
    let calls = await client.calls.filter { $0.method == "agentSession.rewind" }
    XCTAssertEqual(calls.count, 1)
    XCTAssertEqual(calls.first?.params?["expectedEpoch"], "before")
    XCTAssertEqual(calls.first?.params?["itemId"], "root")
    XCTAssertEqual(calls.first?.params?["envelope"]?["sessionId"], .string(session))
    XCTAssertEqual(draft.text, "Draft\n\nReview")
    XCTAssertFalse(draft.submitting)
    XCTAssertEqual(store.chat.journalEpoch, "after")
  }
}
