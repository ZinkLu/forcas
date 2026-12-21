import ForcasCore
import OrcaProtocol
import XCTest

final class ChatWorkersTests: XCTestCase {
  private func item(_ number: Int64, blocks: [JSONValue]) throws -> OrcaChatItem {
    try XCTUnwrap(
      OrcaChatItem.parse([
        "itemId": .string("entry-\(number)"), "sequence": .int(number), "revision": 1,
        "body": ["role": "assistant", "kind": "message", "blocks": .array(blocks)]
      ]))
  }
  func testLatestChildStateWinsOverEarlierGroupWithoutCountingBackgroundTasks() throws {
    let start = try item(
      1,
      blocks: [
        [
          "type": "subagent-group", "groupId": "wave",
          "agents": [
            ["id": "a", "label": "Build", "state": "working", "tokens": 10],
            ["id": "b", "label": "Review", "state": "working", "tokens": 20]
          ]
        ],
        ["type": "background-task", "taskId": "shell", "label": "Shell", "state": "working", "tokens": 999]
      ])
    let working = ChatWorkers([start])
    XCTAssertEqual(working.label, "2 workers")
    XCTAssertEqual(working.tokens, 30)
    let update = try item(
      2,
      blocks: [
        ["type": "subagent", "id": "a", "label": "Build", "state": "completed", "tokens": 100],
        ["type": "subagent", "id": "b", "label": "Review", "state": "working", "tokens": 25]
      ])
    let remaining = ChatWorkers([start, update])
    XCTAssertEqual(remaining.label, "1 worker · Review")
    XCTAssertEqual(remaining.tokens, 25)
    let finish = try item(
      3,
      blocks: [
        ["type": "subagent", "id": "b", "label": "Review", "state": "unverifiable"]
      ])
    let completed = ChatWorkers([start, update, finish])
    XCTAssertNil(completed.label)
    XCTAssertNil(completed.tokens)
  }
}
