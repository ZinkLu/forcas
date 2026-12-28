import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class IntegrationAuditTests: XCTestCase {
  private func row(_ id: String, _ seq: Int, _ body: JSONValue, scope: String? = "t") throws -> OrcaChatItem {
    var raw: [String: JSONValue] = ["itemId": .string(id), "sequence": .int(Int64(seq)), "body": body]
    if let scope { raw["turnScope"] = ["kind": "turn", "turnItemId": .string(scope)] }
    return try XCTUnwrap(OrcaChatItem.parse(.object(raw)))
  }

  private func message(_ text: String, role: String = "assistant") -> JSONValue {
    ["kind": "message", "role": .string(role), "blocks": [["type": "text", "text": .string(text)]]]
  }

  func testOnlyQuietNonHumanSuccessWithTimingHidesWork() throws {
    let turn = try row(
      "t", 2,
      ["kind": "turn", "state": "completed", "startedAt": 10, "completedAt": 10, "userItemId": "opener"])
    let tool = try row("work", 3, ["kind": "tool-call", "name": "Read", "state": "completed"])
    let marker = try row("marker", 6, message(" **NO_REPLY.** "))
    let mail = try row(
      "opener", 1,
      [
        "kind": "message", "role": "user", "from": ["name": "Worker"],
        "blocks": [["type": "text", "text": "review"]]
      ], scope: nil)
    let card = try row("card", 4, ["kind": "automation-saved", "title": "Nightly"])
    let answer = try row(
      "answer", 5,
      [
        "kind": "message", "role": "user", "origin": "card-answer",
        "blocks": [["type": "text", "text": "hidden"]]
      ])
    func ids(_ items: [OrcaChatItem]) -> [String] {
      ChatPresentation.rows(items, working: false, bot: true).map(\.id)
    }
    XCTAssertEqual(ids([turn, tool, marker]), [])
    XCTAssertEqual(ids([mail, turn, tool, card, answer, marker]), ["opener", "card"])
    let live = try row("growing", 6, message("Answer NO_R"))
    XCTAssertEqual(
      ChatPresentation.rows([live], working: true, bot: true).first?.item.kind,
      .assistantMessage(text: "Answer", isStreaming: false))
    XCTAssertEqual(
      ChatPresentation.rows([live], working: false, bot: true).first?.item.kind,
      .assistantMessage(text: "Answer NO_R", isStreaming: false))
    let untimed = try row("t", 2, ["kind": "turn", "state": "completed", "outcome": "success"])
    XCTAssertEqual(ids([mail, untimed, tool, marker]), ["opener", "work"])
    let opener = try row("opener", 1, message("please check", role: "user"), scope: nil)
    XCTAssertEqual(ids([opener, turn, tool, marker]), ["opener", "work"])
    for source in ["steer", "connector"] {
      let human = try row(
        "mid", 4,
        [
          "kind": "message", "role": "user", "origin": .string(source),
          "blocks": [["type": "text", "text": "also check"]]
        ])
      XCTAssertEqual(ids([mail, turn, tool, human, marker]), ["opener", "work", "mid"])
    }
    let diff = try row("patch", 4, ["kind": "diff", "path": "a", "patch": "+x"])
    XCTAssertFalse(ids([turn, tool, diff, marker]).isEmpty)
    let mixed = try row(
      "mixed", 6,
      [
        "kind": "message", "role": "assistant",
        "blocks": [
          ["type": "text", "text": "Keep"], ["type": "image-ref", "path": "a"],
          ["type": "text", "text": "NO_REPLY"]
        ]
      ])
    XCTAssertTrue(ids([turn, tool, mixed]).contains("work"))
  }

  func testCreationMustBeAnExecutedShellCommand() throws {
    let turn = try row("t", 1, ["kind": "turn", "state": "completed", "durationMs": 12])
    let marker = try row("last", 3, message("NO_REPLY"))
    for (script, keep) in [
      ("gh pr create --fill", true), ("push && glab mr create", true),
      ("echo gh pr create", false), ("echo \"gh pr create\"", false),
      ("cat <<'END'\nglab mr create\nEND", false),
      ("# gh pr create", false), ("printf x \\; gh pr create", false),
      ("git commit -m 'foo; gh pr create'", false)
    ] {
      let action = try row(
        "cmd", 2,
        ["kind": "tool-call", "name": "Bash", "state": "completed", "input": ["command": .string(script)]])
      XCTAssertEqual(
        !ChatPresentation.rows([turn, action, marker], working: false, bot: true).isEmpty, keep, script)
    }
  }

  func testNoiseDoesNotJoinInterruptedRunsOrConsumeUserXML() throws {
    let before = try row("one", 1, ["kind": "tool-call", "name": "Read", "state": "running", "callId": "c"])
    let after = try row("two", 3, ["kind": "tool-result", "callId": "c", "output": "OK"])
    for prefix in ["<system-reminder>", "<command-name a>", "<channel source=x>", "NO RESPONSE REQUESTED."] {
      let injected = try row("hidden", 2, message(prefix, role: "user"))
      let run = ChatPresentation.rows([before, injected, after])
      XCTAssertEqual(run.count, 1)
      XCTAssertFalse(try XCTUnwrap(run.first).executing)
    }
    let stop = try row("stop", 2, message("[Request interrupted by user]", role: "system"))
    XCTAssertEqual(ChatPresentation.rows([before, stop, after]).map(\.id), ["one", "two"])
    for sample in ["<system-reminder-custom>", "<channel>", "<user_query>", "<orca_context>"] {
      let user = try row("user", 2, message(sample, role: "user"))
      XCTAssertEqual(ChatPresentation.rows([user]).count, 1)
    }
    XCTAssertEqual(ChatPresentation.rows([try row("a", 1, message("<system-reminder>"))]).count, 1)
  }

  func testClearTrimsSamePageAndBlocksStaleLiveAndOlderRows() throws {
    let store = ForcasStore(credentialStore: SessionCredentials())
    defer { store.stop() }
    let page: JSONValue = [
      "epoch": "x", "hasOlder": true, "window": ["oldest": ["epoch": "x", "sequence": 1]]
    ]
    let clear: JSONValue = [
      "kind": "status", "contextClear": ["operationId": "op", "afterFence": 2, "clearedAt": 10]
    ]
    let initial = try [row("old", 1, message("old")), row("floor", 2, clear), row("new", 3, message("new"))]
    store.installChatPage(page, items: initial, polling: false)
    XCTAssertEqual(store.chatItems.map(\.id), ["floor", "new"])
    XCTAssertEqual(ForcasStore.latestForkItem(in: store.chatItems), "new")
    XCTAssertFalse(store.canLoadEarlier)
    store.stageBatch(
      [:],
      batch: [
        "items": [
          ["sequence": 4, "itemId": "clear", "body": clear],
          ["sequence": 5, "itemId": "after", "body": message("ok")]
        ]
      ])
    store.stageBatch([:], batch: ["items": [["sequence": 1, "itemId": "late", "body": message("stale")]]])
    XCTAssertEqual(store.chatItems.map(\.id), ["clear", "after"])
    XCTAssertNil(store.activeDraft.history.head)
    store.installChatPage(["epoch": "y"], items: [initial[0]], polling: false)
    XCTAssertEqual(store.chatItems.map(\.id), ["old"])
  }

  func testEvidenceOnlyCollapsesKnownResendsInSameInterval() {
    func record(_ id: String, _ state: String, _ time: Int64, _ payload: String = "p", sequence: Int64 = 2)
      -> JSONValue
    {
      [
        "clientMessageId": .string(id), "dispatchState": .string(state),
        "payloadFingerprint": .string(payload),
        "acceptedSequence": .int(sequence), "submittedAt": .int(time), "resolvedAt": 10
      ]
    }
    var evidence = ChatSubmissions()
    evidence.observe(
      [
        "submissions": [
          record("a", "rejected", 1), record("b", "accepted", 9),
          record("c", "accepted", 11, "different-image")
        ]
      ], items: [], floor: nil)
    XCTAssertEqual(evidence.problems["orca:a"], "Not sent")
    XCTAssertTrue(evidence.hidden.isEmpty)
    evidence.observe(["submissions": [record("d", "pending", 12)]], items: [], floor: nil)
    XCTAssertEqual(evidence.hidden, ["orca:a"])
    XCTAssertEqual(evidence.problems["orca:d"], "Sending…")
    evidence.observe(["submissions": [record("d", "accepted", 12)]], items: [], floor: nil)
    XCTAssertNil(evidence.problems["orca:d"])
    evidence.observe(
      ["submissions": [record("before", "rejected", 1), record("after", "accepted", 11, sequence: 5)]],
      items: [], floor: 4)
    XCTAssertTrue(evidence.hidden.isEmpty)
    XCTAssertNil(evidence.problems["orca:before"])
  }

  func testQueueHandoffAndMissingEvidenceAreNotSecondSends() throws {
    var records = ChatSubmissions()
    let echo = OrcaChatItem(itemId: "orca:q", sequence: 8, revision: -1, kind: .userMessage(text: "pending"))
    records.echo(echo, problem: "Sending…")
    records.observe(
      ["submissions": [["clientMessageId": "child", "queuedMessageId": "q", "dispatchState": "unknown"]]],
      items: [], floor: nil)
    XCTAssertEqual(records.includingEchoes([]).map(\.id), ["orca:child"])
    XCTAssertTrue(records.problems.isEmpty, "Orca has it. The Agent just hasn’t repeated it yet")
    let store = ForcasStore(credentialStore: SessionCredentials())
    defer { store.stop() }
    for code in [
      "refused", "fence_mismatch", "durable_send_submission_missing", "agent_session_operation_unknown"
    ] {
      XCTAssertFalse(store.isDefinitiveRefusal(OrcaRpcError.rpcError(code: code, message: "")))
    }
    for code in ["invalid_argument", "method_not_found", "method_not_supported", "unauthorized"] {
      XCTAssertTrue(store.isDefinitiveRefusal(OrcaRpcError.rpcError(code: code, message: "")))
    }
    for error in [OrcaRpcError.notSent, .connectFailed(0)] {
      XCTAssertTrue(store.isDefinitiveRefusal(error))
      XCTAssertFalse(store.isDefinitiveRefusal(error, repeats: true), "The first try may have arrived")
    }
    for error in [OrcaRpcError.closed, .timeout] { XCTAssertFalse(store.isDefinitiveRefusal(error)) }
    for reason in ["durable_send_submission_missing", "agent_session_operation_unknown"] {
      XCTAssertEqual(
        ChatSubmissions.status(["dispatchState": "accepted", "reason": .string(reason)]),
        "Delivery unconfirmed")
    }
  }

  func testProviderJournalDisplacesQueuedEchoAndLateAckClearsProblem() {
    let local = OrcaChatItem(itemId: "orca:q", sequence: 4, revision: -1, kind: .userMessage(text: "hello"))
    let provider = OrcaChatItem(itemId: "real", sequence: 5, kind: .userMessage(text: "hello"))
    var ledger = ChatSubmissions()
    ledger.echo(local, problem: "Sending…")
    ledger.observe(
      [
        "submissions": [
          [
            "clientMessageId": "c", "queuedMessageId": "q", "providerItemId": "real",
            "dispatchState": "pending"
          ]
        ]
      ], items: [provider], floor: nil)
    XCTAssertEqual(ledger.includingEchoes([local, provider]), [provider])
    XCTAssertEqual(ledger.problems["real"], "Sending…")
    ledger.observe(
      ["submissions": [["clientMessageId": "c", "providerItemId": "real", "dispatchState": "accepted"]]],
      items: [provider], floor: nil)
    XCTAssertTrue(ledger.problems.isEmpty)
    XCTAssertTrue(ledger.echoes.isEmpty)
  }

  func testUnconfirmedDraftClearsOnlyIfStillUntouched() {
    let store = ForcasStore(credentialStore: SessionCredentials())
    defer { store.stop() }
    let draft = store.activeDraft
    for edit in [false, true] {
      draft.lastInput = .init(text: "question")
      draft.lastOperation = "id"
      draft.uncertain()
      if edit {
        draft.text = "edited"
        draft.text = "question"
      }
      store.stageBatch([:], batch: ["submissions": [["clientMessageId": "id", "dispatchState": "accepted"]]])
      XCTAssertEqual(draft.text, edit ? "question" : "")
    }
  }

  func testLargePasteUsesUTF16SelectionAndCanBeRemoved() throws {
    let draft = ChatDraft()
    draft.text = "😀XY"
    let pasted = String(repeating: "a", count: 32768)
    XCTAssertFalse(draft.pasteText(pasted, selection: .init(location: 1, length: 0)))
    XCTAssertTrue(draft.pasteText(pasted, selection: .init(location: 2, length: 1)))
    XCTAssertEqual(draft.text, "😀Y")
    XCTAssertEqual(draft.messageText, "😀" + pasted + "Y")
    draft.removeText(try XCTUnwrap(draft.textAttachments.first?.id))
    XCTAssertEqual(draft.messageText, "😀Y")
  }
}
