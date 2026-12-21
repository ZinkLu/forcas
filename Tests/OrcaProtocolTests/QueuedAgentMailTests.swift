import OrcaProtocol
import XCTest

final class QueuedAgentMailTests: XCTestCase {
  func testAgentMailIsNotPersonalAndOnlyWaitingMessagesSupportQueueOperations() throws {
    var body: [String: JSONValue] = [
      "kind": "message", "role": "user", "blocks": [["type": "text", "text": "Update"]]
    ]
    func card(_ value: [String: JSONValue]) throws -> OrcaQueueCard {
      try XCTUnwrap(
        OrcaQueueCard([
          "messageId": "mail", "position": 1, "state": "waiting", "body": .object(value)
        ]))
    }
    let original = try card(body)
    body["from"] = ["kind": "agent", "senders": [["name": "Atlas", "party": ["address": "dispatch:d"]]]]
    let mail = try card(body)
    XCTAssertTrue(mail.waitingAgentMail)
    XCTAssertTrue(mail.steerable)
    XCTAssertFalse(mail.isPersonal)
    XCTAssertEqual(mail.editText, "Update")
    XCTAssertEqual(mail.fingerprint(session: "s"), original.fingerprint(session: "s"))
    for (key, value): (String, JSONValue) in [
      ("command", ["name": "compact"]), ("origin", "automation-run"), ("automationRun", [:]),
      ("from", ["kind": "unknown"]), ("from", ["kind": "agent"]), ("role", "system"),
      ("blocks", [["type": "tool-call", "name": "Run"]])
    ] {
      var protected = body
      protected[key] = value
      let entry = try card(protected)
      XCTAssertFalse(entry.waitingAgentMail)
      XCTAssertNil(entry.editText)
      XCTAssertNil(entry.fingerprint(session: "s"))
      XCTAssertFalse(entry.steerable)
    }
  }
}
