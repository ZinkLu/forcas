import Foundation
import OrcaProtocol
import XCTest

final class ActivityStackTests: XCTestCase {
  private func item(
    _ id: String, _ body: JSONValue, at time: Double = 0, turn: String = "t1", agent: JSONValue = .null
  ) -> OrcaChatItem {
    OrcaChatItem.parse([
      "itemId": .string(id), "observedAt": .double(time), "body": body, "agentId": agent,
      "turnScope": ["kind": "turn", "turnItemId": .string(turn)]
    ])!
  }

  private func tool(
    _ id: String, _ name: String, _ input: JSONValue = [:], state: JSONValue = "completed",
    at time: Double = 0,
    ms: JSONValue = .null, turn: String = "t1", agent: JSONValue = .null
  ) -> OrcaChatItem {
    item(
      id, ["kind": "tool-call", "name": .string(name), "input": input, "state": state, "durationMs": ms],
      at: time, turn: turn, agent: agent)
  }

  private func text(_ id: String, _ words: String, streaming: Bool = false, role: JSONValue = "assistant")
    -> OrcaChatItem
  {
    item(
      id,
      [
        "kind": "message", "role": role, "state": streaming ? "running" : "completed",
        "blocks": [["type": "text", "text": .string(words)]]
      ])
  }

  private func diff(_ id: String, _ path: String, _ patch: String) -> OrcaChatItem {
    item(id, ["kind": "diff", "path": .string(path), "patch": ["head": .string(patch)]]).fragments[0]
  }

  private func shape(_ segments: [ActivitySegment]) -> [String] {
    segments.map { segment in
      switch segment {
      case .stack(let stack): "[" + stack.steps.map(\.kind.rawValue).joined(separator: " ") + "]"
      case .item(let item): item.id
      }
    }
  }

  private func stack(_ items: [OrcaChatItem], working: Bool = false) throws -> ActivityStack {
    let found = ActivitySegment.segments(items, working: working).compactMap { segment -> ActivityStack? in
      if case .stack(let stack) = segment { return stack }
      return nil
    }
    XCTAssertEqual(found.count, 1)
    return try XCTUnwrap(found.first)
  }

  // MARK: - Folding

  func testStepsFoldAndOnlyTextFollowedByAnotherStepJoinsThem() {
    let items = [
      text("u", "Fix it", role: "user"), text("lead", "On it."), item("r", reasoning), tool("a", "Read"),
      text("mid", "Now the fix."), tool("b", "Edit"), tool("c", "Bash"), text("answer", "Done.")
    ]
    XCTAssertEqual(
      shape(ActivitySegment.segments(items, working: false)),
      ["u", "lead", "[thought read text edit run]", "answer"])
  }

  func testAStripKeepsItsIdentityWhileItGrows() {
    let items = [tool("a", "Read"), text("mid", "Next."), tool("b", "Grep"), text("answer", "Done.")]
    let ids = (1...items.count).map { count in
      ActivitySegment.segments(Array(items.prefix(count)), working: count < items.count).first?.id
    }
    XCTAssertEqual(Set(ids), ["stack:a"])
  }

  func testEveryRecordThatNeedsAttentionEndsTheStrip() {
    let options: JSONValue = [["id": "allow", "label": "Allow"]]
    let breakers: [String: JSONValue] = [
      "permission": [
        "kind": "approval", "title": "Run it?", "toolName": "Bash", "options": options,
        "subject": ["kind": "tool", "toolName": "Bash"]
      ],
      "choice": ["kind": "question", "question": "Which?", "options": options],
      "task item": [
        "kind": "bot-item-note", "by": "bot",
        "entries": [["uid": "u", "number": 1, "title": "t", "status": "needs_you", "event": "commented"]]
      ],
      "dispatch": ["kind": "agent-start", "worker": ["name": "Atlas"], "task": "Look"],
      "report": [
        "kind": "message", "role": "user", "blocks": [["type": "text", "text": "Finished"]],
        "from": ["party": ["address": "dispatch:ctx_1"], "name": "Atlas"]
      ],
      "preview": [
        "kind": "message", "role": "assistant",
        "blocks": [["type": "text", "text": "::orca-visual{file=\"a.html\" title=\"Plan\"}"]]
      ],
      "user": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "Wait"]]],
      "error": ["kind": "status", "text": "Failed", "tone": "error"],
      "divider": ["kind": "status", "text": "Cleared", "presentation": "context-cleared"]
    ]
    for (name, body) in breakers {
      let items = [tool("a", "Read"), tool("b", "Read"), item("x", body), tool("c", "Bash")]
        .flatMap(\.fragments)
      XCTAssertEqual(
        shape(ActivitySegment.segments(items, working: true)), ["[read read]", "x", "[run]"], name)
    }
  }

  func testAnotherTurnOrProducerStartsItsOwnStrip() {
    let items = [
      tool("a", "Read"), tool("b", "Read", agent: "child"), tool("c", "Read"), tool("d", "Read", turn: "t2")
    ]
    XCTAssertEqual(
      shape(ActivitySegment.segments(items, working: false)), ["[read]", "[read]", "[read]", "[read]"])
  }

  func testADiffJoinsTheEditOfItsFile() throws {
    let edit = tool("a", "Edit", ["file_path": "/home/me/app/Sources/Chat.swift"])
    let patch = "--- a\n+++ b\n@@ -1 +1,2 @@\n-old\n+new\n+more"
    let joined = try stack([edit, tool("b", "Bash"), diff("c", "Sources/Chat.swift", patch)])
    XCTAssertEqual(joined.steps.map(\.kind), [.edit, .run])
    XCTAssertEqual(joined.steps[0].subject, "Chat.swift")
    XCTAssertEqual(joined.steps[0].changes?.added, 2)
    XCTAssertEqual(joined.steps[0].changes?.removed, 1)
    let apart = try stack([edit, diff("c", "Sources/Other.swift", patch)])
    XCTAssertEqual(apart.steps.map(\.subject), ["Chat.swift", "Other.swift"])
    XCTAssertNil(apart.steps[0].changes)
    let codex = try stack([
      tool("a", "apply_patch", "*** Begin Patch\n*** Update File: a.swift"), diff("c", "a.swift", patch)
    ])
    XCTAssertEqual(codex.steps.count, 1)
  }

  func testATaskListStaysOneStepAndShowsItsNewestState() throws {
    func list(_ id: String, _ first: JSONValue) -> OrcaChatItem {
      tool(
        id, "TodoWrite",
        [
          "todos": [
            ["content": "Measure", "status": first], ["content": "Report", "status": "pending"]
          ]
        ])
    }
    let folded = try stack([list("a", "in_progress"), tool("b", "Bash"), list("c", "completed")])
    XCTAssertEqual(folded.steps.map(\.kind), [.tasks, .run])
    XCTAssertEqual(folded.id, "a")
    XCTAssertEqual(folded.steps[0].item.acceptedTasks?.completed, 1)
  }

  func testViewedPicturesStayWithTheirStep() throws {
    let picture = OrcaChatItem(
      itemId: "p", sequence: 2, kind: .systemNote(text: "[Image]"),
      scope: tool("a", "Read").scope,
      blocks: [.init(.systemNote(text: "[Image]"), .image(.init(path: "/tmp/a.png", origin: .viewed)))])
    let folded = try stack([tool("a", "Read"), picture, tool("b", "Bash")])
    XCTAssertEqual(folded.steps.map(\.details.count), [1, 0])
  }

  // MARK: - Running

  func testTheSevenRunningPhases() throws {
    let cases: [(OrcaChatItem, ActivityPhase?, String)] = [
      (item("a", reasoning(running: true)), .thought, "Thinking"),
      (tool("a", "Read", ["file_path": "/a/Chat.swift"], state: "running"), .read, "Reading Chat.swift"),
      (
        tool("a", "Grep", ["path": "/a", "pattern": "isFollowing"], state: "running"), .search,
        "Searching isFollowing"
      ),
      (tool("a", "Write", ["file_path": "/a/Chat.swift"], state: "running"), .edit, "Editing Chat.swift"),
      (tool("a", "Bash", ["command": "swift build\n"], state: "running"), .execute, "Running swift build"),
      (tool("a", "mcp__jira__search", state: "running"), nil, "Using search"),
      (
        tool("a", "WebFetch", ["url": "https://example.test"], state: "running"), nil,
        "Browsing https://example.test"
      ),
      (tool("a", "Task", ["description": "Check"], state: "running"), nil, "Subagent Check")
    ]
    for (item, phase, label) in cases {
      let running = try stack([item], working: true)
      XCTAssertEqual(running.phase, phase, label)
      XCTAssertEqual(running.summary, label)
      XCTAssertTrue(running.isRunning)
    }
    XCTAssertEqual(ActivityPhase.allCases.count, 7)
  }

  func testOnlyTheNewestRunningStepMoves() throws {
    let running = try stack(
      [tool("a", "Read", state: "running"), tool("b", "Bash", state: "running"), tool("c", "Read")],
      working: true)
    XCTAssertEqual(running.current?.id, "b")
  }

  func testTextBeingWrittenIsShownInTheStripWithoutCounting() throws {
    let steps = [tool("a", "Read"), tool("b", "Bash")]
    let writing = ActivitySegment.segments(steps + [text("m", "The", streaming: true)], working: true)
    XCTAssertEqual(shape(writing), ["[read run]", "m"])
    guard case .stack(let live) = writing[0] else { return XCTFail("No strip") }
    XCTAssertEqual(live.phase, .writing)
    XCTAssertEqual(live.summary, "Writing")
    XCTAssertEqual(live.steps.count, 2)
    XCTAssertEqual(live.totals, "Read 1 · Ran 1")
    // Another step turns it into a step in the same place. The end of the turn leaves it as the answer.
    XCTAssertEqual(
      shape(ActivitySegment.segments(steps + [text("m", "The build"), tool("c", "Bash")], working: true)),
      ["[read run text run]"])
    let ended = ActivitySegment.segments(steps + [text("m", "The answer")], working: false)
    XCTAssertEqual(shape(ended), ["[read run]", "m"])
    guard case .stack(let closed) = ended[0] else { return XCTFail("No strip") }
    XCTAssertFalse(closed.isRunning)
    let bare = ActivitySegment.segments([text("m", "Hi", streaming: true)], working: true)
    XCTAssertEqual(shape(bare), ["m"])
  }

  func testCompactionRunsWithoutARecordAndThenBecomesAStep() throws {
    let running = ActivitySegment.segments([tool("a", "Read")], working: true, compacting: true)
    guard case .stack(let live) = running.first else { return XCTFail("No strip") }
    XCTAssertEqual(live.phase, .compacting)
    XCTAssertEqual(live.steps.count, 1)
    XCTAssertEqual(shape(ActivitySegment.segments([], working: true, compacting: true)), ["[]"])
    let done = item("k", ["kind": "status", "text": "Compacted", "presentation": "compaction"])
    XCTAssertEqual(
      shape(ActivitySegment.segments([tool("a", "Read"), done, tool("b", "Bash")], working: true)),
      ["[read compaction run]"])
  }

  // MARK: - Words

  func testTheClosedStripCountsStepsAndTime() throws {
    let thought = item("r", reasoning, at: 1_000)
    let finished = try stack([
      thought, tool("a", "Read", at: 9_000), tool("b", "Read", at: 9_000), tool("c", "Read", at: 9_000),
      tool("d", "Edit", ["file_path": "a"], at: 12_000), tool("e", "Bash", ["command": "make"], at: 13_000),
      tool("f", "Bash", ["command": "make test"], at: 14_000, ms: 29_000)
    ])
    XCTAssertEqual(finished.summary, "7 steps · 42s")
    XCTAssertEqual(finished.totals, "Thought 8s · Read 3 · Edited 1 · Ran 2")
    XCTAssertEqual(try stack([tool("a", "Read")]).summary, "1 step")
  }

  func testAFailureShowsOnlyWhenItWasNeverMadeGood() throws {
    let failed = tool("a", "Bash", ["command": "swift test --filter Chat"], state: "failed")
    XCTAssertEqual(try stack([failed, tool("b", "Read")]).summary, "1 failed")
    let recovered = try stack([failed, tool("b", "Edit"), tool("c", "Bash", ["command": "swift test"])])
    XCTAssertEqual(recovered.summary, "3 steps")
    XCTAssertTrue(recovered.failures.isEmpty)
    let other = try stack([failed, tool("c", "Bash", ["command": "git status"])])
    XCTAssertEqual(other.failures.map(\.id), ["a"])
  }

  func testAPersonStoppingIsNotAFailure() throws {
    let interrupted = tool("b", "Bash", state: "interrupted", at: 1_000, ms: 12_000)
    let stopped = try stack([tool("a", "Read", at: 1_000), interrupted])
    XCTAssertEqual(stopped.summary, "Stopped · 2 steps · 12s")
    // A call the ended turn left open never finished.
    XCTAssertTrue(try stack([tool("a", "Bash", state: "running")]).stopped)
    let segments = ActivitySegment.segments(
      [
        tool("a", "Read"),
        item("s", ["kind": "status", "text": "Stopped", "orcaStop": ["reason": "user"]])
      ], working: false)
    guard case .stack(let noted) = segments[0] else { return XCTFail("No strip") }
    XCTAssertTrue(noted.stopped)
  }

  func testALongStripShowsItsLastTenIcons() throws {
    let long = try stack((0..<24).map { tool("s\($0)", "Read") })
    XCTAssertEqual(long.icons.count, 10)
    XCTAssertEqual(long.icons.first?.id, "s14")
    XCTAssertEqual(long.foldedCount, 14)
  }

  func testTimesReadLikeTheDesign() {
    XCTAssertNil(ActivityStack.time(.milliseconds(900)))
    XCTAssertEqual(ActivityStack.time(.seconds(192)), "3m 12s")
    XCTAssertEqual(ActivityStack.time(.seconds(3_720)), "1h 2m")
    XCTAssertEqual(ActivityStack.clock(.seconds(8)), "0:08")
    XCTAssertEqual(ActivityStack.clock(.seconds(3_661)), "1:01:01")
  }

  private var reasoning: JSONValue { reasoning(running: false) }

  private func reasoning(running: Bool) -> JSONValue {
    [
      "kind": "message", "role": "reasoning", "state": running ? "running" : "completed",
      "blocks": [["type": "text", "text": "Hm"]]
    ]
  }
}
