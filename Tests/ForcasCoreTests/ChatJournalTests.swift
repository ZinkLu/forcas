import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class ChatJournalTests: XCTestCase {
  private func item(
    _ key: String, _ position: Int, _ body: JSONValue, revision: Int = 1, turn: String = "t",
    agent: String? = nil
  ) throws -> OrcaChatItem {
    var fields: [String: JSONValue] = [
      "itemId": .string(key), "sequence": .int(Int64(position)), "revision": .int(Int64(revision)),
      "turnScope": ["kind": "turn", "turnItemId": .string(turn)], "body": body
    ]
    fields["agentId"] = agent.map { .string($0) }
    return try XCTUnwrap(OrcaChatItem.parse(.object(fields)))
  }

  private func message(_ blocks: [JSONValue], role: String = "assistant") -> JSONValue {
    ["kind": "message", "role": .string(role), "blocks": .array(blocks)]
  }

  func testFoldAndUnfoldPreserveToolResultsThoughtAndPicturesAtTheirPosition() throws {
    let call: JSONValue = [
      "type": "tool-call", "name": "Read", "callId": "c", "input": ["path": "/tree/graph.png"],
      "state": "running"
    ]
    let response: JSONValue = ["type": "tool-result", "callId": "c", "output": "image"]
    let other: JSONValue = [
      "kind": "tool-call", "name": "bash", "callId": "b", "state": "completed",
      "outputImagePaths": ["/tree/graph.png", "/tree/other.png"]
    ]
    let input = [
      try item("a", 1, message([call])),
      try item("x", 2, message([response], role: "user")),
      try item("e", 3, message([])),
      try item("i", 4, ["kind": "status", "text": "Indexing"]),
      try item("r", 5, message([["type": "text", "text": "check it"]], role: "reasoning")),
      try item("b", 6, other),
      try item(
        "answer", 7,
        message([
          ["type": "text", "text": "before"], ["type": "image-ref", "path": "/tree/result.png"],
          ["type": "text", "text": "after"]
        ]))
    ]
    let rows = ChatPresentation.rows(input)
    XCTAssertEqual(rows.count, 4)
    let run = try XCTUnwrap(rows.first)
    XCTAssertEqual(run.id, "a")
    XCTAssertEqual(run.actions.map(\.id), ["a", "i", "r", "b"])
    XCTAssertFalse(run.executing)
    let details = ChatActivity(run.actions)
    XCTAssertEqual(details.title, "2 steps completed")
    XCTAssertTrue(details.records[0].detail.contains("image"))
    XCTAssertEqual(run.images.map(\.source), [.path("/tree/graph.png"), .path("/tree/other.png")])
    XCTAssertEqual(rows[1].item.kind, .assistantMessage(text: "before", isStreaming: false))
    XCTAssertEqual(rows[2].images.first?.source, .path("/tree/result.png"))
    XCTAssertEqual(rows[3].item.kind, .assistantMessage(text: "after", isStreaming: false))
    XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
    let failed = try item(
      "x", 2,
      message([["type": "tool-result", "callId": "c", "isError": true, "output": "denied"]], role: "tool"),
      revision: 2)
    let next = BotStatusReducer.mergeChatBatch(
      existing: input, addedOrUpdated: [failed, input[1]], removedItemIds: [])
    let corrected = try XCTUnwrap(ChatPresentation.rows(next).first)
    XCTAssertEqual(corrected.failures, 1)
    // A failed read contributes no preview. The later tool still owns both of its outputs.
    XCTAssertEqual(corrected.images.map(\.source), [.path("/tree/graph.png"), .path("/tree/other.png")])
    XCTAssertEqual(corrected.actions.last?.id, "b")
    XCTAssertEqual(ChatActivity(corrected.actions).records.first?.error, "denied")
    let removed = BotStatusReducer.mergeChatBatch(existing: next, addedOrUpdated: [], removedItemIds: ["x"])
    XCTAssertTrue(try XCTUnwrap(ChatPresentation.rows(removed).first).executing)
  }

  func testReusedCallIDsMatchOldestUnpairedCallWithoutOverwritingOrphans() throws {
    func call(_ name: String, _ id: String) -> JSONValue {
      ["type": "tool-call", "name": .string(name), "callId": .string(id), "state": "running"]
    }
    func result(_ output: String, _ id: String? = "same") -> JSONValue {
      var block: [String: JSONValue] = ["type": "tool-result", "output": .string(output)]
      block["callId"] = id.map { .string($0) }
      return .object(block)
    }
    let journal = [
      try item("orphan", 1, message([result("early")], role: "tool")),
      try item("a", 2, message([call("Read", "same"), call("Edit", "other"), call("Write", "same")])),
      try item("r", 3, message([result("first"), result("second")], role: "tool")),
      try item("s", 4, message([result("third", nil), result("extra")], role: "tool")),
      try item("b", 5, message([call("Read", "same")])),
      try item("t", 6, message([result("last")], role: "tool"))
    ]
    let revision = try item(
      "r", 3, message([result("updated"), result("second")], role: "tool"), revision: 4)
    let current = BotStatusReducer.mergeChatBatch(
      existing: journal, addedOrUpdated: [revision, journal[2]], removedItemIds: [])
    let actions = ChatPresentation.rows(current).flatMap(\.actions)
    let outputs = actions.compactMap { item -> String? in
      guard case .toolCall(_, _, _, let output) = item.kind else { return nil }
      return output
    }
    XCTAssertEqual(outputs, ["early", "updated", "third", "second", "extra", "last"])
    XCTAssertEqual(Set(actions.map(\.id)).count, 6)
    let rows = ChatPresentation.rows([
      try item(
        "embedded", 1,
        [
          "kind": "tool-call", "name": "Read", "state": "completed", "callId": "same",
          "output": ["head": "inline"]
        ]),
      try item("next", 2, message([call("Write", "same"), result("next")]))
    ])
    XCTAssertEqual(ChatActivity(try XCTUnwrap(rows.first).actions).records.map(\.detail), ["inline", "next"])
  }

  func testCodexImageMarkersKeepActualProseAndDeduplicateWithinOneProducer() throws {
    let source: JSONValue = ["type": "image-ref", "path": "/private/tmp/graph.png"]
    let view: JSONValue = ["type": "text", "presentation": "image-operation", "text": "Viewed image"]
    let generated: JSONValue = ["type": "text", "presentation": "generated-image", "text": "Generated image"]
    let saved: JSONValue = ["type": "image-ref", "path": "/tmp/output.png"]
    let rows = ChatPresentation.rows([
      try item(
        "read", 1,
        [
          "kind": "tool-call", "name": "Read", "state": "completed",
          "input": ["file_path": "/private/tmp/graph.png"]
        ]),
      try item("view", 2, message([view, source])),
      try item("new", 3, message([generated, saved])),
      try item(
        "answer", 4,
        message([["type": "text", "text": "Result"], saved, ["type": "text", "text": "After"]])),
      try item("user", 5, message([view], role: "user")),
      try item("next", 6, message([view, source]), turn: "next"),
      try item("prose", 7, message([["type": "text", "text": "Generated image"]])),
      try item(
        "failed", 8,
        message([["type": "text", "presentation": "image-operation", "text": "Image generation failed"]]))
    ])
    XCTAssertEqual(rows.flatMap(\.images).map(\.origin), [.tool, .generated, .viewed])
    XCTAssertEqual(rows.map(\.id).prefix(3), ["read", "new", "answer"])
    XCTAssertTrue(rows.contains { $0.item.kind == .assistantMessage(text: "After", isStreaming: false) })
    XCTAssertTrue(rows.contains { $0.item.kind == .userMessage(text: "Viewed image") })
    XCTAssertTrue(
      rows.contains { $0.item.kind == .assistantMessage(text: "Generated image", isStreaming: false) })
    XCTAssertEqual(rows.last?.item.annotation, .notice(.failure))
    let typed = try item(
      "mixed", 10, message([view, source, generated, saved, ["type": "text", "text": "Final answer"]]))
    XCTAssertEqual(typed.fragments.count, 3)
    let untrusted = try item(
      "user", 11,
      message(
        [
          [
            "type": "tool-call", "name": "Read", "state": "completed", "input": ["path": "/tmp/private.png"],
            "outputImagePaths": ["/tmp/thumbnail.png"]
          ]
        ], role: "user"))
    XCTAssertTrue(ChatPresentation.rows([untrusted]).flatMap(\.images).isEmpty)
  }

  func testReturnUsesQueueThenSteerWithoutChangingAnExplicitIntent() {
    func actions(_ canQueue: Bool, _ canSteer: Bool, compacting: Bool = false, blocked: Bool = false)
      -> ChatReplyActions
    {
      let flags = OrcaModelCapabilities(status: [
        "capabilities": canQueue ? ["agent-session.queued-messages.v2"] : []
      ])
      let permissions = OrcaFollowUps(
        agent: "a",
        inventory: ["agents": [["agent": "a", "capabilities": ["steering": canSteer ? "inject" : "queue"]]]],
        capabilities: flags)
      return ChatReplyActions(
        working: true, permissions: permissions, compacting: compacting, blocked: blocked)
    }
    XCTAssertEqual(actions(true, true).primary, .queue)
    XCTAssertTrue(actions(true, true).steer)
    XCTAssertEqual(actions(true, false).primary, .queue)
    XCTAssertFalse(actions(true, false).steer)
    XCTAssertEqual(actions(false, true).primary, .steer)
    XCTAssertFalse(actions(true, true, compacting: true).steer)
    XCTAssertEqual(actions(true, true, compacting: true).primary, .queue)
    XCTAssertNil(actions(false, true, compacting: true).primary)
    XCTAssertNil(actions(true, true, blocked: true).primary)
    XCTAssertNil(actions(false, false).primary)
  }

  func testRunsNeverCrossOwnersTurnProseWarningsLiveThoughtsOrRequests() throws {
    let action: JSONValue = ["kind": "tool-call", "name": "bash", "callId": "same", "state": "running"]
    let rows = ChatPresentation.rows([
      try item("a", 1, action),
      try item("b", 2, action, agent: "child"),
      try item("c", 3, action, turn: "other"),
      try item("d", 4, ["kind": "status", "tone": "warning", "text": "Blocked"]),
      try item(
        "e", 5,
        [
          "kind": "message", "role": "reasoning", "state": "running",
          "blocks": [["type": "text", "text": "live"]]
        ]),
      try item("f", 6, message([["type": "text", "text": "prose"]])),
      try item(
        "g", 7,
        [
          "kind": "question", "question": "Choose", "resolution": ["state": "pending"],
          "options": [["id": "yes", "label": "Yes"]]
        ])
    ])
    XCTAssertEqual(rows.map(\.id), ["a", "b", "c", "d", "e", "f", "g"])
    XCTAssertTrue(rows[6].item.isPendingPrompt)
    XCTAssertEqual(rows[3].item.annotation, .notice(.warning))
  }

  func testWorkflowInterruptionIsAttachedToTheTurnThatHitTheLimit() throws {
    let workflow: JSONValue = [
      "type": "background-task", "taskId": "w", "kind": "workflow", "label": "Review",
      "state": "done", "usageLimitedAgents": 2, "usageLimitTurnItemId": "second"
    ]
    let task = try item("task", 1, message([workflow]), turn: "first")
    let success: JSONValue = ["kind": "turn", "state": "completed", "outcome": "success"]
    let first = try item("first", 2, success, turn: "first")
    let second = try item("second", 3, success, turn: "second")
    let third = try item("third", 4, success, turn: "third")
    let result = ChatPresentation.rows([task, first, second, third])
    XCTAssertEqual(result.map(\.id), ["task", "second"])
    XCTAssertEqual(result.last?.item.annotation, .notice(.warning))
    XCTAssertEqual(result.last?.item.kind, .systemNote(text: "2 agents stopped at the usage limit."))
    XCTAssertEqual(result.first?.item.card?.workflowLimit?.agents, 2)
    let same = try item("same", 1, message([workflow]), turn: "second")
    XCTAssertEqual(ChatPresentation.rows([same, second]).map(\.id), ["same"])
  }

  func testCompactionNeedsTypedEvidenceAndFailuresSurviveReplay() throws {
    let command = try item(
      "cmd", 1,
      [
        "kind": "message", "role": "user", "command": ["name": "compact"],
        "blocks": [["type": "text", "text": "/compact"]]
      ])
    let failure = try item(
      "t", 2, ["kind": "turn", "state": "completed", "userItemId": "cmd", "outcome": "failure"])
    let skipped = try item(
      "skip", 3,
      ["kind": "status", "presentation": "compaction-skipped", "tone": "warning", "text": "Too short"])
    let literal = try item("text", 4, message([["type": "text", "text": "Context compacted"]]))
    let real = try item(
      "status", 5, ["kind": "status", "presentation": "compaction", "text": "Context compacted"])
    XCTAssertEqual(ChatPresentation.rows([command, failure]).last?.item.annotation, .notice(.failure))
    let replay = ChatPresentation.rows([command, failure, skipped, literal, real])
    XCTAssertEqual(replay.map(\.id), ["cmd", "skip", "text", "status"])
    XCTAssertEqual(
      replay.map(\.item.annotation), [.compactCommand, .notice(.skipped), .plain, .notice(.compacted)])
    var live = ChatLiveTurn()
    live.observe(
      ["working": true, "activity": ["turnId": "t", "text": "Compacting the conversation"]], snapshot: true)
    XCTAssertNotNil(live.activity)
    live.observe(["working": true], snapshot: false)
    XCTAssertNotNil(live.activity)
    live.observe(["activity": .null], snapshot: false)
    XCTAssertNil(live.activity)
  }

  func testQueueWholePublicationsAndLateReceiptsDoNotDuplicateHandoffs() throws {
    let card: JSONValue = [
      "messageId": "q", "state": "waiting", "position": 1, "steers": true,
      "body": ["blocks": [["type": "text", "text": "check"]]]
    ]
    var queue = ChatQueue()
    let initial = queue.version
    queue.publish(["queuedMessages": [card, card]], submissions: .null)
    XCTAssertEqual(queue.cards.count, 1)
    XCTAssertTrue(queue.cards.first?.steering == true)
    queue.publish(
      [:],
      submissions: [
        "submissions": [["clientMessageId": "new", "queuedMessageId": "q", "dispatchState": "pending"]]
      ])
    XCTAssertTrue(queue.cards.isEmpty)
    queue.publish(["queuedMessages": .null], submissions: .null)
    queue.acknowledge(try XCTUnwrap(OrcaQueueCard(card)), versionAtSend: initial)
    XCTAssertTrue(queue.cards.isEmpty)
    queue.publish(
      [
        "queuePause": ["reason": "failed"],
        "queuedMessages": [["messageId": "q", "state": "returned", "position": 0]]
      ], submissions: .null)
    XCTAssertEqual(queue.cards.first?.state, .returned)
    XCTAssertEqual(queue.pause, "failed")
    queue.publish(
      [:],
      submissions: [
        "submissions": [["clientMessageId": "held", "handoverRecorded": true, "dispatchState": "pending"]]
      ])
    XCTAssertTrue(queue.hidden.contains("orca:held"))
    queue.publish(
      [:],
      submissions: [
        "submissions": [
          [
            "clientMessageId": "held", "handoverRecorded": true, "handedOverAt": 150,
            "dispatchState": "pending"
          ]
        ]
      ])
    XCTAssertFalse(queue.hidden.contains("orca:held"))
  }

  func testLeavingARecordedHandoffNeverCreatesADuplicateDraft() throws {
    let draft = ChatDraft()
    draft.lastInput = .init(text: "queued input")
    draft.lastOperation = "recorded"
    try draft.recordAdmission(["dispatchState": "pending", "handoverRecorded": true])
    draft.releaseDispatch()
    XCTAssertTrue(draft.text.isEmpty)
    XCTAssertFalse(draft.awaitingDispatch)
    XCTAssertFalse(draft.dispatchConfirmed)
    XCTAssertEqual(draft.observedOperation, "recorded")
    let returned = ChatDispatchRefusal(["dispatchState": "rejected", "queuedMessageId": "recorded"])
    XCTAssertTrue(returned.keptInQueue)

    draft.lastOperation = "lost"
    draft.awaitingDispatch = true
    draft.releaseDispatch()
    XCTAssertEqual(draft.text, "queued input")
    XCTAssertNotNil(draft.deliveryWarning)
    XCTAssertFalse(draft.awaitingDispatch)
    draft.confirmed()
    XCTAssertTrue(draft.text.isEmpty)
  }

  func testLateEvidenceCannotOverwriteNewTypingOrAnotherDraft() {
    var cache = ChatDraftCache()
    cache.select("first")
    let first = cache.active
    first.lastInput = .init(text: "queued")
    first.uncertain()
    XCTAssertEqual(first.text, "queued")
    first.text = "new work"
    cache.select("other")
    cache.active.text = "unrelated"
    first.confirmed()
    XCTAssertEqual(first.text, "new work")
    XCTAssertEqual(cache.active.text, "unrelated")
    XCTAssertNil(first.deliveryWarning)
  }
}
