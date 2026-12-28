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

  private nonisolated static let options: JSONValue = [
    "sessionId": "review-chat", "agent": "codex", "steering": "inject", "acceptsImages": true,
    "models": [["id": "m", "efforts": [["value": "high"]]]]
  ]
  private let pick = OrcaChatSelection(model: "m", effort: "high")

  private func composer(_ rig: Rig, custom: Bool = true) async throws -> ForcasStore {
    let peer = rig.east.peer
    await peer.on("agentSession.options") { _ in Self.options }
    await peer.on("agentSession.send") { Self.answer($0, "accepted") }
    let store = try await opened(
      rig, capabilities: ["agent-session.send-selection.v1", "agent-session.attachments.v1"])
    await store.prepareComposer(store.activeDraft)
    if custom {
      await store.choose(pick, for: store.activeDraft)
      XCTAssertEqual(store.activeDraft.models.choice, pick)
    }
    return store
  }

  func testStopDefersRefreshUntilIdleAndTheNextSendUsesTheNewFence() async throws {
    for custom in [false, true] {
      let rig = try await Rig()
      defer { rig.stop() }
      let store = try await composer(rig, custom: custom)
      let draft = store.activeDraft
      let peer = rig.east.peer
      let options = "agentSession.options"
      let late = await peer.holdNextReply(to: options)
      defer { late.finish() }
      let previous = await calls(rig, options).count
      let refresh = Task { await store.prepareComposer(draft) }
      try await until { await self.calls(rig, options).count > previous }
      store.liveTurn.working = true
      XCTAssertTrue(store.canStopTurn)
      let cancel = await peer.holdNextReply(to: "agentSession.cancel")
      defer { cancel.finish() }
      let stop = Task { await store.stopActiveTurn() }
      try await until { draft.stopping }
      store.sessionStatuses["review-chat"] = .init(
        sessionId: "review-chat", workspaceId: "main", agent: "codex", status: .working,
        stopping: true, publishedAgent: "codex")
      store.handleChatStreamFrame(["type": "reset", "fence": 8], expectedSessionId: "review-chat")
      await store.prepareComposer(draft)
      cancel.yield(["ok": true])
      await stop.value
      XCTAssertTrue(store.isStoppingTurn)
      await store.prepareComposer(draft)
      late.yield(["agent": "old"])
      await refresh.value
      let duringStop = await calls(rig, options).count
      XCTAssertEqual(duringStop, previous + 1)
      XCTAssertNil(draft.models.error)
      XCTAssertNil(store.lastErrorMessage)
      XCTAssertTrue(draft.text.isEmpty)

      let page: JSONValue = ["sessionId": "review-chat", "working": false, "fence": 8, "items": []]
      store.sessionStatuses["review-chat"] = .init(
        sessionId: "review-chat", workspaceId: "main", agent: "codex", status: .idle, publishedAgent: "codex")
      store.handleChatStreamFrame(["type": "snapshot", "page": page], expectedSessionId: "review-chat")
      await peer.on("agentSession.history") { _ in ["page": page] }
      let first = await peer.holdNextReply(to: options)
      first.yield(["agent": "old"])
      first.finish()
      await store.prepareComposer(draft)
      let settled = await calls(rig, options).count
      XCTAssertEqual(settled, duringStop + 2)
      XCTAssertEqual(draft.models.choice, custom ? pick : nil)
      XCTAssertNil(draft.models.error)
      XCTAssertNil(store.lastErrorMessage)
      XCTAssertTrue(store.canSubmit(.message))
      await send("New turn", in: store)
      let sent = await calls(rig, "agentSession.send")
      XCTAssertEqual(sent.count, 1)
      XCTAssertEqual(sent.first?["envelope"]?["expectedRuntimeFence"], 8)
      XCTAssertEqual(sent.first?["selection"], custom ? .object(pick.options) : nil)
      XCTAssertNil(store.lastErrorMessage)
      XCTAssertTrue(draft.text.isEmpty)
    }
  }

  func testSupersededOptionsAndCatalogCannotPublishSuccessOrFailure() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig)
    let draft = store.activeDraft
    for method in ["agentSession.options", "agentSession.modelCatalog"] {
      for superseded in [false, true] {
        if method == "agentSession.modelCatalog" {
          // Session options can arrive without any models. They must not displace the last good list.
          let partial = await rig.east.peer.holdNextReply(to: "agentSession.options")
          partial.yield(["agent": "codex", "conversationCommands": ["compact"]])
          partial.finish()
        }
        let before = await calls(rig, method).count
        let old = await rig.east.peer.holdNextReply(to: method)
        defer { old.finish() }
        let read = Task { await store.loadModels(for: draft, refresh: method == "agentSession.modelCatalog") }
        try await until { await self.calls(rig, method).count > before }
        if superseded {
          await store.loadModels(for: draft)
          old.yield(["models": [["id": "obsolete"]], "steering": "queue"])
        } else {
          store.currentFence += 1
          old.yield(["sessionId": "another-chat"])
        }
        await read.value
        XCTAssertNil(draft.models.error)
        XCTAssertNil(store.lastErrorMessage)
        XCTAssertFalse(draft.models.loading)
        XCTAssertTrue(store.canSubmit(.message))
        XCTAssertEqual(draft.models.catalog?.models.map(\.id), ["m"])
        XCTAssertEqual(draft.models.choice, pick)
        XCTAssertNotEqual(store.runtimeOptions?.steering, .queue)
      }
    }
  }

  func testExplicitlyOldFenceCannotReplaceOptionsOrAuthorizeASend() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig)
    let draft = store.activeDraft
    for method in ["agentSession.options", "agentSession.modelCatalog"] {
      if method == "agentSession.modelCatalog" {
        await rig.east.peer.on("agentSession.options") { _ in ["agent": "codex"] }
      }
      await rig.east.peer.on(method) { _ in ["fence": 6, "models": [["id": "obsolete"]]] }
      await store.loadModels(for: draft)
      XCTAssertNil(draft.models.error)
      XCTAssertNil(store.lastErrorMessage)
      XCTAssertEqual(draft.models.catalog?.models.map(\.id), ["m"])
      XCTAssertTrue(store.canSubmit(.message))
      await send("Keep this", in: store)
      XCTAssertEqual(store.lastErrorMessage, "Chat changed. Check your draft before sending.")
      XCTAssertNil(draft.models.error)
      XCTAssertEqual(draft.text, "Keep this")
      store.lastErrorMessage = nil
    }
    let sent = await sentIDs(rig)
    XCTAssertTrue(sent.isEmpty)
  }

  func testAReadThatOutlivesStopIsIgnoredEvenWithoutAFenceChange() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig)
    let draft = store.activeDraft
    let old = await rig.east.peer.holdNextReply(to: "agentSession.options")
    defer { old.finish() }
    let read = Task { await store.loadModels(for: draft) }
    try await until { draft.models.loading }
    store.liveTurn.working = true
    await store.stopActiveTurn()
    store.liveTurn.working = false
    old.yield(["agent": "wrong"])
    await read.value
    XCTAssertNil(draft.models.error)
    XCTAssertNil(store.lastErrorMessage)
    XCTAssertTrue(store.canSubmit(.message))
  }

  func testUnverifiedBackgroundOptionsAndSendPreflightUseDifferentFeedback() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig)
    let peer = rig.east.peer
    let draft = store.activeDraft
    let method = "agentSession.options"
    let before = await calls(rig, method).count
    await peer.on(method) { _ in ["agent": "wrong"] }
    await store.loadModels(for: draft)
    let after = await calls(rig, method).count
    XCTAssertEqual(after, before + 2)
    XCTAssertEqual(draft.models.error, "Couldn’t verify chat options.")
    XCTAssertTrue(draft.models.invalid)
    XCTAssertNil(store.lastErrorMessage)
    await peer.on(method) { _ in Self.options }
    await store.loadModels(for: draft)
    await peer.on(method) { _ in ["agent": "wrong"] }
    await send("Keep this", in: store)
    XCTAssertEqual(store.lastErrorMessage, "Chat changed. Check your draft before sending.")
    XCTAssertNil(draft.models.error)
    XCTAssertEqual(draft.text, "Keep this")
    let sent = await sentIDs(rig)
    XCTAssertTrue(sent.isEmpty)
  }

  func testMessageAndSteerRefuseChangedHistoryWithoutInvalidatingThePick() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig)
    let draft = store.activeDraft
    draft.text = "Keep this"
    let pages: [JSONValue] = [
      ["sessionId": "other", "fence": 7], ["sessionId": "review-chat", "fence": 8],
      ["sessionId": "review-chat", "fence": 7, "agent": "other"],
      ["sessionId": "review-chat", "fence": 7, "actionablePromptIds": ["pending"]]
    ]
    for delivery in [OrcaChatDelivery.message, .steer] {
      store.liveTurn.working = delivery == .steer
      for page in pages {
        store.lastErrorMessage = nil
        await rig.east.peer.on("agentSession.history") { _ in ["page": page] }
        XCTAssertTrue(store.canSubmit(delivery))
        await store.submit(draft, delivery: delivery)
        XCTAssertEqual(store.lastErrorMessage, "Chat changed. Check your draft before sending.")
        XCTAssertNil(draft.models.error)
        XCTAssertEqual(draft.text, "Keep this")
        XCTAssertEqual(draft.models.choice, pick)
      }
    }
    let sent = await sentIDs(rig)
    XCTAssertTrue(sent.isEmpty)
  }

  func testPlainSendCannotCrossAFenceWhileDiscoveringCapabilities() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    store.connectionID = UUID()
    let reply = await rig.east.peer.holdNextReply(to: "status.get")
    defer { reply.finish() }
    let count = await calls(rig, "status.get").count
    let submission = Task { await self.send("Keep this", in: store) }
    try await until { await self.calls(rig, "status.get").count > count }
    store.currentFence += 1
    reply.yield(["capabilities": []])
    await submission.value
    XCTAssertEqual(store.lastErrorMessage, "Chat changed. Check your draft before sending.")
    XCTAssertEqual(store.activeDraft.text, "Keep this")
    let sent = await sentIDs(rig)
    XCTAssertTrue(sent.isEmpty)
  }

  func testSteerRejectsAnOldPageEvenWhenItMatchesTheFenceAtClickTime() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig)
    let draft = store.activeDraft
    store.liveTurn.working = true
    draft.text = "Keep this"
    XCTAssertTrue(store.canSubmit(.steer))
    let method = "agentSession.history"
    let before = await calls(rig, method).count
    let reply = await rig.east.peer.holdNextReply(to: method)
    defer { reply.finish() }
    let submission = Task { await store.submit(draft, delivery: .steer) }
    try await until { await self.calls(rig, method).count > before }
    store.currentFence += 1
    reply.yield(["page": ["sessionId": "review-chat", "fence": 7]])
    await submission.value
    XCTAssertEqual(store.lastErrorMessage, "Chat changed. Check your draft before sending.")
    XCTAssertNil(draft.models.error)
    XCTAssertEqual(draft.text, "Keep this")
    let sent = await sentIDs(rig)
    XCTAssertTrue(sent.isEmpty)
    await store.prepareComposer(draft)
    XCTAssertEqual(store.lastErrorMessage, "Chat changed. Check your draft before sending.")
  }

  func testAttachmentOptionsForAnotherAgentPreventUpload() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig, custom: false)
    let draft = store.activeDraft
    XCTAssertTrue(draft.attachments.begin(count: 1))
    draft.attachments.finish([.init(name: "test.jpg", data: Data([255, 216, 255]))])
    await rig.east.peer.on("agentSession.options") { _ in ["agent": "wrong", "acceptsImages": true] }
    XCTAssertTrue(store.canSubmit(.message))
    await store.submit(draft)
    XCTAssertEqual(store.lastErrorMessage, OrcaChatUpload.Failure.changed.localizedDescription)
    XCTAssertEqual(draft.attachments.items.count, 1)
    let uploads = await calls(rig, "agentSessionAttachment.uploadStart")
    let sent = await sentIDs(rig)
    XCTAssertTrue(uploads.isEmpty)
    XCTAssertTrue(sent.isEmpty)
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
