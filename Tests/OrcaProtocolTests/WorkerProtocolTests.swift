import XCTest

@testable import OrcaProtocol

final class WorkerProtocolTests: XCTestCase {
  func testHistoryAndStatusHaveDifferentBackgroundTaskShapes() throws {
    let active: JSONValue = [
      "id": "cmd", "kind": "command", "name": "Test", "state": "working", "stoppable": false,
      "startedAt": 123, "totalTokens": 100
    ]
    let child: JSONValue = [
      "id": "view", "providerId": "cmd", "kind": "command", "membership": "live", "state": "working",
      "name": "Test", "invocation": ["invocationId": "invoke", "generation": 2], "stoppable": true,
      "firstObservedAt": 1, "observedAt": 2, "operation": ["toolName": "Shell", "input": "swift test"]
    ]
    let state: JSONValue = [
      "state": "monitoring", "workerDock": ["revision": "open:1", "open": true],
      "children": [child], "tasks": [active, ["id": "a", "kind": "agent"]],
      "settledTasks": [["id": "old", "kind": "workflow", "state": "done"]],
      "supportsTaskStop": true, "supportsStopAll": false, "incomplete": true,
      "commandDetailsAvailable": [["childWorkId": "view", "invocationId": "invoke", "generation": 2]]
    ]
    let page = OrcaHistoryPage.parse([
      "sessionId": "session-1", "backgroundTasks": state,
      "subagentRoster": [
        [
          "itemId": "roster", "sequence": 3, "sequenceIndex": 1, "revision": 2,
          "entry": [
            "id": "a", "label": "Review", "state": "working", "tokens": 300, "earlierRunsMs": 500,
            "background": true, "parentId": "root", "run": "2", "operation": ["toolName": "Read"]
          ]
        ]
      ]
    ])
    let tasks = try XCTUnwrap(page.backgroundTasks)
    XCTAssertEqual(tasks.workerDock?.revision, "open:1")
    XCTAssertTrue(tasks.incomplete)
    XCTAssertFalse(tasks.supportsStopAll)
    XCTAssertFalse(tasks.canStop(taskId: "cmd"))
    XCTAssertTrue(tasks.canStop(taskId: "a"))
    XCTAssertFalse(tasks.canStop(taskId: "old"))
    XCTAssertEqual(tasks.settledTasks.first?.state, .done)
    XCTAssertEqual(tasks.children.first?.operation?.input, "swift test")
    XCTAssertEqual(tasks.commandDetailsAvailable.first?.generation, 2)
    XCTAssertEqual(page.subagentRoster.first?.entry.earlierRunsMs, 500)
    XCTAssertEqual(page.subagentRoster.first?.entry.operation?.toolName, "Read")
    let status = try XCTUnwrap(
      OrcaSessionStatus.parse(["sessionId": "session-1", "backgroundTasks": [active], "children": [child]]))
    XCTAssertEqual(status.children, tasks.children)
    XCTAssertEqual(status.backgroundTasks.first?.totalTokens, 100)
    var stale = try XCTUnwrap(state.objectValue)
    stale["commandDetailsAvailable"] = [["childWorkId": "view", "invocationId": "invoke", "generation": 1]]
    XCTAssertTrue(try XCTUnwrap(BackgroundTaskState(.object(stale))).commandDetailsAvailable.isEmpty)
    XCTAssertNil(BackgroundTaskState(.null))
    XCTAssertNil(BackgroundTaskState(["state": "future"]))
  }

  func testDockIdentityOwnsLifecycleAndCannotUpgradePermissions() throws {
    let raw: JSONValue = [
      "revision": 42, "currentOnly": true, "expired": false, "nextExpiry": 123,
      "hasUnverifiedWorkers": true, "relations": true, "hasUnverifiedElsewhere": true,
      "identities": [
        ["id": "one", "dispatchId": "d1", "state": "failed", "settlement": "close", "changedAt": 50],
        ["id": "two", "dispatchId": "d2", "state": "idle"],
        ["id": "else", "dispatchId": "d3", "state": "starting"]
      ],
      "rows": [
        [
          "id": "one", "dispatchId": "d1", "source": "root", "name": "One", "title": "Test",
          "state": "running", "stoppable": true, "ownerActionsAvailable": false,
          "progressNote": "Building", "agent": "codex", "changedAt": 10
        ],
        [
          "id": "two", "dispatchId": "stale", "source": "root", "name": "Two", "title": "Review",
          "state": "waiting", "stoppable": true
        ]
      ],
      "elsewhere": [["source": "other", "sessionId": "session2", "title": "Other", "running": 2]]
    ]
    let snapshot = try XCTUnwrap(WorkerDockSnapshot(raw))
    XCTAssertEqual(snapshot.revision, 42)
    XCTAssertEqual(snapshot.currentRows().map(\.state), [.failed])
    let first = try XCTUnwrap(snapshot.currentRows().first)
    XCTAssertEqual(first.changedAt, 50)
    XCTAssertEqual(first.progressNote, "Building")
    XCTAssertFalse(first.canClear)
    XCTAssertFalse(first.canStop)
    XCTAssertEqual(snapshot.elsewhere.first?.running, 2)
    XCTAssertTrue(snapshot.hasUnverifiedElsewhere)
    XCTAssertEqual(WorkerParty.address(session: "session-1"), "orca_session_id:session-1")
    XCTAssertNil(WorkerParty.address(session: "term_worker"))
    XCTAssertNil(WorkerParty.address(session: "orca_session_id:session-1"))
  }

  func testResultAndPartyOpenShapes() throws {
    let result = try XCTUnwrap(
      WorkerDockResult([
        "id": "r", "dispatchId": "d", "outcome": "succeeded", "title": "Tests", "name": "Atlas",
        "body": "**Passed**", "report": true, "at": 34, "settlement": "s", "acknowledged": false
      ]))
    XCTAssertTrue(result.report)
    XCTAssertEqual(result.outcome, .succeeded)
    XCTAssertEqual(
      WorkerPartyLocation(["location": ["kind": "chat", "sessionId": "s", "worktreeId": "w"]]),
      .chat(session: "s", worktree: "w"))
    XCTAssertEqual(
      WorkerPartyLocation(["location": ["kind": "terminal", "handle": "term_a"]]),
      .terminal(handle: "term_a", environment: nil))
    XCTAssertEqual(
      WorkerPartyLocation(["location": nil, "lost": "chat"]), .lost(kind: "chat", pairedServer: nil))
  }

  func testWorkerApprovalFrameUsesVersionedNestedApproval() throws {
    var payload: [String: JSONValue] = [
      "v": 1, "approvalId": "prompt", "state": "open", "allowedActions": ["allow", "deny"],
      "allowForSession": true, "personOnly": true, "fromHelper": true,
      "expiresAt": "2030-01-02T03:04:05.000Z",
      "worker": ["handle": "term_one", "dispatchId": "d1", "taskId": "t1"],
      "summary": ["tool": "Shell", "title": "Allow?", "detail": "swift build", "reason": nil]
    ]
    func frame() -> WorkerApprovalsFrame? {
      WorkerApprovalsFrame([
        "type": "approval",
        "entry": [
          "at": "2026-12-01T00:00:00Z", "approval": .object(payload),
          "worker": ["partyKey": "one", "label": "Atlas", "agentKind": "codex"]
        ]
      ])
    }
    XCTAssertEqual(WorkerApprovalsFrame(["type": "begin"]), .begin)
    XCTAssertEqual(WorkerApprovalsFrame(["type": "complete"]), .complete)
    XCTAssertEqual(WorkerApprovalsFrame(["type": "end"]), .end)
    guard case .approval(let open) = frame() else { return XCTFail("Expected approval") }
    XCTAssertEqual(open.worker.label, "Atlas")
    XCTAssertEqual(open.approval.worker.dispatchId, "d1")
    XCTAssertEqual(open.approval.decisions, [.allow, .allowForSession, .deny])
    XCTAssertNotNil(open.approval.expiration)
    payload["allowForSession"] = nil
    guard case .approval(let limited) = frame() else { return XCTFail("Expected approval") }
    XCTAssertEqual(limited.approval.decisions, [.allow, .deny])
    payload["state"] = "answered"
    payload["outcome"] = ["by": "person", "decision": "allow", "forSession": true, "reasonDelivered": false]
    guard case .approval(let closed) = frame() else { return XCTFail("Expected receipt") }
    XCTAssertTrue(closed.approval.decisions.isEmpty)
    XCTAssertEqual(closed.approval.outcome?.forSession, true)
    XCTAssertFalse(closed.pinned)
    payload["v"] = 2
    XCTAssertNil(frame())
  }

  func testMailRangesUseUTF16AndDoNotTreatArbitraryTextAsAnEnvelope() throws {
    let subject = "✅ 测试"
    let body = "🧑🏽‍💻 **All passed**"
    let payload = #"{"outcome":"succeeded","reportPath":"tests.md","dispatchId":"d1"}"#
    let text = "──── From: Atlas (worker_done) ────\nSubject: \(subject)\n\(body)\n[Payload: \(payload)]"
    func pair(_ value: String) -> JSONValue {
      let range = (text as NSString).range(of: value)
      return [.int(Int64(range.location)), .int(Int64(NSMaxRange(range)))]
    }
    let source: JSONValue = [
      "kind": "agent",
      "senders": [
        ["name": "Atlas", "relation": "worker", "agent": "codex", "party": ["address": "dispatch:d1"]]
      ],
      "orchestration": [
        "message": "mail-notice", "mailbox": "run:r", "dispatchId": nil,
        "itemOwner": ["botId": "b1", "name": "Mira"],
        "messages": [
          [
            "messageId": "m", "runId": "r", "from": "dispatch:d1", "ownerSourced": true,
            "content": ["subject": pair(subject), "body": pair(body), "payload": pair(payload)]
          ]
        ]
      ]
    ]
    let item = try XCTUnwrap(
      OrcaChatItem.parse([
        "itemId": "mail",
        "body": [
          "kind": "message", "role": "user", "from": source,
          "blocks": [["type": "text", "text": .string(text)]]
        ]
      ]))
    let notice = try XCTUnwrap(item.detail.agentSource?.mail)
    let fields = try XCTUnwrap(notice.messages.first?.content?.fields(in: text))
    XCTAssertEqual(notice.itemOwner?.name, "Mira")
    XCTAssertTrue(notice.messages[0].ownerSourced)
    XCTAssertEqual(fields.messageType, "worker_done")
    XCTAssertEqual(fields.subject, subject)
    XCTAssertEqual(fields.body, body)
    XCTAssertEqual(fields.outcome, .succeeded)
    XCTAssertEqual(fields.reportPath, "tests.md")
    XCTAssertEqual(fields.dispatchId, "d1")
    XCTAssertNil(AgentMailContent(["subject": [0, 999]])?.fields(in: text))
    XCTAssertNil(AgentMailContent(["subject": [0, 1]])?.fields(in: "😀"))
    XCTAssertNil(AgentMailContent(["subject": [2, 1]]))
    XCTAssertNil(AgentMailContent(["subject": [0, 3], "payload": [2, 8]]))
    XCTAssertNil(AgentMessageSource(["kind": "user", "name": "Atlas"]))
    let future = try XCTUnwrap(
      AgentMessageSource([
        "kind": "agent", "senders": [["name": "Atlas"]],
        "orchestration": ["kind": "mail-notice", "message": "future"]
      ]))
    XCTAssertNil(future.orchestration)
    XCTAssertEqual(future.senders.first?.name, "Atlas")
    let task = try XCTUnwrap(
      AgentMessageSource([
        "kind": "agent", "senders": [],
        "orchestration": ["message": "task", "runId": "r", "taskId": "t", "dispatchId": "d"]
      ]))
    XCTAssertEqual(task.orchestration, .task(runId: "r", taskId: "t", dispatchId: "d"))
  }

  func testSessionWorkerMatchesDispatchOrMostRecentStartAtDelivery() throws {
    let roster = try XCTUnwrap(
      SessionWorkers([
        "workerNotices": true,
        "workers": [
          [
            "dispatchId": "early", "taskId": "1", "runId": "r", "title": "First", "state": "completed",
            "host": "local", "liveness": "exited", "chatSessionId": "chat", "startedAt": 1, "settledAt": 5
          ],
          [
            "dispatchId": "later", "taskId": "2", "runId": "r", "title": "Second", "state": "working",
            "host": "remote", "liveness": "live", "chatSessionId": "chat", "startedAt": 10,
            "progressNote": "Testing", "pendingQuestion": true,
            "backgroundWait": ["since": 12, "commands": ["test"]]
          ]
        ]
      ]))
    XCTAssertTrue(roster.workerNotices)
    XCTAssertEqual(roster.workers.last?.backgroundWait?.commands, ["test"])
    let sender = try XCTUnwrap(
      AgentMessageSender(["party": ["address": "term_one", "orcaSessionId": "chat"]]))
    XCTAssertNil(SessionWorker.matching([sender], at: nil, in: roster.workers))
    XCTAssertEqual(SessionWorker.matching([sender], at: 8, in: roster.workers)?.id, "early")
    XCTAssertEqual(SessionWorker.matching([sender], at: 13, in: roster.workers)?.id, "later")
    let dispatched = try XCTUnwrap(AgentMessageSender(["party": ["address": "dispatch:early"]]))
    XCTAssertEqual(SessionWorker.matching([dispatched], at: nil, in: roster.workers)?.id, "early")
    XCTAssertNil(SessionWorker.matching([sender, dispatched], at: 13, in: roster.workers))
  }
}
