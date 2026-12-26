import Foundation
import Observation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

@MainActor
final class ChatPresentationTests: XCTestCase {
  private func response(_ text: String, rev: Int = 1, id: String = "reply") -> OrcaChatItem {
    OrcaChatItem(
      itemId: id, sequence: 3, revision: rev, observedAt: 0,
      kind: .assistantMessage(text: text, isStreaming: true))
  }

  func testQuietBotControlsDoNotConsumeUserOrProjectTextOrMutateAppendBase() throws {
    func answer(_ text: String, _ live: Bool = false) -> OrcaChatItem {
      .init(itemId: "a", sequence: 2, kind: .assistantMessage(text: text, isStreaming: live))
    }
    let human = OrcaChatItem(itemId: "u", sequence: 1, kind: .userMessage(text: "NO_REPLY"))
    for marker in ["NO_REPLY", "**NO_REPLY.**", " `NO_REPLY`!  ", "_NO_REPLY_"] {
      let item = answer(marker)
      XCTAssertEqual(ChatPresentation.rows([human, item], bot: true).map(\.id), ["u"])
      XCTAssertEqual(ChatPresentation.rows([item]).first?.item, item)
    }
    let original = answer("Done\n **NO_REPLY**")
    let part = try XCTUnwrap(ChatPresentation.rows([original], bot: true).first?.item)
    XCTAssertEqual(part.id, original.id)
    XCTAssertEqual(part.kind, .assistantMessage(text: "Done", isStreaming: false))
    XCTAssertEqual(original.kind, .assistantMessage(text: "Done\n **NO_REPLY**", isStreaming: false))
    XCTAssertTrue(ChatPresentation.rows([answer("NO_R", true)], bot: true).isEmpty)
    for text in ["XNO_REPLY", "NO_REPLY is a marker", "NO_R", "no_reply"] {
      let row = answer(text)
      XCTAssertEqual(ChatPresentation.rows([row], bot: true).first?.item, row)
    }
  }

  func testQuietAutomationHidesSettledActivityButKeepsCardsAndFailures() throws {
    func row(_ id: String, _ body: JSONValue) throws -> OrcaChatItem {
      try XCTUnwrap(
        OrcaChatItem.parse([
          "itemId": .string(id), "sequence": 1, "turnScope": ["kind": "turn", "turnItemId": "t"],
          "body": body
        ]))
    }
    let opener = try row("auto", ["kind": "message", "role": "user", "automationRun": ["name": "Run"]])
    let tool = try row("call", ["kind": "tool-call", "name": "Read", "state": "completed"])
    let answer = try row(
      "answer",
      [
        "kind": "message", "role": "assistant",
        "blocks": [["type": "text", "text": "NO_REPLY"]]
      ])
    for outcome in ["success", "failure"] {
      let turn = try row(
        "t", ["kind": "turn", "state": "completed", "workedSeconds": 0, "outcome": .string(outcome)])
      let rows = ChatPresentation.rows([opener, tool, answer, turn], working: false, bot: true)
      XCTAssertEqual(rows.map(\.id), outcome == "success" ? ["auto"] : ["auto", "call"])
    }
  }

  func testDistinctSiblingLabelsReserveExistingNamesWithoutChangingIdentity() {
    let chats = ["Chat", "Chat (1)", "Chat", "Review"].enumerated().map { index, name in
      OrcaBotChatRow(
        id: "s\(index)", title: name, lastActivityAt: 0, lastAsked: nil, lastSaid: nil,
        home: false, closed: false)
    }
    let names = WorkspaceTitles.chats(chats)
    XCTAssertEqual(names["s0"], "Chat (2)")
    XCTAssertEqual(names["s1"], "Chat (1)")
    XCTAssertEqual(names["s2"], "Chat (3)")
    XCTAssertEqual(names["s3"], "Review")
    let tabs = chats.map { OrcaWorkspaceTab(chat: $0) }
    let rendered = WorkspaceTitles.tabs(tabs)
    XCTAssertEqual(Set(rendered.values).count, tabs.count)
    XCTAssertEqual(rendered[.chat("s2")], names["s2"])
    XCTAssertEqual(tabs[2].title, "Chat")
  }

  func testSameRevisionAppendsAndGraphemeBoundaries() {
    let first = response("中文 e")
    XCTAssertEqual(ChatAppend(before: nil, after: first)?.count, 4)
    XCTAssertNil(ChatAppend(before: first, after: response("中文 e\u{301}")))
    XCTAssertEqual(ChatAppend(before: first, after: response("中文 e\u{301}好"))?.count, 1)
    XCTAssertEqual(ChatAppend(before: response("👩"), after: response("👩‍💻 编程"))?.count, 3)
    XCTAssertEqual(
      ChatAppend(before: first, after: response("中文 e" + String(repeating: "文", count: 512)))?.count, 96)
    XCTAssertNil(ChatAppend(before: first, after: response("中文 e", rev: 2)))
    XCTAssertNil(ChatAppend(before: first, after: response("改写了", rev: 2)))
    XCTAssertNil(ChatAppend(before: first, after: response("中文 edit", rev: 0)))
    XCTAssertNil(ChatAppend(before: first, after: response("中文 edit", id: "other")))
  }

  func testSnapshotCatchUpAndCompletionNeverReplayOrKeepABacklog() {
    let store = ForcasStore(credentialStore: SessionCredentials())
    defer { store.stop() }
    store.installChatPage(
      ["working": true, "liveCursor": ["epoch": "one", "sequence": 5], "hasNewer": true],
      items: [response("a")], polling: false)
    XCTAssertNil(store.liveTurn.append)
    func stamp(_ text: String, cursor: Int, working: Bool = true, epoch: String = "one") {
      store.stageBatch(
        ["working": .bool(working), "hasNewer": false],
        batch: [
          "cursor": ["epoch": .string(epoch), "sequence": .int(Int64(cursor))],
          "items": [
            [
              "itemId": "reply", "revision": 1, "sequence": 3,
              "body": [
                "kind": "message", "role": "assistant", "state": "running",
                "blocks": [["type": "text", "text": .string(text)]]
              ]
            ]
          ]
        ])
    }
    stamp("ab", cursor: 6)
    XCTAssertNil(store.liveTurn.append)
    stamp("should not replace", cursor: 1)
    stamp("wrong source", cursor: 7, epoch: "other")
    XCTAssertEqual(store.chatItems.first?.kind, response("ab").kind)
    for step in 7..<265 { stamp("ab-" + String(step), cursor: step) }
    XCTAssertLessThanOrEqual(store.batchWindow.rows.count, 1)
    stamp("final", cursor: 265, working: false)
    XCTAssertNil(store.liveTurn.append)
    XCTAssertNil(store.batchWindow.task)
    XCTAssertTrue(store.batchWindow.rows.isEmpty)
    XCTAssertEqual(store.chatItems.map(\.kind), [response("final").kind])
    store.installChatPage(["working": true], items: [response("final resumed")], polling: false)
    XCTAssertNil(store.liveTurn.append)
  }

  func testActivityGroupingPreservesUsersCodeAndOrdinaryAssistantText() throws {
    let directive = #"::browser-complete{title="Checked test window"}"#
    XCTAssertEqual(ChatPresentation.browserEvent(response(directive).kind), "Checked test window")
    XCTAssertNil(ChatPresentation.browserEvent(.userMessage(text: directive)))
    XCTAssertNil(ChatPresentation.browserEvent(response("```\n" + directive + "\n```").kind))
    XCTAssertNil(ChatPresentation.browserEvent(response("Example " + directive).kind))
    let tool = OrcaChatItem(
      itemId: "one", sequence: 1,
      kind: .toolCall(
        name: "cua_repl/js",
        state: "running", inputSummary: "PRIVATE", outputPreview: "synthetic"))
    let user = OrcaChatItem(itemId: "user", sequence: 4, kind: .userMessage(text: directive))
    let groups = ChatPresentation.rows([tool, response(directive), user, response("done", id: "done")])
    XCTAssertEqual(groups.count, 3)
    let first = try XCTUnwrap(groups.first)
    XCTAssertTrue(first.isGroup && first.executing)
    XCTAssertEqual(first.activityTitle, "Computer use · 2")
    XCTAssertEqual(first.actions.first, tool)
    XCTAssertEqual(groups[1].item, user)
    XCTAssertEqual(
      ChatPresentation.summary(lead: nil, waiting: 2, paused: false, agent: "test"), "2 items waiting")
    let lead = OrcaSessionStatus(
      sessionId: "x", workspaceId: "tree", agent: "test", status: .working,
      toolName: "cua_repl/js", toolInput: "PRIVATE")
    XCTAssertEqual(
      ChatPresentation.summary(lead: lead, waiting: 0, paused: false, agent: "test"), "Computer use")
  }

  func testProviderStartupRefusalWarnsAboutReturnedCopyWithoutDuplicatingDraft() {
    let store = ForcasStore(credentialStore: SessionCredentials())
    defer { store.stop() }
    let draft = store.activeDraft
    draft.lastOperation = "request"
    draft.lastText = "recover me"
    draft.pendingResponse = true
    draft.originalSelection = .init(model: "a", effort: "high")
    let page: JSONValue = [
      "working": false,
      "submissions": [
        [
          "clientMessageId": "request", "dispatchState": "rejected",
          "keptAsQueuedMessageId": "returned", "reason": "never display raw diagnostics",
          "rejection": ["kind": "providerStartFailed"]
        ]
      ]
    ]
    store.installChatPage(page, items: [], polling: true)
    XCTAssertEqual(store.submissionProblems["orca:request"], "Not sent")
    XCTAssertTrue(draft.text.isEmpty)
    XCTAssertFalse(draft.pendingResponse)
    XCTAssertNil(draft.models.accepted)
    XCTAssertEqual(
      draft.deliveryWarning,
      "The agent stopped before it got your message. Check the copy in Orca’s queue before resending.")
    XCTAssertNil(store.lastErrorMessage)
    draft.acknowledgeDeliveryWarning()
    draft.text = "edited"
    store.installChatPage(page, items: [], polling: true)
    XCTAssertNil(draft.deliveryWarning)
    XCTAssertNil(draft.failedSubmission)
    XCTAssertEqual(draft.text, "edited")

    // Without a returned queue copy, refusal recovers the unsent text into the composer.
    draft.text = ""
    draft.lastOperation = "request-2"
    draft.lastText = "recover me"
    draft.pendingResponse = true
    let unqueued: JSONValue = [
      "working": false,
      "submissions": [
        [
          "clientMessageId": "request-2", "dispatchState": "rejected",
          "rejection": ["kind": "providerStartFailed"]
        ]
      ]
    ]
    store.installChatPage(unqueued, items: [], polling: true)
    XCTAssertEqual(draft.text, "recover me")
    XCTAssertEqual(store.lastErrorMessage, "The agent stopped before it got your message. Send it again.")
    XCTAssertNil(draft.deliveryWarning)
  }

  func testModelRejectedWithoutReturnedCopyIsDistinctFromStartupFailure() {
    let draft = ChatDraft()
    let record: JSONValue = [
      "dispatchState": "rejected", "rejection": ["kind": "modelUnavailable", "detail": "private"]
    ]
    XCTAssertThrowsError(try draft.recordAdmission(record)) { error in
      XCTAssertEqual(error.localizedDescription, "Choose an available model. Then send it again.")
    }
    XCTAssertNil(draft.deliveryWarning)
  }

  func testDraftCacheDoesNotEvictUnsentTextOrMisstateAdmission() throws {
    var drafts = ChatDraftCache()
    drafts.select("first")
    let original = drafts.active
    original.text = "Unsent"
    original.originalSelection = .init(model: "b", effort: "persistent")
    try original.recordAdmission([
      "dispatchState": "pending", "options": ["model": "b", "effort": "persistent"]
    ])
    XCTAssertNil(original.models.accepted)
    try original.recordAdmission(["dispatchState": "accepted", "options": ["model": "b", "effort": "low"]])
    XCTAssertNil(original.models.accepted)
    XCTAssertNotNil(original.models.notice)
    try original.recordAdmission([
      "dispatchState": "accepted", "options": ["model": "b", "effort": "persistent"]
    ])
    XCTAssertEqual(original.models.accepted, original.originalSelection)
    for n in 0..<32 { drafts.select("other-\(n)") }
    drafts.select("first")
    XCTAssertTrue(drafts.active === original)
    XCTAssertEqual(original.text, "Unsent")
    original.lastText = "Earlier"
    original.recoverDraft()
    XCTAssertEqual(original.text, "Unsent")
    original.text = ""
    original.restoreFailure()
    XCTAssertEqual(original.text, "Earlier")
  }
  func testMovingTailRetainsAnUpwardReaderButDropsUnrelatedHistory() {
    let raw: JSONValue = [
      "epoch": "one", "hasOlder": true, "window": ["oldest": ["epoch": "one", "sequence": 8]]
    ]
    var window = ChatHistoryWindow()
    func item(_ index: Int) -> OrcaChatItem {
      .init(itemId: "m\(index)", sequence: index, kind: .userMessage(text: "line \(index)"))
    }
    let initial = (8...14).map(item)
    _ = window.integrate(raw, rows: initial, existing: [], paused: false)
    let shifted: JSONValue = [
      "epoch": "one", "hasOlder": true, "window": ["oldest": ["epoch": "one", "sequence": 13]]
    ]
    let next = window.integrate(shifted, rows: (13...19).map(item), existing: initial, paused: true)
    XCTAssertEqual(next.map(\.sequence), Array(8...19))
    let reset: JSONValue = [
      "epoch": "two", "hasOlder": true, "window": ["oldest": ["epoch": "two", "sequence": 14]]
    ]
    let replacement = window.integrate(reset, rows: (14...18).map(item), existing: next, paused: true)
    XCTAssertEqual(replacement.map(\.sequence), Array(14...18))
    let boundary: JSONValue = [
      "epoch": "two", "hasOlder": true, "window": ["oldest": ["epoch": "two", "sequence": 15]],
      "items": [["body": ["kind": "status", "contextClear": ["reason": "test"]]]]
    ]
    _ = window.integrate(boundary, rows: [item(15)], existing: replacement, paused: true)
    XCTAssertFalse(window.hasOlder)
  }

  func testReturningAfterAClearCanPageBackToTheBoundaryButNotPastIt() throws {
    var window = ChatHistoryWindow()
    let clear = try XCTUnwrap(
      OrcaChatItem.parse([
        "itemId": "clear", "sequence": 2, "body": ["kind": "status", "contextClear": ["command": "clear"]]
      ]))
    let recent = OrcaChatItem(itemId: "6", sequence: 6, kind: .userMessage(text: "Recent"))
    let raw: JSONValue = [
      "epoch": "e", "window": ["oldest": ["epoch": "e", "sequence": 6]], "hasOlder": true
    ]
    _ = window.trim([clear], epoch: "e")
    _ = window.integrate(raw, rows: [recent], existing: [], paused: false)
    XCTAssertTrue(window.hasOlder, "Rows 3 through 5 are still available after the clear")
    XCTAssertEqual(window.head?.sequence, 6)
    let stale = OrcaChatItem(itemId: "1", sequence: 1, kind: .userMessage(text: "Cleared"))
    XCTAssertTrue(window.trim([stale]).isEmpty)
    XCTAssertEqual(window.head?.sequence, 6)
    XCTAssertEqual(window.trim([stale, clear, recent]).map(\.id), ["clear", "6"])
    XCTAssertNil(window.head)
    XCTAssertFalse(window.hasOlder)
  }

  func testHistoryAvailabilityChangesWithoutAVisibleRowDiff() {
    let store = ForcasStore()
    store.activeSessionId = "worker"
    let rows = [response("Same content")]
    let page: JSONValue = [
      "epoch": "e", "window": ["oldest": ["epoch": "e", "sequence": 3]], "hasOlder": true
    ]
    store.installChatPage(page, items: rows, polling: false)
    let changes = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      XCTAssertTrue(store.canLoadEarlier)
    } onChange: {
      changes.withLock { $0 += 1 }
    }
    store.installChatPage(page, items: rows, polling: false)
    XCTAssertEqual(changes.withLock { $0 }, 0)
    store.installChatPage(["epoch": "e", "hasOlder": false], items: rows, polling: false)
    XCTAssertFalse(store.canLoadEarlier)
    XCTAssertEqual(changes.withLock { $0 }, 1)
  }

  func testInstallChatPageShortCircuitsUnchangedPollsAndBatchesProjection() {
    let store = ForcasStore()
    store.activeSessionId = "s-poll"
    let first = OrcaChatItem(
      itemId: "m1", sequence: 1, revision: 1, kind: .userMessage(text: "Hello"))
    let second = OrcaChatItem(
      itemId: "m2", sequence: 2, revision: 1,
      kind: .assistantMessage(text: "Working on it", isStreaming: true))
    let raw: JSONValue = [
      "sessionId": "s-poll",
      "epoch": "e1",
      "working": true,
      "hasOlder": false,
      "hasNewer": false,
      "liveCursor": ["epoch": "e1", "sequence": 2],
      "actionablePromptIds": []
    ]

    store.installChatPage(raw, items: [first, second], polling: false)
    XCTAssertEqual(store.presentationRecomputeCount, 1)
    XCTAssertEqual(store.presentedRows.count, 2)

    // Identical polling ticks must short-circuit with zero additional projections.
    for _ in 0..<10 {
      store.installChatPage(raw, items: [first, second], polling: true)
    }
    XCTAssertEqual(store.presentationRecomputeCount, 1)

    // In-place live text append without a revision bump must still be detected.
    let streamed = OrcaChatItem(
      itemId: "m2", sequence: 2, revision: 1,
      kind: .assistantMessage(text: "Working on it now!", isStreaming: true))
    store.installChatPage(raw, items: [first, streamed], polling: true)
    XCTAssertEqual(store.presentationRecomputeCount, 2)
    XCTAssertEqual(store.liveTurn.append?.count, 5)

    // Changing only working state must still update liveTurn and re-project once.
    let finished: JSONValue = [
      "sessionId": "s-poll",
      "epoch": "e1",
      "working": false,
      "hasOlder": false,
      "hasNewer": false,
      "liveCursor": ["epoch": "e1", "sequence": 2],
      "actionablePromptIds": []
    ]
    store.installChatPage(finished, items: [first, streamed], polling: true)
    XCTAssertEqual(store.presentationRecomputeCount, 3)
    XCTAssertFalse(store.liveTurn.working)

    // Blank whitespace-only assistant/reasoning rows are still filtered identically.
    let blank = OrcaChatItem(
      itemId: "m3", sequence: 3, revision: 1,
      kind: .assistantMessage(text: " \n\t\r\n ", isStreaming: false))
    XCTAssertEqual(ChatPresentation.rows([first, blank]).count, 1)
  }
}
