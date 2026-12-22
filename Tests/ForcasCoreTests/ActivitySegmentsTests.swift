import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// The strips of a real transcript: results arrive as records of their own, cards replace the calls behind
/// them, and pictures belong to the step that looked at them.
@MainActor
final class ActivitySegmentsTests: XCTestCase {
  private func item(_ id: String, _ body: JSONValue, turn: String = "t1") throws -> OrcaChatItem {
    try XCTUnwrap(
      OrcaChatItem.parse([
        "itemId": .string(id), "sequence": 1, "turnScope": ["kind": "turn", "turnItemId": .string(turn)],
        "body": body
      ]))
  }

  private func call(_ id: String, _ name: String, _ state: String = "completed", input: JSONValue = [:])
    throws -> OrcaChatItem
  {
    try item(
      id,
      [
        "kind": "tool-call", "toolCallId": .string(id), "name": .string(name), "input": input,
        "state": .string(state)
      ])
  }

  private func shape(_ segments: [ActivitySegment]) -> [String] {
    segments.map { segment in
      switch segment {
      case .stack(let stack):
        "[" + stack.steps.map { "\($0.kind.rawValue):\($0.state)" }.joined(separator: " ") + "]"
      case .item(let item): item.id
      }
    }
  }

  func testAResultJoinsItsCallAndAPictureItsStep() throws {
    let records = try [
      item("ask", ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "Look"]]]),
      call("a", "Bash", "running"),
      item("r", ["kind": "tool-result", "toolCallId": "a", "state": "failed", "output": "no such file"]),
      call("b", "Read", input: ["file_path": "/srv/app/shot.png"]),
      item(
        "done", ["kind": "message", "role": "assistant", "blocks": [["type": "text", "text": "Fixed"]]])
    ]
    let segments = ChatPresentation.segments(records, working: true)
    XCTAssertEqual(shape(segments), ["ask", "[run:failed read:completed]", "done"])
    guard case .stack(let stack) = segments[1] else { return XCTFail("no strip") }
    XCTAssertEqual(
      stack.steps[1].details.map(\.annotation),
      [.image(OrcaChatImage(path: "/srv/app/shot.png", origin: .tool))])
  }

  func testACardReplacesTheCallBehindIt() throws {
    let question = try item(
      "q", ["kind": "question", "question": "Which one?", "resolution": ["state": "pending"]])
    XCTAssertEqual(
      shape(
        ChatPresentation.segments(
          try [call("a", "Read"), call("b", "AskUserQuestion", "running"), question], working: true)),
      ["[read:completed]", "q"])
    // A question that never became a card is still a step.
    XCTAssertEqual(
      shape(ChatPresentation.segments([try call("b", "ask_user_question")], working: false)),
      ["[mcp:completed]"])

    func approval(_ state: JSONValue) throws -> OrcaChatItem {
      try item("p", ["kind": "approval", "title": "Bash", "detail": "make", "resolution": ["state": state]])
    }
    let running = try call("c", "Bash", "running")
    XCTAssertEqual(
      shape(ChatPresentation.segments([running, try approval("pending")], working: true)), ["p"])
    XCTAssertEqual(
      shape(ChatPresentation.segments([running, try approval("allowed")], working: true)),
      ["[run:running]", "p"])
  }

  func testNothingAfterAnInterruptContinuesTheStrip() throws {
    let stop = try item(
      "i",
      [
        "kind": "message", "role": "user",
        "blocks": [["type": "text", "text": "[Request interrupted by user]"]]
      ])
    let segments = ChatPresentation.segments(
      try [call("a", "Read"), stop, call("b", "Read")], working: false)
    XCTAssertEqual(shape(segments), ["[read:completed]", "[read:completed]"])
  }

  func testTheStoreFoldsOnceForEachChange() throws {
    let session = ChatSession()
    session.activeSessionId = "review-chat"
    session.chatItems = [try call("a", "Read")]
    XCTAssertEqual(shape(session.segments(compacting: false)), ["[read:completed]"])
    session.chatItems.append(try call("b", "Bash", "running"))
    // The turn is over, so the command did not finish.
    XCTAssertEqual(shape(session.segments(compacting: false)), ["[read:completed run:stopped]"])
    session.liveTurn.working = true
    XCTAssertEqual(shape(session.segments(compacting: false)), ["[read:completed run:running]"])
    guard case .stack(let stack) = session.segments(compacting: true).last else { return XCTFail("no strip") }
    XCTAssertEqual(stack.phase, .compacting)
  }
}
