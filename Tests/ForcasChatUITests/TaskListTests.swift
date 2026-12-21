import ForcasChatUI
import OrcaProtocol
import XCTest

final class TaskListTests: XCTestCase {
  private func parse(_ body: JSONValue, child: Bool = false) throws -> OrcaChatItem {
    try XCTUnwrap(
      OrcaChatItem.parse([
        "itemId": .string(UUID().uuidString), "body": body, "agentId": child ? "helper" : .null
      ]))
  }

  func testSnapshotNormalizationAndDockPriority() throws {
    let todo = try parse([
      "kind": "tool-call", "state": "completed", "name": "TodoWrite",
      "input": [
        "todos": [
          ["content": " Already done ", "status": "completed"],
          [
            "content": "work",
            "activeForm": "Working", "status": "in_progress"
          ], ["content": "next"], ["invalid": true]
        ]
      ]
    ])
    XCTAssertEqual(ChatBlockRegistry.resolve(todo), .tasks)
    let snapshot = try XCTUnwrap(todo.acceptedTasks)
    XCTAssertEqual(snapshot.entries.map(\.title), ["Already done", "Working", "next"])
    XCTAssertEqual(snapshot.completed, 1)
    XCTAssertEqual(snapshot.current?.title, "Working")
    let plan: JSONValue = [
      "kind": "tool-call", "name": "update_plan", "state": "completed",
      "input": #"{"plan":[{"step":"compile","status":"inProgress"}],"explanation":" The build "}"#
    ]
    let child = try parse(plan, child: true)
    XCTAssertEqual(child.acceptedTasks?.current?.state, .active)
    XCTAssertEqual(child.acceptedTasks?.explanation, "The build")
    let failed = try parse([
      "kind": "tool-call", "name": "TodoWrite", "input": ["todos": []], "state": "failed"
    ])
    let invalid = try parse([
      "kind": "tool-call", "name": "TodoWrite", "input": ["todos": [["content": " "]]]
    ])
    XCTAssertEqual(ChatBlockRegistry.resolve(invalid), .tool)
    XCTAssertNil(failed.acceptedTasks)
    let history = [ChatRow(item: todo, actions: [todo, child, failed, invalid])]
    XCTAssertEqual(ChatRow.dockedTasks(in: history), snapshot)
    XCTAssertEqual(ChatRow.sections(history, dockedTaskID: todo.id).first?.id, child.id)
    let clear = try parse([
      "kind": "message", "role": "assistant",
      "blocks": [
        ["type": "tool-call", "name": "update_plan", "input": ["plan": []], "state": "completed"]
      ]
    ])
    XCTAssertTrue(try XCTUnwrap(clear.acceptedTasks).entries.isEmpty)
    XCTAssertNil(ChatRow.dockedTasks(in: history + [.init(item: clear)]))
  }

  func testCodexFrameOnlyProjectsCompleteSystemPlan() throws {
    func frame(_ role: String, _ clipped: Bool, _ provider: String = "codex") throws -> OrcaChatItem {
      try parse([
        "kind": "message", "role": .string(role),
        "blocks": [
          [
            "type": "text", "text": "Journal",
            "providerFrame": [
              "provider": .string(provider), "kind": "notification:turn/plan/updated",
              "payload": [
                "head": #"{"plan":[{"step":"Ship","status":"pending"}]}"#, "truncated": .bool(clipped)
              ]
            ]
          ]
        ]
      ])
    }
    let accepted = try frame("system", false)
    XCTAssertEqual(accepted.acceptedTasks?.current?.text, "Ship")
    guard case .tool(let fields) = accepted.annotation else { return XCTFail("Expected call") }
    XCTAssertTrue(fields.pairedInline)
    XCTAssertNil(try frame("user", false).acceptedTasks)
    XCTAssertNil(try frame("system", true).acceptedTasks)
    XCTAssertNil(try frame("system", false, "other").acceptedTasks)
  }

  func testExecutionSummaryRequiresAnActualTestInvocationAndSuccessfulExit() throws {
    func summary(_ command: String, exit: Int64 = 0) throws -> String {
      ExecutionSummary([
        try parse([
          "kind": "tool-call", "name": "bash", "input": ["command": .string(command)],
          "state": "completed", "exitCode": .int(exit)
        ])
      ]).title
    }
    XCTAssertEqual(try summary("swift test", exit: 1), "Summary · 1 failed")
    XCTAssertEqual(try summary("echo test"), "Summary · 1 call")
    XCTAssertEqual(try summary("pytest || true"), "Summary · 1 call")
    XCTAssertEqual(try summary("python3 -m pytest"), "Summary · Tests passed")
  }
}
