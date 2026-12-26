import OrcaProtocol
import XCTest

final class BotItemNoteTests: XCTestCase {
  private let comment: JSONValue = [
    "uid": "u", "number": 12, "title": "Release", "status": "needs_you", "event": "commented",
    "text": "Saved comment", "question": ["id": "e42", "text": "Which target?"]
  ]

  func testQuestionNeedsEvidenceFromTheSameItemAtOrAfterTheAsk() throws {
    let card = OrcaChatCard("bot-item-note", ["by": "bot", "entries": [comment]])
    let question = try XCTUnwrap(BotItemNote(card)?.questions.first)
    XCTAssertEqual(question.uid, "u")
    XCTAssertEqual(question.eventId, "e42")
    XCTAssertEqual(question.text, "Which target?")
    for (raw, expected): (JSONValue, Bool) in [
      (["uid": "u", "status": "done"], false),
      (["uid": "u", "status": "done", "lastEventId": "e41"], false),
      (["uid": "v", "status": "done", "lastEventId": "e43"], false),
      (["uid": "u", "status": "waiting", "lastEventId": "e43", "waitingAsk": "e42"], false),
      (["uid": "u", "status": "needs_you", "lastEventId": "e44", "question": ["eventId": "e42"]], false),
      (["uid": "u", "status": "needs_you", "lastEventId": "e44", "waitingAsk": "e44"], true),
      (["uid": "u", "status": "done", "lastEventId": "43"], true)
    ] {
      let item = try XCTUnwrap(BotItemQuestionState(raw))
      XCTAssertEqual(item.answered(question), expected)
    }
  }

  func testOwnerNeverAsksAndOlderMovesCanCarryQuestions() throws {
    let own = OrcaChatCard("bot-item-note", ["by": "owner", "entries": [comment]])
    XCTAssertEqual(BotItemNote(own)?.questions, [])
    var move = try XCTUnwrap(comment.objectValue)
    move.removeValue(forKey: "question")
    let legacy = JSONValue.object(move)
    move["event"] = "status"
    let old = OrcaChatCard(
      "botItemNote",
      [
        "by": ["kind": "chat", "chatId": "c", "home": true], "entries": [.object(move), legacy],
        "owner": ["botId": "b", "name": "Atlas"]
      ])
    let parsed = try XCTUnwrap(BotItemNote(old))
    XCTAssertEqual(parsed.by, .chat(id: "c", title: nil, home: true))
    XCTAssertEqual(parsed.ownerName, "Atlas")
    XCTAssertEqual(parsed.questions.first?.text, "Saved comment")
    XCTAssertNil(parsed.questions.first?.eventId)
    let unrelated = OrcaChatCard("bot-item-note", ["by": "bot", "entries": [legacy]])
    XCTAssertEqual(BotItemNote(unrelated)?.questions, [])
  }

  func testStatusPredicatesCoalescingAndDispatchLinks() throws {
    // Multi-event single write on one item (`edited` + `commented` + `status`) coalesces to 1 entry.
    let multiWrite = OrcaChatCard(
      "bot-item-note",
      [
        "by": "bot",
        "entries": [
          ["uid": "u1", "number": 42, "title": "Old title", "status": "planned", "event": "edited"],
          [
            "uid": "u1", "number": 42, "title": "New title", "status": "working", "event": "commented",
            "text": "Starting work"
          ],
          ["uid": "u1", "number": 42, "title": "New title", "status": "working", "event": "status"],
          [
            "uid": "u2", "number": 43, "title": "Plain note", "status": "working", "event": "commented",
            "text": "Ignored from statusItems"
          ]
        ]
      ])
    let parsedMulti = try XCTUnwrap(BotItemNote(multiWrite))
    XCTAssertTrue(parsedMulti.isAgentOwnStatusNote)
    XCTAssertTrue(parsedMulti.isKeptInChat)
    XCTAssertEqual(parsedMulti.statusItems.count, 1)
    XCTAssertEqual(parsedMulti.statusItems[0].uid, "u1")
    XCTAssertEqual(parsedMulti.statusItems[0].number, 42)
    XCTAssertEqual(parsedMulti.statusItems[0].title, "New title")
    XCTAssertEqual(parsedMulti.statusItems[0].status, "working")
    XCTAssertEqual(parsedMulti.statusItems[0].text, "Starting work")
    XCTAssertEqual(parsedMulti.coalescedEntries.map(\.uid), ["u1", "u2"])

    // Mixed `[linked, status]` write from `linkStartedWorker` exposes `dispatchLinks` and status.
    let mixedLink = OrcaChatCard(
      "bot-item-note",
      [
        "by": "bot",
        "entries": [
          [
            "uid": "u1", "number": 42, "title": "Fix bug", "status": "working", "event": "linked",
            "refs": ["dispatch:d1", "pr:org/repo#9"]
          ],
          ["uid": "u1", "number": 42, "title": "Fix bug", "status": "working", "event": "status"]
        ]
      ])
    let parsedMixed = try XCTUnwrap(BotItemNote(mixedLink))
    XCTAssertNil(parsedMixed.linkedDispatches)
    XCTAssertEqual(parsedMixed.dispatchLinks, ["d1"])
    XCTAssertTrue(parsedMixed.isAgentOwnStatusNote)
    XCTAssertEqual(parsedMixed.statusItems.count, 1)

    // Non-status bot notes and non-bot status notes are not kept in chat.
    let commentOnly = try XCTUnwrap(
      BotItemNote(
        OrcaChatCard(
          "bot-item-note",
          [
            "by": "bot",
            "entries": [
              [
                "uid": "u1", "number": 42, "title": "Fix bug", "status": "working", "event": "commented",
                "text": "Progress update"
              ]
            ]
          ])))
    XCTAssertFalse(commentOnly.isAgentOwnStatusNote)
    XCTAssertFalse(commentOnly.isKeptInChat)
    XCTAssertTrue(commentOnly.statusItems.isEmpty)

    let ownerMove = try XCTUnwrap(
      BotItemNote(
        OrcaChatCard(
          "bot-item-note",
          [
            "by": "owner",
            "entries": [
              ["uid": "u1", "number": 42, "title": "Fix bug", "status": "done", "event": "status"]
            ]
          ])))
    XCTAssertFalse(ownerMove.isAgentOwnStatusNote)
    XCTAssertFalse(ownerMove.isKeptInChat)
    XCTAssertEqual(ownerMove.dispatchLinks, [])
  }

  func testAgentMessageSourceDetectsBotItemMail() throws {
    let itemMail = try XCTUnwrap(
      AgentMessageSource([
        "kind": "agent",
        "senders": [["name": "ORCA:ITEMS", "party": ["address": "orca:items"]]],
        "orchestration": [
          "message": "mail-notice", "mailbox": "orca_session_id:s1",
          "messages": [["messageId": "msg_item_e1", "runId": "r1", "from": "orca:items"]]
        ]
      ]))
    XCTAssertTrue(itemMail.isBotItemMail)

    let mixedMail = try XCTUnwrap(
      AgentMessageSource([
        "kind": "agent",
        "senders": [["name": "Atlas", "party": ["address": "dispatch:d1"]]],
        "orchestration": [
          "message": "mail-notice", "mailbox": "orca_session_id:s1",
          "messages": [
            ["messageId": "msg_item_e1", "runId": "r1", "from": "orca:items"],
            ["messageId": "msg_2", "runId": "r1", "from": "dispatch:d1"]
          ]
        ]
      ]))
    XCTAssertFalse(mixedMail.isBotItemMail)
  }
}
