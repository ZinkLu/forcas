import OrcaProtocol
import XCTest

@testable import ForcasChatUI

final class ChatContractTests: XCTestCase {
  func testApprovalButtonsSortByIntentWithoutChangingProviderOptions() {
    let options: [OrcaPromptOption] = [
      .init(id: "custom1", label: "Other"),
      .init(id: "no", label: "Reject", intent: "reject_once"),
      .init(id: "future2", label: "Host choice", intent: "future"),
      .init(id: "ok2", label: "Same", intent: "allow_always", preview: "command"),
      .init(id: "no2", label: "Always reject", intent: "reject_always"),
      .init(id: "ok", label: "Same", intent: "allow_once")
    ]
    let sorted = ChatPrompt.orderedApprovalOptions(options)
    XCTAssertEqual(sorted.map(\.id), ["ok", "ok2", "no", "no2", "custom1", "future2"])
    XCTAssertEqual(sorted[1], options[3])
    XCTAssertEqual(sorted.prefix(3).map(ChatPrompt.approvalLabel), ["Allow Once", "Always Allow", "Deny"])
    XCTAssertTrue(ChatPrompt.orderedApprovalOptions([]).isEmpty)
  }

  private func row(_ body: JSONValue, sequence: Int = 1) throws -> OrcaChatItem {
    try XCTUnwrap(
      OrcaChatItem.parse([
        "itemId": .string("item-\(sequence)"), "body": body, "sequence": .int(Int64(sequence))
      ]))
  }

  func testEveryBotFieldResolvesAndMultipleCardsKeepDistinctPresentationKeys() throws {
    var text: [String: JSONValue] = ["type": "text", "text": "Changes"]
    for (field, kind) in ChatCardRegistry.statusFields {
      let match = ChatCardRegistry.resolve(field)
      XCTAssertTrue(match.known)
      XCTAssertEqual(match.name, kind)
      text[field] = ["title": .string(field)]
    }
    let item = try row(["kind": "message", "blocks": [.object(text)]])
    XCTAssertEqual(item.fragments.count, 9)
    XCTAssertEqual(item.fragments.last?.kind, .assistantMessage(text: "Changes", isStreaming: false))
    XCTAssertEqual(Set(item.fragments.map(\.id)).count, 9)
    XCTAssertEqual(Set(item.fragments.map(\.origin)), [item.id])
    XCTAssertEqual(Set(item.fragments.compactMap { $0.card?.name }), Set(ChatCardRegistry.statusFields.keys))
    XCTAssertEqual(ChatCardRegistry.botKinds.count, 10)
    XCTAssertTrue(ChatCardRegistry.botKinds.allSatisfy { ChatCardRegistry.resolve($0).known })
    XCTAssertEqual(ChatBlockRegistry.journalKinds.count, 14)
    XCTAssertEqual(ChatBlockRegistry.nativeBlocks.count, 7)
  }
  func testUnknownFutureDataStaysDisplayOnly() throws {
    let future = try row(["kind": "provider-new", "message": "An update", "privateField": "do not show"])
    let card = ChatCardContent(try XCTUnwrap(future.card))
    XCTAssertEqual(ChatBlockRegistry.resolve(future), .card)
    XCTAssertFalse(card.descriptor.known)
    XCTAssertTrue(card.descriptor.opensHost)
    XCTAssertEqual(card.lines, ["An update"])
    let text = try row([
      "kind": "message", "role": "assistant",
      "blocks": [
        ["type": "text", "text": "Before"], ["type": "extension-4", "title": "More"],
        ["type": "text", "text": "After"]
      ]
    ])
    XCTAssertEqual(text.fragments.map(ChatBlockRegistry.resolve), [.assistant, .card, .assistant])
  }
  func testApprovalIntentsAndUnknownSubjectDoNotGuess() throws {
    let types = [
      "allow_once": "Allow Once", "allow_always": "Always Allow", "reject_once": "Deny",
      "reject_always": "Always Deny"
    ]
    for (intent, title) in types {
      XCTAssertEqual(ChatPrompt.approvalLabel(.init(id: "X", label: "Raw", intent: intent)), title)
    }
    let approval = try row([
      "kind": "approval", "title": "Open", "subject": ["kind": "custom"],
      "options": [["id": "opt", "label": "Continue"]], "resolution": ["state": "pending"]
    ])
    XCTAssertEqual(approval.annotation, .needsOrca)
    XCTAssertNil(ChatPrompt.receipt(approval))
    let resolved = try row([
      "kind": "approval", "title": "Tool", "options": [["id": "once", "label": "OK", "intent": "allow_once"]],
      "resolution": ["state": "resolved", "selectedOptionId": "once"]
    ])
    XCTAssertEqual(ChatPrompt.receipt(resolved), "Selected · Allow Once")
  }
  func testStepperHonorsMultiSelectFreeTextAndOptionalAnswers() throws {
    let message = try row([
      "kind": "question",
      "questions": [
        [
          "id": "many", "question": "Choose", "multiSelect": true,
          "options": [["id": "a", "label": "A"], ["id": "b", "label": "B"]]
        ],
        ["id": "optional", "question": "Optional", "skippable": true, "options": [["id": "c", "label": "C"]]],
        [
          "id": "text", "question": "Why?", "freeTextQuestionId": "text",
          "freeTextInput": ["multiline": true], "options": []
        ]
      ]
    ])
    var state = QuestionStepper(message.detail.questions)
    XCTAssertEqual(state.shortcut(1), .option("a"))
    XCTAssertNil(state.shortcut(0))
    XCTAssertNil(state.shortcut(3))
    XCTAssertFalse(state.canAdvance)
    XCTAssertNil(state.advance(skipping: true))
    XCTAssertEqual(state.index, 0)
    state.select("forged")
    XCTAssertFalse(state.canAdvance)
    state.select("a")
    state.select("b")
    state.select("a")
    XCTAssertEqual(state.answer?.optionIDs, ["b"])
    state.advance()
    XCTAssertTrue(state.canAdvance)
    state.advance(skipping: true)
    XCTAssertEqual(state.shortcut(1), .text)
    state.type("  ")
    XCTAssertFalse(state.canSubmit)
    state.type("Yes")
    state.back()
    XCTAssertEqual(state.index, 1)
    state.advance(skipping: true)
    let result = try XCTUnwrap(state.advance())
    XCTAssertEqual(result.map(\.questionID), ["many", "optional", "text"])
    XCTAssertEqual(result.last?.other, "Yes")
    XCTAssertEqual(result.last?.wire, ["questionId": "text", "optionIds": [], "other": "Yes"])
  }
  func testQuestionGuardsAndResolvedReceipt() throws {
    let malformed = try row([
      "kind": "question",
      "questions": [
        [
          "id": "q", "question": "Pick",
          "options": [
            ["id": "x", "label": "A"], ["id": "x", "label": "B"]
          ]
        ]
      ]
    ])
    XCTAssertEqual(malformed.annotation, .needsOrca)
    let receipt = try row([
      "kind": "question",
      "questions": [
        ["id": "q", "question": "Pick", "options": [["id": "b", "label": "B"]]]
      ], "resolution": ["state": "resolved", "answers": [["questionId": "q", "optionIds": ["b"]]]]
    ])
    XCTAssertEqual(ChatPrompt.receipt(receipt), "Selected · B")
    let answered = try row([
      "kind": "question", "question": "Enter", "freeTextQuestionId": "q",
      "resolution": ["state": "resolved", "selectedOptionId": "q:Answer%20here"]
    ])
    XCTAssertEqual(ChatPrompt.receipt(answered), "Selected · Answer here")
  }
  func testRollupsRespectThinkingDiffAndToolBoundaries() throws {
    let rows: [OrcaChatItem] = try [
      row(["kind": "message", "role": "reasoning", "blocks": [["type": "text", "text": "Plan"]]]),
      row(["kind": "tool-call", "name": "read", "state": "completed"], sequence: 2),
      row(["kind": "tool-call", "name": "edit", "state": "completed"], sequence: 3),
      row(
        ["kind": "tool-call", "name": "bash", "input": ["command": "swift test"], "state": "completed"],
        sequence: 4),
      row(["kind": "diff", "path": "Some.swift", "patch": "-a\n+b"], sequence: 5)
    ].flatMap(\.fragments)
    let groups = ChatRow.sections([.init(item: rows[0], actions: rows)])
    XCTAssertEqual(groups.map { ChatBlockRegistry.resolve($0.item) }, [.thinking, .tool, .diff])
    XCTAssertEqual(ExecutionSummary(groups[1].actions).title, "Summary · 1 read · 1 edit · Tests passed")
    let failure = try row(["kind": "tool-call", "name": "bash", "input": "swift test", "state": "failed"])
    XCTAssertEqual(ExecutionSummary([failure]).title, "Summary · 1 failed")
  }
  func testMemoryAndAgentCardsOnlyShowDisplayFields() throws {
    let memory = ChatCardContent(.init("botMemoryUpdated", ["added": ["private"], "topics": ["one", "two"]]))
    XCTAssertEqual(memory.lines, ["1 added · 2 topics"])
    let mail = try row([
      "kind": "message", "role": "user", "from": ["kind": "agent", "senders": [["name": "Review"]]],
      "blocks": [["type": "text", "text": "Done"]]
    ])
    XCTAssertEqual(ChatBlockRegistry.resolve(mail), .mail)
    let goal = ChatCardContent(
      .init(
        "threadGoal", ["state": "set", "goal": ["objective": "Ship", "tokensUsed": 12, "tokenBudget": 32]]))
    XCTAssertEqual(goal.title, "Goal · Ship")
    XCTAssertEqual(goal.lines, ["12 / 32 tokens"])
  }
}

extension ChatContractTests {
  func testSubagentCardDisplaysOnlyCurrentOperationAndAllowlistedActivity() throws {
    let agent = try row([
      "kind": "message", "role": "assistant",
      "blocks": [
        [
          "type": "subagent", "id": "a", "groupId": "wave", "label": "Review", "state": "working",
          "agentType": "Explorer", "model": "M", "effort": "High", "tokens": 124,
          "operation": ["toolName": "read", "input": "Tests.swift"], "lastMessage": "Checking layout",
          "unknown": "internal"
        ]
      ]
    ])
    let content = ChatCardContent(try XCTUnwrap(agent.fragments.first?.card))
    XCTAssertEqual(content.title, "Agent · Review")
    XCTAssertEqual(
      content.lines,
      [
        "Explorer · M · High · 124 tokens", "read · Tests.swift", "Checking layout"
      ])
    let stopped = ChatCardContent(
      .init(
        "subagent",
        [
          "state": "stopped", "label": "Build", "operation": ["toolName": "read"]
        ]), fallback: "Build · stopped")
    XCTAssertTrue(stopped.lines.isEmpty)
  }
}
