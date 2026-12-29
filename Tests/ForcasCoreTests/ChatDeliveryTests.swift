import Foundation
import OrcaProtocol
import XCTest
import os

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
      rig,
      capabilities: [
        "agent-session.send-selection.v1", "agent-session.attachments.v1", "agent-session.queued-messages.v2"
      ])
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
    XCTAssertEqual(draft.text, "Go on\nAnd then")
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
  }

  func testReconnectedHostClosesOnlyAbsentSendsAndPreservesEdits() async throws {
    for outcome in ["absent", "accepted", "edited", "unknown"] {
      let rig = try await Rig()
      defer { rig.stop() }
      let store = try await opened(
        rig,
        capabilities: [
          "agent-session.send-recorded.v1", "agent-session.close-lost-send.v1",
          "agent-session.send-answers-proof.v1"
        ])
      let peer = rig.east.peer
      let draft = store.activeDraft
      await peer.on("agentSession.send") { _ in throw OrcaRpcError.closed }
      await peer.on("agentSession.sendRecorded") { _ in throw OrcaRpcError.closed }
      await send("Only once", in: store)
      XCTAssertTrue(draft.awaitingProof)
      draft.acknowledgeDeliveryWarning()
      XCTAssertFalse(store.canSubmit(.message))
      if outcome == "edited" { draft.text = "Keep my edit" }
      await peer.on("agentSession.sendRecorded") { _ in
        switch outcome {
        case "absent": return ["recorded": false, "neverAdmitted": true]
        case "unknown": return ["recorded": false]
        default: return ["recorded": true]
        }
      }
      await store.reloadActiveChatHistory(sessionId: "review-chat")
      try await until {
        !draft.awaitingProof && (draft.pendingOnHost || draft.lastOperation == nil)
          || outcome == "unknown" && draft.inconclusiveEpoch == store.connectionID
      }
      try await until { await self.calls(rig, "agentSession.sendRecorded").count == 2 }
      let checks = await calls(rig, "agentSession.sendRecorded")
      XCTAssertTrue(checks.allSatisfy { $0["closeIfAbsent"] == true })
      let ids = await sentIDs(rig)
      XCTAssertEqual(ids.count, 1)
      XCTAssertEqual(draft.deliveryWarning != nil, outcome == "unknown")
      XCTAssertEqual(
        draft.text, outcome == "edited" ? "Keep my edit" : outcome == "accepted" ? "" : "Only once")
      if outcome == "absent" {
        XCTAssertNil(draft.lastOperation)
        await peer.on("agentSession.send") { Self.answer($0, "accepted") }
        await store.submit(draft)
        let retried = await sentIDs(rig)
        XCTAssertEqual(Set(retried).count, 2)
      }
    }
  }

  func testLimitHeldForbidsSendNowUntilHostRepublishes() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig, custom: false)
    func publish(_ held: Bool) throws -> OrcaQueueCard {
      let row: JSONValue = [
        "messageId": "held", "position": 1, "state": "waiting", "limitHeld": .bool(held),
        "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "Queued"]]]
      ]
      store.updateQueue(["queuedMessages": .array([row])], submissions: .null)
      return try XCTUnwrap(store.activeDraft.queue.cards.first)
    }
    let card = try publish(true)
    XCTAssertFalse(store.canSendNow(card))
    XCTAssertNotNil(store.usageLimitNotice)
    await store.sendQueued(card, in: store.activeDraft)
    let writes = await calls(rig, "agentSession.queuedMessageSend")
    XCTAssertTrue(writes.isEmpty)
    XCTAssertTrue(store.canSendNow(try publish(false)))
    XCTAssertNil(store.usageLimitNotice)
    let status = OrcaSessionStatus.parse([
      "sessionId": "review-chat",
      "usageLimitContinue": [
        "turnItemId": "turn", "resetsAt": 1000, "continueAt": 2000, "state": "scheduled"
      ]
    ])
    XCTAssertEqual(status?.usageLimitContinue?.date, Date(timeIntervalSince1970: 2))
    let detail = OrcaChatDetail([
      "kind": "status", "usageLimitTurnItemId": "turn",
      "failure": ["kind": "usageLimitReached", "usageLimit": ["resetsAt": 1000]]
    ])
    XCTAssertEqual(detail.usageLimit?.date, Date(timeIntervalSince1970: 1))
  }

  func testQuestionGroupsAreSentOnceOnlyWhenSupported() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let draft = store.activeDraft
    let peer = rig.east.peer
    await peer.on("agentSession.respondToQuestion") { params in
      [
        "ok": true,
        "value": ["itemId": params?["itemId"] ?? "", "revision": 2, "resolution": ["state": "resolved"]]
      ]
    }
    for count in [4, 5, 8, 9, 64, 65] {
      let asks: [JSONValue] = (0..<count).map { index in
        ["id": .string("q\(index)"), "question": "Pick", "options": [["id": "a", "label": "A"]]]
      }
      let item = try XCTUnwrap(
        OrcaChatItem.parse([
          "itemId": .string("ask\(count)"), "sequence": 1, "revision": 1,
          "body": ["kind": "question", "questions": .array(asks), "resolution": ["state": "pending"]]
        ]))
      let answers = item.detail.questions.map { OrcaQuestionAnswer(questionID: $0.id, optionIDs: ["a"]) }
      store.chatItems = [item]
      store.updatePresentedRows()
      draft.followUpEpoch = store.connectionID
      draft.followUpAgent = store.followUpAgent
      for version in ["1.4.323", "1.4.324"] {
        let flags = OrcaModelCapabilities(status: [
          "capabilities": ["agent-session.question-answers.v1"], "appVersion": .string(version)
        ])
        draft.followUps = OrcaFollowUps(agent: store.followUpAgent, inventory: nil, capabilities: flags)
        XCTAssertEqual(store.canAnswer(item), count <= flags.questionLimit)
        if version == "1.4.324" || count > 4 { await store.answer(item, answers: answers) }
      }
    }
    let writes = await calls(rig, "agentSession.respondToQuestion")
    XCTAssertEqual(writes.map { $0["answers"]?.arrayValue?.count }, [4, 5, 8, 9, 64])
    XCTAssertEqual(OrcaModelCapabilities(status: ["appVersion": "1.4.325"]).questionLimit, 4)
    XCTAssertEqual(
      OrcaModelCapabilities(status: ["capabilities": ["agent-session.question-answers.v1"]]).questionLimit, 4)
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
      XCTAssertNil(questions.first?["closeIfAbsent"])
      XCTAssertEqual(draft.text, isRecorded ? "" : "Only once")
      XCTAssertEqual(draft.deliveryWarning == nil, isRecorded)
      XCTAssertTrue(store.submissionProblems.isEmpty)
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
    XCTAssertTrue(store.chatItems.isEmpty)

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
    XCTAssertTrue(store.submissionProblems.isEmpty)
    XCTAssertTrue(store.canSubmitDraft)
    let questions = await calls(rig, "agentSession.sendRecorded")
    XCTAssertTrue(questions.isEmpty)
  }

  private func richInput(_ store: ForcasStore, _ peer: MockWebSocketTransport) async throws -> ChatDraft.Input
  {
    await peer.on("agentSession.commands") { _ in
      ["commands": [["name": "review", "kind": "skill", "path": "/skills/review/SKILL.md"]]]
    }
    let draft = store.activeDraft
    await store.loadCommands(for: draft)
    let skill = try XCTUnwrap(draft.commands.first { $0.name == "review" })
    draft.text = "😀 \(skill.token) original"
    draft.selectSkill(skill)
    XCTAssertTrue(
      draft.pasteText(String(repeating: "a", count: 32768), selection: NSRange(location: 2, length: 0)))
    XCTAssertTrue(draft.attachments.begin(count: 1))
    draft.attachments.finish([.init(name: "old.jpg", data: Data([255, 216, 255]))])
    return draft.input
  }

  private func upload(_ peer: MockWebSocketTransport) async {
    let id = UUID().uuidString
    let name = OSAllocatedUnfairLock(initialState: "")
    await peer.on("agentSessionAttachment.uploadStart") { params in
      name.withLock { $0 = params?["name"]?.stringValue ?? "" }
      return ["uploadId": .string(id)]
    }
    await peer.on("agentSessionAttachment.uploadAppend") { _ in ["receivedBytes": 3] }
    await peer.on("agentSessionAttachment.uploadCommit") { _ in
      let file = name.withLock { $0 }
      return [
        "path": .string("/host/agent-session-attachments/" + id + "/" + file), "byteLength": 3,
        "name": .string(file)
      ]
    }
  }

  func testAntigravityEmptyStartupListReturnsThePendingMessageExactlyOnce() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let peer = rig.east.peer
    store.sessionStatuses["review-chat"]?.publishedAgent = "antigravity"
    await peer.on("agentSession.options") { _ in ["agent": "antigravity", "models": []] }
    await store.prepareComposer(store.activeDraft)
    await peer.on("agentSession.send") { Self.answer($0, "pending") }
    let draft = store.activeDraft
    await send("First", in: store)
    let id = try XCTUnwrap(draft.lastOperation)
    XCTAssertTrue(draft.awaitingDispatch)
    let rejection: JSONValue = [
      "kind": "startFailed",
      "detail": [
        "audience": "person",
        "text":
          "Antigravity lost track of its models. Send your message again to restart it and continue this chat."
      ]
    ]
    let record: JSONValue = [
      "clientMessageId": .string(id), "dispatchState": "rejected",
      "keptAsQueuedMessageId": .string(id), "rejection": rejection
    ]
    let card: JSONValue = [
      "messageId": .string(id), "state": "returned", "position": 0, "returnedRejection": rejection,
      "body": OrcaChatDelivery.message.fields("First")["body"] ?? .null
    ]
    let page: JSONValue = [
      "submissions": .array([record]), "working": false, "queuedMessages": .array([card])
    ]
    store.installChatPage(page, items: [], polling: false)
    XCTAssertEqual(draft.text, "First")
    XCTAssertTrue(store.lastErrorMessage?.contains("Antigravity returned no models") == true)
    XCTAssertFalse(draft.queue.cards.contains(where: { draft.canRecover($0) }))
    XCTAssertFalse(draft.pendingResponse || draft.awaitingDispatch || draft.submitting)
    XCTAssertTrue(store.canSubmit(.message))
    XCTAssertTrue(store.chatItems.isEmpty)
    draft.text += " edited"
    store.installChatPage(page, items: [], polling: true)
    XCTAssertEqual(draft.text, "First edited")
    XCTAssertNil(store.lastErrorMessage)
    let before = await calls(rig, "agentSession.send")
    XCTAssertEqual(before.count, 1)
    XCTAssertNil(before.first?["selection"])
    await peer.on("agentSession.send") { Self.answer($0, "accepted") }
    await store.submit(draft)
    XCTAssertTrue(draft.text.isEmpty)
    XCTAssertTrue(store.canSubmit(.message))
    let after = await sentIDs(rig)
    XCTAssertEqual(Set(after).count, 2)
  }

  func testSendSteerAndQueueRestoreStructuredInputAndMergeLaterEdits() async throws {
    for delivery in [OrcaChatDelivery.message, .steer, .queue] {
      let rig = try await Rig()
      defer { rig.stop() }
      let store = try await composer(rig, custom: false)
      let peer = rig.east.peer
      let draft = store.activeDraft
      let original = try await richInput(store, peer)
      let expanded = draft.messageText
      await upload(peer)
      store.liveTurn.working = delivery != .message
      let reply = await peer.holdNextReply(to: "agentSession.send")
      defer { reply.finish() }
      XCTAssertTrue(store.canSubmit(delivery))
      let pending = Task { await store.submit(draft, delivery: delivery) }
      try await until { draft.lastOperation != nil || !draft.submitting && draft.sendError != nil }
      let id = try XCTUnwrap(draft.lastOperation)
      XCTAssertTrue(store.chatGate.editable)
      XCTAssertFalse(store.canSubmit(delivery))
      XCTAssertTrue(draft.input.empty)
      draft.text = "new \(original.skills[0].token)"
      draft.selectSkill(original.skills[0])
      XCTAssertTrue(
        draft.pasteText(String(repeating: "b", count: 32768), selection: NSRange(location: 3, length: 0)))
      XCTAssertTrue(draft.attachments.begin(count: 1))
      draft.attachments.finish([.init(name: "new.jpg", data: Data([255, 216, 255, 1]))])
      let later = draft.input
      let laterText = draft.messageText
      reply.yield(Self.answer(["envelope": ["clientOperationId": .string(id)]], "rejected"))
      await pending.value
      XCTAssertEqual(draft.messageText, expanded + "\n" + laterText)
      XCTAssertEqual(draft.input.images, original.images + later.images)
      XCTAssertEqual(draft.chosenSkills, original.skills)
      XCTAssertEqual(draft.textAttachments.map(\.id), (original.pastes + later.pastes).map(\.id))
      XCTAssertTrue(draft.submissions.echoes.isEmpty)
      XCTAssertTrue(store.chatItems.isEmpty)
      XCTAssertFalse(draft.submitting || draft.awaitingDispatch || draft.pendingResponse)
      XCTAssertTrue(store.canSubmit(delivery))
      XCTAssertNotNil(store.lastErrorMessage)
      draft.attachments.remove(id: later.images[0].id)
      XCTAssertNil(store.lastErrorMessage)
      let sent = await calls(rig, "agentSession.send")
      XCTAssertEqual(sent.first?["body"]?["skills"]?.arrayValue?.count, 1)
    }
  }

  func testUploadFailureLeavesAllInputAndRetryAvailable() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig, custom: false)
    let peer = rig.east.peer
    let draft = store.activeDraft
    let original = try await richInput(store, peer)
    await peer.on("agentSessionAttachment.uploadStart") { _ in throw OrcaRpcError.timeout }
    await store.submit(draft)
    XCTAssertEqual(draft.input, original)
    XCTAssertNil(draft.attachments.uploading)
    XCTAssertTrue(store.canSubmitDraft)
    XCTAssertTrue(draft.submissions.echoes.isEmpty)
    XCTAssertEqual(store.lastErrorMessage, OrcaChatUpload.Failure.upload.localizedDescription)
    let sent = await sentIDs(rig)
    XCTAssertTrue(sent.isEmpty)
    draft.text += "!"
    XCTAssertNil(store.lastErrorMessage)
  }

  func testUnknownOperationRestoresOnceAndLateAcceptancePreservesEdits() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig, custom: false)
    let peer = rig.east.peer
    let draft = store.activeDraft
    let original = try await richInput(store, peer)
    await upload(peer)
    await peer.on("agentSession.send") { _ in
      ["ok": false, "refusal": ["code": "agent_session_operation_unknown"]]
    }
    await store.submit(draft)
    XCTAssertEqual(draft.input, original)
    XCTAssertNotNil(draft.deliveryWarning)
    XCTAssertTrue(store.chatItems.isEmpty)
    XCTAssertFalse(draft.pendingResponse || draft.awaitingDispatch || draft.submitting)
    draft.text += " edited"
    let edited = draft.input
    XCTAssertTrue(store.canSubmitDraft)
    let ids = await sentIDs(rig)
    XCTAssertEqual(ids.count, 1)
    let id = try XCTUnwrap(ids.first)
    publish([["clientMessageId": .string(id), "dispatchState": "accepted"]], to: store)
    XCTAssertEqual(draft.input, edited)
    XCTAssertNil(draft.deliveryWarning)
  }

  func testReturnedAndPausedCardsCanBeRecoveredWithoutSendingAgain() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig, custom: false)
    let peer = rig.east.peer
    let draft = store.activeDraft
    store.liveTurn.working = true
    let original = try await richInput(store, peer)
    await upload(peer)
    await peer.on("agentSession.send") { params in
      let id = params?["envelope"]?["clientOperationId"] ?? .null
      return [
        "ok": true,
        "value": ["clientMessageId": id, "queued": ["messageId": id, "state": "waiting", "position": 1]]
      ]
    }
    await store.submit(draft, delivery: .queue)
    let calls = await calls(rig, "agentSession.send")
    let sent = try XCTUnwrap(calls.first)
    let id = try XCTUnwrap(sent["envelope"]?["clientOperationId"])
    let returned: JSONValue = [
      "messageId": id, "position": 1, "state": "returned", "body": sent["body"] ?? .null
    ]
    let page: JSONValue = ["queuedMessages": .array([returned])]
    store.updateQueue(page, submissions: .null)
    XCTAssertEqual(draft.input, original)
    draft.text += " edited"
    store.updateQueue(page, submissions: .null)
    XCTAssertEqual(draft.text, original.text + " edited")
    let failed: JSONValue = [
      "messageId": "other", "position": 1, "state": "waiting", "pausedReason": "send_failed",
      "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "Held"]]]
    ]
    store.updateQueue(["queuedMessages": .array([failed])], submissions: .null)
    let card = try XCTUnwrap(draft.queue.cards.first { draft.canRecover($0) })
    await store.copyQueued(card, to: draft)
    await store.copyQueued(card, to: draft)
    XCTAssertEqual(draft.text, "Held\n" + original.text + " edited")
    XCTAssertEqual(draft.attachments.items, original.images)
    XCTAssertFalse(draft.queue.cards.contains(where: { draft.canRecover($0) }))
    let ids = await sentIDs(rig)
    XCTAssertEqual(ids.count, 1)
    XCTAssertTrue(store.canSubmit(.queue))
  }

  func testSendNowFailureOffersThePersonalCardWithoutResending() async throws {
    for state in ["rejected", "operation_unknown"] {
      let rig = try await Rig()
      defer { rig.stop() }
      let store = try await composer(rig, custom: false)
      let draft = store.activeDraft
      let row: JSONValue = [
        "messageId": "held", "position": 1, "state": "waiting",
        "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "Queued"]]]
      ]
      let page: JSONValue = [
        "sessionId": "review-chat", "fence": 7, "items": [], "queuedMessages": .array([row])
      ]
      store.updateQueue(page, submissions: .null)
      let card = try XCTUnwrap(draft.queue.cards.first)
      let peer = rig.east.peer
      await peer.on("agentSession.history") { _ in ["page": page] }
      await peer.on("agentSession.queuedMessageSend") { params in
        if state == "operation_unknown" { return ["ok": false, "refusal": ["code": .string(state)]] }
        let id = params?["envelope"]?["clientOperationId"] ?? .null
        return [
          "ok": true,
          "value": [
            "clientMessageId": id,
            "submission": ["clientMessageId": id, "queuedMessageId": "held", "dispatchState": "rejected"]
          ]
        ]
      }
      draft.text = "Another"
      XCTAssertTrue(store.canSendNow(card))
      await store.sendQueued(card, in: draft)
      XCTAssertNil(draft.action)
      XCTAssertNotNil(draft.actionError)
      XCTAssertEqual(draft.text, "Another")
      XCTAssertTrue(draft.canRecover(card))
      await store.copyQueued(card, to: draft)
      XCTAssertEqual(draft.text, "Queued\nAnother")
      XCTAssertFalse(draft.queue.cards.contains(where: { draft.canRecover($0) }))
      XCTAssertNil(draft.actionError)
      XCTAssertTrue(store.canSubmitDraft)
      let sent = await sentIDs(rig)
      XCTAssertTrue(sent.isEmpty)
      let attempts = await calls(rig, "agentSession.queuedMessageSend")
      XCTAssertEqual(attempts.count, 1)
    }
  }

  func testLateAcknowledgementWithdrawsOnlyTheUneditedRecoveredPart() throws {
    let draft = ChatDraft()
    let saved = ChatDraft.Input(text: "First", images: [.init(name: "one", data: Data([1]))])
    draft.begin("first", fields: [:], input: saved, pick: nil)
    draft.text = "Second"
    XCTAssertTrue(
      draft.pasteText(String(repeating: "a", count: 32768), selection: NSRange(location: 3, length: 0)))
    draft.attachments.replace([.init(name: "two", data: Data([2]))])
    let later = draft.input
    draft.uncertain()
    let merged = draft.input
    XCTAssertEqual(merged.text, "First\nSecond")
    draft.hold(starting: true)
    XCTAssertEqual(draft.input, later)
    XCTAssertNil(draft.deliveryWarning)
    draft.recoverDraft()
    XCTAssertEqual(draft.input, merged)
  }

  func testReturnedMessageDoesNotReappearAfterEditingAndSendingANewerDraft() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig, custom: false)
    let draft = store.activeDraft
    draft.queuedInputs["old"] = .init(text: "First")
    draft.text = "Second"
    let row: JSONValue = [
      "messageId": "old", "position": 1, "state": "returned",
      "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "First"]]]
    ]
    let page: JSONValue = ["queuedMessages": .array([row])]
    store.updateQueue(page, submissions: .null)
    XCTAssertEqual(draft.text, "Second")
    await store.submit(draft)
    store.updateQueue(page, submissions: .null)
    XCTAssertTrue(draft.input.empty)
    let card = try XCTUnwrap(draft.queue.cards.first { draft.canRecover($0) })
    await store.copyQueued(card, to: draft)
    XCTAssertEqual(draft.text, "First")
    XCTAssertTrue(draft.queuedInputs.isEmpty)
  }

  func testFailedHandoffWithoutACardIsRecoveredOnlyOnce() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig, custom: false)
    let draft = store.activeDraft
    draft.queuedInputs["old"] = .init(text: "First")
    draft.text = "Second"
    let row: JSONValue = [
      "clientMessageId": "handoff", "queuedMessageId": "old", "dispatchState": "rejected",
      "rejection": ["kind": "notDelivered"]
    ]
    publish([row], to: store)
    XCTAssertEqual(draft.text, "First\nSecond")
    XCTAssertNotNil(draft.sendError)
    draft.text += "!"
    publish([row], to: store)
    XCTAssertEqual(draft.text, "First\nSecond!")
    XCTAssertNil(draft.sendError)
    XCTAssertTrue(store.canSubmitDraft)
    XCTAssertTrue(draft.queuedInputs.isEmpty)
  }

  func testEmptyPausedQueueCanBeResumedBeforeRetry() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig, custom: false)
    let draft = store.activeDraft
    draft.text = "Ready"
    store.updateQueue(["queuedMessages": [], "queuePause": ["reason": "send_failed"]], submissions: .null)
    XCTAssertFalse(store.canSubmit(.message))
    XCTAssertTrue(store.canResumeQueue)
    await rig.east.peer.on("agentSession.queuedMessagesResume") { _ in
      ["ok": true, "value": ["resumed": true]]
    }
    await rig.east.peer.on("agentSession.history") { _ in
      ["page": ["sessionId": "review-chat", "fence": 7, "queuedMessages": []]]
    }
    await store.resumeQueue(draft)
    XCTAssertTrue(store.canSubmitDraft)
    XCTAssertNil(draft.action)
    XCTAssertEqual(draft.text, "Ready")
    let sent = await sentIDs(rig)
    XCTAssertTrue(sent.isEmpty)
  }

  func testIdenticalModelRefreshDoesNotCancelValidatedSend() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig)
    let draft = store.activeDraft
    let before = await calls(rig, "agentSession.history").count
    let reply = await rig.east.peer.holdNextReply(to: "agentSession.history")
    defer { reply.finish() }
    let pending = Task { await self.send("Ready", in: store) }
    try await until { await self.calls(rig, "agentSession.history").count > before }
    await store.loadModels(for: draft)
    reply.yield(["page": ["sessionId": "review-chat", "fence": 7, "working": false]])
    await pending.value
    let sent = await calls(rig, "agentSession.send")
    XCTAssertEqual(sent.count, 1)
    XCTAssertEqual(sent.first?["selection"], .object(pick.options))
    XCTAssertNil(store.lastErrorMessage)
    XCTAssertTrue(draft.input.empty)
  }

  func testOnlyTheChosenPersonalQueueCardCanBeCopied() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await composer(rig, custom: false)
    let draft = store.activeDraft
    func row(_ id: String, _ position: Int, mail: Bool = false) -> JSONValue {
      var body: [String: JSONValue] = [
        "kind": "message", "role": "user", "blocks": [["type": "text", "text": .string(id)]]
      ]
      if mail { body["from"] = ["kind": "agent"] }
      return [
        "messageId": .string(id), "position": .int(Int64(position)), "body": .object(body),
        "state": "returned"
      ]
    }
    let rows = [row("A", 0), row("B", 1), row("Mail", 2, mail: true)]
    store.updateQueue(["queuedMessages": .array(rows)], submissions: .null)
    let cards = draft.queue.cards
    XCTAssertEqual(cards.filter { draft.canRecover($0) }.map(\.id), ["A", "B"])
    let last = try XCTUnwrap(cards.last)
    await store.copyQueued(last, to: draft)
    XCTAssertTrue(draft.input.empty)
    let second = try XCTUnwrap(cards.first { $0.id == "B" })
    await store.copyQueued(second, to: draft)
    XCTAssertEqual(draft.text, "B")
    XCTAssertEqual(cards.filter { draft.canRecover($0) }.map(\.id), ["A"])
    store.updateQueue(["queuedMessages": []], submissions: .null)
    let stale = try XCTUnwrap(cards.first)
    await store.copyQueued(stale, to: draft)
    XCTAssertEqual(draft.text, "B")
  }

  func testADraftStaysWhileOrcaCanStillGiveItsTextBack() throws {
    var drafts = ChatDraftCache()
    drafts.select("first")
    let first = drafts.active
    first.begin("one", fields: [:], input: .init(text: "Kept"), pick: nil)
    try first.recordAdmission(["dispatchState": "pending"])
    for n in 0..<32 { drafts.select("other-\(n)") }
    drafts.select("first")
    XCTAssertTrue(drafts.active === first)
  }
}
