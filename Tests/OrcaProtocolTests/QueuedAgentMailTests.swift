import OrcaProtocol
import XCTest

final class QueuedAgentMailTests: XCTestCase {
  // Golden values from Orca 1.4.324's Sk / ons / Ote, session "s".
  func testSendFingerprintIncludesImagesAndSkillsButNotMailMetadataOrTarget() throws {
    let text: JSONValue = ["type": "text", "text": "Update"]
    var body: [String: JSONValue] = ["kind": "message", "role": "user", "blocks": .array([text])]
    func digest(_ target: JSONValue = .null) throws -> String? {
      let card = try XCTUnwrap(
        OrcaQueueCard([
          "messageId": "q", "position": 0, "state": "waiting", "body": .object(body), "targetAgent": target
        ]))
      return card.fingerprint(session: "s")
    }
    XCTAssertEqual(try digest(), "233f76dc601f89a88aa133b5a32155687bc6a045190922f02bc0c562501323c8")
    body["blocks"] = .array([text, ["type": "image-ref", "path": "/tmp/q.png"]])
    body["skills"] = [["name": "scan", "path": "/scan"]]
    let expected = "c8cf8d99ecc0b32eb3d7571733c8d60c28aa933c803acd79feddf61f2bfcb195"
    XCTAssertEqual(try digest("codex"), expected)
    body["quoted"] = ["quote"]
    body["typedBy"] = "name"
    body["from"] = ["kind": "agent", "senders": [["name": "Atlas", "party": ["address": "dispatch:d"]]]]
    XCTAssertEqual(try digest("pi"), expected)
  }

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
