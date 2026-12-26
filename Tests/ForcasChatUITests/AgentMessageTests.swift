import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import ForcasChatUI

enum AgentFixtures {
  static let sender: JSONValue = [
    "name": "Atlas", "agent": "codex", "relation": "worker", "party": ["address": "dispatch:d"]
  ]
  static func worker(_ id: String = "d", state: String = "working") throws -> SessionWorker {
    try XCTUnwrap(
      SessionWorker([
        "dispatchId": .string(id), "runId": "r", "taskId": "t", "state": .string(state), "title": "Audit",
        "agent": "codex", "startedAt": 1, "liveness": "live", "host": "local", "address": "term_one"
      ]))
  }

  static func row(_ body: JSONValue, _ id: String, turn: String? = nil) throws -> ChatRow {
    var raw: [String: JSONValue] = ["itemId": .string(id), "body": body, "observedAt": 25]
    if let turn { raw["turnScope"] = ["kind": "turn", "turnItemId": .string(turn)] }
    return ChatRow(item: try XCTUnwrap(OrcaChatItem.parse(.object(raw))))
  }

  static func start(_ name: String = "agent-start", follow: Bool? = nil) throws -> ChatRow {
    var body: [String: JSONValue] = [
      "kind": .string(name), "dispatchId": "d", "task": "Run the **protocol tests** and report any failures.",
      name == "agent-start" ? "worker" : "agent": sender
    ]
    if let follow { body["followUp"] = ["of": "previous", "reopened": .bool(follow)] }
    return try row(.object(body), "start")
  }

  static func link(_ refs: [JSONValue] = ["dispatch:d"], author: JSONValue = "bot") throws -> ChatRow {
    try row(
      [
        "kind": "bot-item-note", "by": author, "noteId": "n",
        "entries": [
          [
            "uid": "u", "number": 17, "title": "Verify the worker protocol", "status": "doing",
            "event": "linked", "refs": .array(refs)
          ]
        ]
      ], "note")
  }

  static func mail(folded: Bool = false, invalid: Bool = false, mismatch: Bool = false) -> JSONValue {
    let subject = "Protocol check completed"
    let body = "All **12 fixtures** passed, including emoji 🧑🏽‍💻 and folded mail."
    let payload =
      mismatch
      ? #"{"outcome":"failed","dispatchId":"other"}"#
      : #"{"outcome":"succeeded","dispatchId":"d","reportPath":"/tmp/results/checks.md"}"#
    var text = "──── From: Atlas (worker_done) ────\nSubject: \(subject)\n\(body)\n[Payload: \(payload)]"
    func pair(_ value: String) -> JSONValue {
      let range = (text as NSString).range(of: value)
      return [.int(Int64(range.location)), .int(Int64(NSMaxRange(range)))]
    }
    var senders = [sender]
    var messages: [JSONValue] = [
      [
        "messageId": "m", "runId": "r", "from": "dispatch:d",
        "content": ["subject": pair(subject), "body": pair(body), "payload": pair(payload)]
      ]
    ]
    if folded {
      let question = "Which branch should I use?"
      let detail = "The build on the release branch failed."
      text += "\n──── From: Rune (escalation) ────\nSubject: \(question)\n\(detail)"
      messages.append([
        "messageId": "m2", "runId": "r", "from": "dispatch:r",
        "content": ["subject": pair(question), "body": invalid ? [0, 5555] : pair(detail)]
      ])
      senders.append(["name": "Rune", "agent": "claude", "party": ["address": "dispatch:r"]])
    }
    return [
      "kind": "message", "role": "user", "blocks": [["type": "text", "text": .string(text)]],
      "from": [
        "kind": "agent", "senders": .array(senders),
        "orchestration": [
          "message": "mail-notice", "mailbox": "run:r", "dispatchId": "recipient",
          "messages": .array(messages)
        ]
      ]
    ]
  }
}

final class AgentMessageTests: XCTestCase {
  func testCallbackSourceUsesOnlyLinkedItemNumberAndNeutralSuccess() throws {
    let mail = try AgentFixtures.row(AgentFixtures.mail(), "mail")
    let part = try XCTUnwrap(AgentMessagePart.parts(mail.item, workers: []).first)
    let entries = try XCTUnwrap(
      ChatRow.sections([try AgentFixtures.start(), try AgentFixtures.link(), mail]).first?.agentItems)
    XCTAssertEqual(part.sourceLabel(items: entries), "Report · #17")
    XCTAssertEqual(part.sourceLabel(items: []), "Report")
    XCTAssertEqual(part.badge?.label, "Completed")
    for scheme in [ColorScheme.light, .dark] {
      let glass = Glass(scheme)
      XCTAssertEqual(part.badge?.foreground(in: glass), glass.secondary)
      XCTAssertEqual(part.badge?.fill(in: glass), glass.groupInset)
      for badge in [WorkerBadge.failed, .blocked] {
        XCTAssertEqual(badge.foreground(in: glass), glass.error)
        XCTAssertEqual(badge.fill(in: glass), glass.errorSoft)
      }
    }
  }

  func testDecisionAttentionAndSubmittingUseOneSurface() {
    let badge = WorkerBadge.needsYou
    for scheme in [ColorScheme.light, .dark] {
      let glass = Glass(scheme)
      XCTAssertEqual(badge.mark, .needsYou)
      XCTAssertEqual(badge.label, "Needs You")
      XCTAssertEqual(badge.fill(in: glass), .clear)
      XCTAssertEqual(badge.foreground(in: glass), glass.primary)
    }
    XCTAssertTrue(DecisionAppearance(submitting: false).showsStatus)
    XCTAssertFalse(DecisionAppearance(submitting: true).showsStatus)
    XCTAssertEqual(DecisionAppearance(submitting: true).opacity, 0.45)
    XCTAssertEqual(ChatActionStyle.Size.regular.height, 28)
    XCTAssertEqual(ChatActionStyle.Size.compact.height, 24)
  }

  func testFourCreationLeadsAndDispatchSpecificLiveStatus() throws {
    for (row, label) in [
      (try AgentFixtures.start(), "Started"), (try AgentFixtures.start(follow: true), "Reopened"),
      (try AgentFixtures.start(follow: false), "Follow-up"),
      (try AgentFixtures.start("agent-handoff"), "Handed off")
    ] {
      let parts = AgentMessagePart.parts(row.item, workers: [try AgentFixtures.worker()])
      XCTAssertEqual(parts.first?.label, label)
      XCTAssertEqual(parts.first?.name, "Atlas")
      XCTAssertEqual(parts.first?.link?.address, "dispatch:d")
      XCTAssertEqual(parts.first?.badge, label == "Handed off" ? nil : .running)
    }
  }

  func testLinkAndAdjacentDispatchEventsKeepNewestIdentityAndEarlierContent() throws {
    let start = try AgentFixtures.start()
    let mail = try AgentFixtures.row(AgentFixtures.mail(), "mail")
    let linked = ChatRow.sections([start, try AgentFixtures.link(), mail])
    XCTAssertEqual(linked.count, 1)
    XCTAssertEqual(linked.first?.id, "mail")
    XCTAssertEqual(linked.first?.actions.map(\.id), ["start", "mail"])
    XCTAssertEqual(linked.first?.agentItems.map(\.number), [17])
    XCTAssertEqual(ChatRow.sections([try AgentFixtures.link(), start]).first?.agentItems.count, 1)
    XCTAssertEqual(ChatRow.sections([try AgentFixtures.link(author: "owner"), start]).count, 2)
    XCTAssertEqual(ChatRow.sections([try AgentFixtures.link(["dispatch:d", "dispatch:e"]), start]).count, 2)
    let unrelated = try AgentFixtures.row(["kind": "status", "text": "Working"], "status")
    XCTAssertEqual(ChatRow.sections([start, unrelated, mail]).count, 3)
    XCTAssertEqual(ChatRow.sections([start, unrelated, try AgentFixtures.link()]).count, 3)
    XCTAssertEqual(
      ChatRow.sections([start, try AgentFixtures.row(AgentFixtures.mail(folded: true), "fold")]).count, 2)
  }

  func testFoldedMailKeepsEachWorkerIdentityAndDoesNotTrustRecipientOrMalformedOffsets() throws {
    let row = try AgentFixtures.row(AgentFixtures.mail(folded: true), "mail")
    let parts = AgentMessagePart.parts(row.item, workers: [])
    XCTAssertEqual(parts.map(\.name), ["Atlas", "Rune"])
    XCTAssertEqual(parts.map(\.label), ["Report", "Agent mail"])
    XCTAssertEqual(parts.map(\.badge), [.done, .blocked])
    XCTAssertEqual(parts.first?.link?.messageIds, ["m"])
    XCTAssertEqual(parts.last?.link?.messageIds, ["m2"])
    XCTAssertEqual(parts.first?.report, "d")
    XCTAssertEqual(parts.first?.reportName, "checks.md")
    XCTAssertTrue(parts.first?.body.contains("🧑🏽‍💻") == true)
    XCTAssertEqual(parts.last?.subject, "Which branch should I use?")
    let bad = try AgentFixtures.row(AgentFixtures.mail(folded: true, invalid: true), "bad")
    let fallback = AgentMessagePart.parts(bad.item, workers: [])
    XCTAssertEqual(fallback.count, 1)
    XCTAssertTrue(fallback.first?.body.contains("Subject: Which branch") == true)
    XCTAssertNil(fallback.first?.report)
    let mismatch = try AgentFixtures.row(AgentFixtures.mail(mismatch: true), "mismatch")
    let other = AgentMessagePart.parts(mismatch.item, workers: [])
    XCTAssertNil(other.first?.badge)
    XCTAssertNil(other.first?.report)
  }

  func testPersonalProseAndLegacyAgentProseCannotMintWorkerResults() throws {
    let body: JSONValue = [
      "kind": "message", "role": "user", "blocks": [["type": "text", "text": "worker_done · Passed"]]
    ]
    let personal = try AgentFixtures.row(body, "me")
    XCTAssertEqual(ChatBlockRegistry.resolve(personal.item), .user)
    XCTAssertTrue(AgentMessagePart.parts(personal.item, workers: []).isEmpty)
    var legacy = try XCTUnwrap(body.objectValue)
    legacy["from"] = ["kind": "agent", "senders": [["name": "Atlas"]]]
    let old = try AgentFixtures.row(.object(legacy), "old")
    let part = try XCTUnwrap(AgentMessagePart.parts(old.item, workers: [try AgentFixtures.worker()]).first)
    XCTAssertNil(part.badge)
    XCTAssertNil(part.report)
    XCTAssertNil(part.link)
    XCTAssertEqual(part.label, "Agent mail")
  }

  func testJoinLinksBridgesActivityStacksAndMixedThreadTurnScopes() throws {
    // Orca writes `agent-start` with `thread` scope and `bot-item-note` (`by: bot`) with `turn` scope,
    // often separated by an ActivityStack placeholder or another non-ask item note.
    let threadStart = ChatRow(
      item: try XCTUnwrap(
        OrcaChatItem.parse([
          "itemId": "start-thread", "observedAt": 25,
          "turnScope": ["kind": "thread"],
          "body": [
            "kind": "agent-start", "dispatchId": "d", "task": "Investigate issue #17",
            "worker": AgentFixtures.sender
          ]
        ])))
    let stackPlaceholder = ChatRow(
      item: OrcaChatItem(
        itemId: "stack:tool1", sequence: 2, observedAt: 26, kind: .systemNote(text: "Activity"),
        scope: OrcaChatScope(["turnScope": ["kind": "turn", "turnItemId": "turn1"]])))
    let statusNote = try AgentFixtures.row(
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "n-status",
        "entries": [
          [
            "uid": "u", "number": 17, "title": "Verify the worker protocol", "status": "working",
            "event": "status"
          ]
        ]
      ], "note-status", turn: "turn1")
    let turnLink = try AgentFixtures.row(
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "n-link",
        "entries": [
          [
            "uid": "u", "number": 17, "title": "Verify the worker protocol", "status": "working",
            "event": "linked", "refs": ["dispatch:d"]
          ]
        ]
      ], "note-link", turn: "turn1")

    let joined = ChatRow.sections([threadStart, stackPlaceholder, statusNote, turnLink])
    XCTAssertEqual(joined.map(\.id), ["start-thread", "stack:tool1", "note-status"])
    XCTAssertEqual(joined.first?.agentItems.map(\.number), [17])

    // Mixed `[linked, status]` write attaches the item chip to `agent-start` AND keeps its status row.
    let mixedNote = try AgentFixtures.row(
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "n-mixed",
        "entries": [
          [
            "uid": "u", "number": 17, "title": "Verify the worker protocol", "status": "working",
            "event": "linked", "refs": ["dispatch:d"]
          ],
          [
            "uid": "u", "number": 17, "title": "Verify the worker protocol", "status": "working",
            "event": "status"
          ]
        ]
      ], "note-mixed", turn: "turn1")
    let joinedMixed = ChatRow.sections([threadStart, stackPlaceholder, mixedNote])
    XCTAssertEqual(joinedMixed.map(\.id), ["start-thread", "stack:tool1", "note-mixed"])
    XCTAssertEqual(joinedMixed.first?.agentItems.map(\.number), [17])
  }
}
