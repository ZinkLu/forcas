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
}
