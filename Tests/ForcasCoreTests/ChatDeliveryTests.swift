import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// What becomes of a message whose answer gets lost, comes late or settles nothing.
@MainActor
final class ChatDeliveryTests: XCTestCase {
  /// East's project chat, which runs Codex and is idle.
  private func opened(_ rig: Rig, capabilities: [JSONValue] = []) async throws -> ForcasStore {
    let peer = rig.east.peer
    await peer.on("status.get") { _ in ["runtimeId": "East", "capabilities": .array(capabilities)] }
    await peer.on("agentSession.history") { params in
      ["page": ["sessionId": params?["sessionId"] ?? "", "items": [], "working": false, "fence": 7]]
    }
    try await rig.start()
    await peer.emit(
      method: "agentSession.subscribeStatus",
      result: [
        "type": "snapshot",
        "sessions": [
          [
            "sessionId": "review-chat", "workspaceId": "main", "agent": "codex", "status": "idle",
            "updatedAt": .double(Date().timeIntervalSince1970 * 1000)
          ]
        ]
      ])
    await rig.app.select(rig.east.session)
    let store = try rig.store(rig.east)
    try await until {
      store.chatReady && store.activeSessionStatus?.publishedAgent == "codex"
        && !store.isActiveSessionWorking
    }
    return store
  }

  private nonisolated static func answer(_ params: [String: JSONValue]?, _ state: String) -> JSONValue {
    let id = params?["envelope"]?["clientOperationId"] ?? .null
    return [
      "ok": true,
      "value": [
        "clientMessageId": id, "submission": ["clientMessageId": id, "dispatchState": .string(state)]
      ]
    ]
  }

  private func calls(_ rig: Rig, _ method: String) async -> [[String: JSONValue]] {
    await rig.east.peer.calls.filter { $0.method == method }.map { $0.params ?? [:] }
  }

  /// The IDs of all sends so far, oldest first.
  private func sentIDs(_ rig: Rig) async -> [String] {
    await calls(rig, "agentSession.send").compactMap { $0["envelope"]?["clientOperationId"]?.stringValue }
  }

  private func send(_ text: String, in store: ForcasStore) async {
    store.activeDraft.text = text
    await store.submit(store.activeDraft)
  }

  /// What Orca's journal says about messages.
  private func publish(_ rows: [JSONValue], to store: ForcasStore) {
    store.stageBatch([:], batch: ["submissions": .array(rows)])
  }

  func testAMessageThatTheAgentHasNotReadYetHoldsNothingUp() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let draft = store.activeDraft
    await rig.east.peer.on("agentSession.send") { Self.answer($0, "pending") }
    XCTAssertNil(draft.localSendID)
    await send("First", in: store)
    let firstSend = try XCTUnwrap(draft.localSendID)
    XCTAssertTrue(draft.text.isEmpty)
    XCTAssertNil(draft.deliveryWarning)
    XCTAssertTrue(store.expectsReply)
    draft.text = "Second"
    XCTAssertTrue(store.canSubmitDraft)
    await store.submit(draft)
    let secondSend = try XCTUnwrap(draft.localSendID)
    XCTAssertNotEqual(secondSend, firstSend)

    // Orca rejects the first one only now. Its text returns, although another message went out since.
    let ids = await sentIDs(rig)
    XCTAssertEqual(ids.count, 2)
    let first = try XCTUnwrap(ids.first)
    let second = try XCTUnwrap(ids.last)
    let rejected: JSONValue = [
      "clientMessageId": .string(first), "dispatchState": "rejected", "rejection": ["kind": "notDelivered"]
    ]
    publish([rejected, ["clientMessageId": .string(second), "dispatchState": "accepted"]], to: store)
    XCTAssertEqual(draft.localSendID, secondSend)
    XCTAssertEqual(draft.text, "First")
    XCTAssertEqual(store.lastErrorMessage, "Your message didn’t reach the agent. Send it again.")
    XCTAssertEqual(store.submissionProblems, ["orca:" + first: "Not sent"])
    XCTAssertFalse(store.expectsReply)
  }

  func testAMessageThatOrcaCannotConfirmYetIsNoFailure() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let draft = store.activeDraft
    await rig.east.peer.on("agentSession.send") { Self.answer($0, "unknown") }
    await send("Go on", in: store)
    XCTAssertTrue(draft.text.isEmpty)
    XCTAssertNil(draft.failedSubmission)
    XCTAssertNil(draft.deliveryWarning)
    XCTAssertNil(store.lastErrorMessage)
    XCTAssertTrue(store.submissionProblems.isEmpty)
    draft.text = "And then"
    XCTAssertTrue(store.canSubmitDraft)

    // The message is still followed. A rejection brings it back beside the new text.
    let ids = await sentIDs(rig)
    let id = try XCTUnwrap(ids.last)
    let limit: JSONValue = ["audience": "person", "text": "Usage limit reached"]
    publish(
      [
        [
          "clientMessageId": .string(id), "dispatchState": "rejected",
          "rejection": ["kind": "providerRejected", "detail": limit]
        ]
      ], to: store)
    XCTAssertEqual(draft.text, "And then")
    XCTAssertEqual(draft.failedSubmission, "Go on")
    XCTAssertEqual(store.lastErrorMessage, "The agent refused the message: Usage limit reached.")
  }

  func testAnyRecordInTheJournalMakesUpForALostAnswer() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let draft = store.activeDraft
    await rig.east.peer.on("agentSession.send") { _ in throw OrcaRpcError.timeout }
    for state in ["pending", "unknown", "accepted"] {
      await send("Is it " + state, in: store)
      XCTAssertEqual(draft.text, "Is it " + state)
      XCTAssertNotNil(draft.deliveryWarning, state)
      XCTAssertFalse(store.canSubmitDraft, state)
      let ids = await sentIDs(rig)
      let id = try XCTUnwrap(ids.last)
      publish([["clientMessageId": .string(id), "dispatchState": .string(state)]], to: store)
      XCTAssertEqual(draft.text, "", state)
      XCTAssertNil(draft.deliveryWarning, state)
    }
    let ids = await sentIDs(rig)
    XCTAssertEqual(Set(ids).count, 3)
  }

  func testAMissingRecordProvesNothingAndWarnsOnce() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let draft = store.activeDraft
    await rig.east.peer.on("agentSession.send") { _ in throw OrcaRpcError.timeout }
    await send("Hello", in: store)
    let ids = await sentIDs(rig)
    let id = try XCTUnwrap(ids.last)
    let missing: JSONValue = [
      "clientMessageId": .string(id), "dispatchState": "unknown", "reason": "durable_send_submission_missing"
    ]
    publish([missing], to: store)
    XCTAssertEqual(draft.text, "Hello")
    XCTAssertNotNil(draft.deliveryWarning)
    draft.acknowledgeDeliveryWarning()
    draft.text = ""
    publish([missing], to: store)
    XCTAssertNil(draft.deliveryWarning)
    XCTAssertTrue(draft.text.isEmpty)
    XCTAssertNil(draft.failedSubmission)
  }

  func testOrcaIsAskedOnceAboutALostAnswer() async throws {
    for isRecorded in [true, false] {
      let rig = try await Rig()
      defer { rig.stop() }
      let store = try await opened(rig, capabilities: ["agent-session.send-recorded.v1"])
      let draft = store.activeDraft
      await rig.east.peer.on("agentSession.send") { _ in throw OrcaRpcError.timeout }
      await rig.east.peer.on("agentSession.sendRecorded") { _ in ["recorded": .bool(isRecorded)] }
      await send("Only once", in: store)
      let sent = await sentIDs(rig)
      let questions = await calls(rig, "agentSession.sendRecorded")
      XCTAssertEqual(sent.count, 1)
      XCTAssertEqual(questions.count, 1)
      XCTAssertEqual(questions.first?["sessionId"], "review-chat")
      XCTAssertEqual(questions.first?["clientMessageId"]?.stringValue, sent.first)
      XCTAssertEqual(draft.text, isRecorded ? "" : "Only once")
      XCTAssertEqual(draft.deliveryWarning == nil, isRecorded)
      XCTAssertEqual(store.submissionProblems.values.first, isRecorded ? nil : "Delivery unconfirmed")
      XCTAssertNil(store.lastErrorMessage)
    }
  }

  func testALostConnectionPutsTheQuestionOffUntilTheChatIsBack() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig, capabilities: ["agent-session.send-recorded.v1"])
    let draft = store.activeDraft
    let peer = rig.east.peer
    await peer.on("agentSession.send") { _ in throw OrcaRpcError.closed }
    await peer.on("agentSession.sendRecorded") { _ in throw OrcaRpcError.closed }
    await send("Only once", in: store)
    XCTAssertEqual(draft.text, "Only once")
    XCTAssertNotNil(draft.deliveryWarning)

    await peer.on("agentSession.sendRecorded") { _ in ["recorded": true] }
    await store.reloadActiveChatHistory(sessionId: "review-chat")
    try await until { draft.deliveryWarning == nil }
    XCTAssertTrue(draft.text.isEmpty)
    XCTAssertTrue(store.submissionProblems.isEmpty)
    await store.reloadActiveChatHistory(sessionId: "review-chat")
    let questions = await calls(rig, "agentSession.sendRecorded")
    XCTAssertEqual(questions.count, 2)
    let sent = await sentIDs(rig)
    XCTAssertEqual(sent.count, 1)
  }

  func testTheSameMessageKeepsItsIDUntilOrcaTurnsThatDown() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig, capabilities: ["agent-session.send-answers-proof.v1"])
    let draft = store.activeDraft
    await rig.east.peer.on("agentSession.send") { _ in throw OrcaRpcError.timeout }
    await send("Once", in: store)
    draft.acknowledgeDeliveryWarning()
    await store.submit(draft)
    var ids = await sentIDs(rig)
    XCTAssertEqual(ids.count, 2)
    XCTAssertEqual(Set(ids).count, 1)
    XCTAssertEqual(store.chatItems.map(\.id), ids.first.map { ["orca:" + $0] })

    await rig.east.peer.on("agentSession.send") { _ in
      ["ok": false, "refusal": ["code": "agent_session_operation_expired", "message": "Too old"]]
    }
    draft.acknowledgeDeliveryWarning()
    await store.submit(draft)
    XCTAssertNotNil(draft.deliveryWarning, "This says nothing about the first try")
    XCTAssertEqual(draft.text, "Once")
    draft.acknowledgeDeliveryWarning()
    await store.submit(draft)
    ids = await sentIDs(rig)
    XCTAssertEqual(ids.count, 4)
    XCTAssertEqual(Set(ids.prefix(3)).count, 1)
    XCTAssertNotEqual(ids.last, ids.first)
  }

  func testAMessageThatNeverLeftComesBackWithoutADoubt() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig, capabilities: ["agent-session.send-recorded.v1"])
    let draft = store.activeDraft
    await rig.east.peer.on("agentSession.send") { _ in throw OrcaRpcError.notSent }
    await send("Later", in: store)
    XCTAssertEqual(draft.text, "Later")
    XCTAssertNil(draft.deliveryWarning)
    XCTAssertEqual(store.lastErrorMessage, "Not sent. This host isn’t connected.")
    XCTAssertEqual(store.submissionProblems.values.first, "Not sent")
    XCTAssertTrue(store.canSubmitDraft)
    let questions = await calls(rig, "agentSession.sendRecorded")
    XCTAssertTrue(questions.isEmpty)
  }

  func testADraftStaysWhileOrcaCanStillGiveItsTextBack() throws {
    var drafts = ChatDraftCache()
    drafts.select("first")
    let first = drafts.active
    first.begin("one", fields: [:], text: "Kept", images: [], pick: nil)
    try first.recordAdmission(["dispatchState": "pending"])
    for n in 0..<32 { drafts.select("other-\(n)") }
    drafts.select("first")
    XCTAssertTrue(drafts.active === first)
  }
}
