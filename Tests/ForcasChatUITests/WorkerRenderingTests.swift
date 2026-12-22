import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import ForcasChatUI

enum WorkerFixtures {
  static func entry(_ dispatch: String, state: String, name: String, task: String) throws -> WorkerDockEntry {
    var raw: [String: JSONValue] = [
      "id": .string("row-" + dispatch), "dispatchId": .string(dispatch), "source": "source",
      "state": .string(state), "title": .string(task), "name": .string(name),
      "agent": "codex", "stoppable": true
    ]
    if state == "failed" {
      raw["settlement"] = "settled"
      raw["reason"] = "Build failed"
      raw["resultId"] = "report"
    } else {
      raw["progressNote"] = "Reviewing the test plan"
    }
    return try XCTUnwrap(WorkerDockEntry(.object(raw)))
  }

  static func approval(
    _ dispatch: String, closed: Bool = false, name: String = "Mira",
    agent: String = "codex", task: String = "Check protocols",
    summary: JSONValue = [
      "title": "Run the test suite?", "tool": "Shell", "detail": "swift test --filter ChatContractTests"
    ]
  ) throws -> WorkerApprovalEntry {
    var raw: [String: JSONValue] = [
      "v": 1, "state": closed ? "answered" : "open", "approvalId": "request",
      "worker": ["handle": "term_one", "taskId": "task", "dispatchId": .string(dispatch)],
      "summary": summary,
      "allowForSession": true, "allowedActions": ["allow", "deny"]
    ]
    if closed { raw["outcome"] = ["by": "person", "decision": "allow", "forSession": true] }
    return try XCTUnwrap(
      WorkerApprovalEntry([
        "worker": ["label": .string(name), "agentKind": .string(agent), "task": ["title": .string(task)]],
        "approval": .object(raw), "at": "2026-01-01T00:00:05Z", "askedAt": "2026-01-01T00:00:02Z"
      ]))
  }

  static func turn() throws -> ChatTurnIndicator {
    var turn = ChatTurnIndicator(working: false)
    turn.workerState.dock = [
      try entry("a", state: "running", name: "Mira", task: "Check protocols"),
      try entry("b", state: "running", name: "Atlas", task: "Test changes"),
      try entry("c", state: "failed", name: "Noah", task: "Build")
    ]
    turn.workerState.dockAvailable = true
    turn.workerState.approvals = [try approval("a")]
    turn.workerState.elsewhere = [
      try XCTUnwrap(
        WorkerDockElsewhere(["sessionId": "session_a", "source": "s", "running": 2, "title": "Sidebar"]))
    ]
    return turn
  }

  @MainActor static func callbacks() -> ChatCallbacks {
    var callbacks = ChatCallbacks()
    callbacks.answerWorker = { _, _ in }
    callbacks.openWorker = { _ in }
    callbacks.stopWorker = { _ in }
    callbacks.clearWorker = { _ in }
    callbacks.workerResult = { _ in nil }
    return callbacks
  }
}

final class WorkerRenderingTests: XCTestCase {
  func testIdleDockCountsApprovalOnceAndKeepsUnacknowledgedFailures() throws {
    var turn = try WorkerFixtures.turn()
    let roster = WorkerRoster(turn)
    XCTAssertFalse(turn.working)
    XCTAssertTrue(roster.visible)
    XCTAssertEqual(roster.rows.count, 3)
    XCTAssertEqual(roster.running, 1)
    XCTAssertEqual(roster.needsYou, 1)
    XCTAssertEqual(roster.failed, 1)
    XCTAssertEqual(roster.rows[0].note, "Run the test suite?")
    XCTAssertEqual(roster.rows[1].note, "Reviewing the test plan")
    XCTAssertEqual(roster.rows[0].badge.mark, .needsYou)
    XCTAssertEqual(roster.elsewhere.first?.running, 2)
    turn.workerState.dock.removeFirst(2)
    turn.workerState.approvals = []
    turn.workerState.elsewhere = []
    XCTAssertTrue(WorkerRoster(turn).visible)
    XCTAssertEqual(WorkerRoster(turn).mark, .idle)
    turn.workerState.dock = []
    XCTAssertFalse(WorkerRoster(turn).visible)
    turn.workerState.approvals = [try WorkerFixtures.approval("a")]
    XCTAssertTrue(WorkerRoster(turn).visible)
    XCTAssertEqual(WorkerRoster(turn).needsYou, 1)
  }

  func testMetadataOnlyDockKeepsOrderAndNeverSynthesizesOwnerActions() throws {
    var turn = ChatTurnIndicator()
    turn.workerState.dockAvailable = true
    turn.workerState.dock = [try WorkerFixtures.entry("b", state: "running", name: "Atlas", task: "Test")]
    let id = try XCTUnwrap(turn.workerState.dock.first?.id)
    turn.workerState.dockIdentities = [
      try XCTUnwrap(WorkerDockIdentity(["id": "missing", "dispatchId": "a", "state": "needs-you"])),
      try XCTUnwrap(WorkerDockIdentity(["id": .string(id), "dispatchId": "b", "state": "running"]))
    ]
    turn.workerState.sessions = [try AgentFixtures.worker("a")]
    let roster = WorkerRoster(turn)
    XCTAssertEqual(roster.rows.map(\.id), ["dock:a", "dock:b"])
    XCTAssertEqual(roster.rows.first?.title, "Audit")
    XCTAssertNil(roster.rows.first?.dock)
    XCTAssertEqual(roster.rows.last?.dock?.dispatchId, "b")
    XCTAssertEqual(roster.running, 1)
    XCTAssertEqual(roster.needsYou, 1)
  }

  func testWorkerAskingItsCoordinatorIsDistinctFromAUserPrompt() throws {
    func badge(_ activity: String, ask: Bool = false, background: Bool = false) throws -> WorkerBadge {
      var raw: [String: JSONValue] = [
        "dispatchId": "d", "taskId": "t", "runId": "r", "title": "Review", "state": "working",
        "activity": .string(activity), "pendingQuestion": .bool(ask),
        "liveness": "live", "host": "local", "startedAt": 1
      ]
      if background { raw["backgroundWait"] = ["since": 2, "commands": ["test"]] }
      return .session(try XCTUnwrap(SessionWorker(.object(raw))))
    }
    XCTAssertEqual(try badge("working", ask: true).label, "Waiting on coordinator")
    XCTAssertEqual(try badge("waiting", ask: true), .needsYou)
    XCTAssertEqual(try badge("blocked"), .needsYou)
    XCTAssertEqual(try badge("unknown"), .running)
    XCTAssertEqual(try badge("working", background: true).mark, .idle)
  }

  func testAuthoritativeChildViewsSuppressTaskDuplicatesAndStopsForSettledRows() throws {
    var turn = ChatTurnIndicator()
    turn.workerState.background = try XCTUnwrap(
      BackgroundTaskState([
        "state": "monitoring", "supportsTaskStop": true, "incomplete": true,
        "tasks": [["kind": "agent", "id": "agent"], ["kind": "command", "id": "cmd"]],
        "settledTasks": [["kind": "agent", "id": "prior"]],
        "children": [
          [
            "id": "child", "providerId": "agent", "kind": "agent", "state": "working", "membership": "live",
            "stoppable": true, "totalTokens": 1500
          ],
          [
            "id": "command", "providerId": "cmd", "kind": "command", "state": "done", "membership": "settled",
            "stoppable": true, "outcome": "failed"
          ]
        ]
      ]))
    XCTAssertFalse(WorkerRoster(turn).visible)
    let roster = WorkerRoster(turn, source: .provider)
    XCTAssertTrue(roster.visible)
    XCTAssertTrue(roster.incomplete)
    XCTAssertEqual(roster.rows.count, 3)
    XCTAssertEqual(roster.rows.first?.providerTarget, "agent")
    XCTAssertNil(roster.rows[1].providerTarget)
    XCTAssertNil(roster.rows[2].providerTarget)
    XCTAssertEqual(roster.tokens, 1500)
    XCTAssertEqual(roster.backgroundCount, 1)
    XCTAssertEqual(roster.running, 1)
  }

  func testWorkerApprovalReceiptReturnsToAskedTime() throws {
    let receipt = try WorkerFixtures.approval("d", closed: true)
    let before = ChatRow(
      item: .init(
        itemId: "before", sequence: 1, observedAt: receipt.orderTime - 1000,
        kind: .userMessage(text: "Test")))
    let after = ChatRow(
      item: .init(
        itemId: "after", sequence: 2, observedAt: receipt.orderTime + 1000,
        kind: .assistantMessage(text: "Done", isStreaming: false)))
    let result = WorkerApprovalTimeline.applying([receipt], to: [before, after])
    XCTAssertEqual(result.map(\.workerReceipt), [nil, receipt, nil])
    XCTAssertEqual(result[1].workerReceipt?.receiptText, "Allowed for Session")
    XCTAssertEqual(receipt.orderTime, 1_767_225_602_000)
  }

  func testSubagentSheetSeparatesChildOutputAndRetainsActionableGates() throws {
    let child = OrcaChatScope(["agentId": "agent"])
    let root = ChatRow(
      item: .init(
        itemId: "root", sequence: 1,
        kind: .assistantMessage(text: "Main", isStreaming: false)))
    let detail = ChatRow(
      item: .init(
        itemId: "detail", sequence: 3,
        kind: .assistantMessage(text: "Child answer", isStreaming: false), scope: child))
    let prompt = ChatRow(
      item: .init(
        itemId: "question", sequence: 4,
        kind: .question(question: "Choose", options: [], resolutionState: "pending", selectedOptionId: nil),
        scope: child), actionable: true)
    let roster = try XCTUnwrap(
      SubagentRosterEntry([
        "itemId": "head", "sequence": 2, "revision": 1,
        "entry": ["id": "agent", "label": "Review", "state": "working"]
      ]))
    let projection = SubagentThreads([root, detail, prompt], roster: [roster])
    XCTAssertEqual(projection.conversation.count, 3)
    XCTAssertEqual(projection.conversation[1].subagentHead?.title, "Review")
    XCTAssertTrue(projection.conversation[2].actionable)
    XCTAssertEqual(projection.children["agent"], [detail])
    XCTAssertEqual(ChatWorker.active(in: [], roster: [roster]).first?.name, "Review")
    let owner = OrcaChatScope([
      "agentId": "task", "parentAgentId": "agent", "producerKind": "background",
      "body": ["kind": "message", "blocks": [["type": "background-task", "taskId": "task"]]]
    ])
    XCTAssertEqual(owner.transcriptAgent, "agent")
    XCTAssertEqual(owner.agent, "task")
  }

  func testCommandExitLabelUsesOnlySingleLineHostSummary() {
    let command: [String: JSONValue] = [
      "kind": "command", "taskId": "t", "state": "failed", "summary": "Process failed with exit code: 1"
    ]
    func status(_ changes: [String: JSONValue]) -> String? {
      ChatCardContent(.init("background-task", .object(command.merging(changes) { _, next in next }))).state
    }
    XCTAssertEqual(status([:]), "exit 1")
    XCTAssertEqual(status(["kind": "agent"]), "failed")
    XCTAssertEqual(status(["parentToolUseId": "t"]), "failed")
    XCTAssertEqual(status(["summary": "The log:\nexit code: 1"]), "failed")
  }
}

extension ChatStreamPolishTests {
  @MainActor
  func testRenderWorkerDockAndApprovals() async throws {
    guard let folder = ProcessInfo.processInfo.environment["FORCAS_CHAT_STREAM_RENDER_DIR"] else { return }
    _ = NSApplication.shared
    let directory = URL(fileURLWithPath: folder, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let turn = try WorkerFixtures.turn()
    let callbacks = WorkerFixtures.callbacks()
    let entry = try XCTUnwrap(turn.workerState.approvals.first)
    let receipt = try WorkerFixtures.approval("a", closed: true)
    for scheme in [ColorScheme.light, .dark] {
      try await capture("worker-dock", scheme: scheme, in: directory, spacing: 10) {
        LiveStrip(turn: turn)
        WorkerDockRoster(roster: WorkerRoster(turn), state: turn.workerState, callbacks: callbacks)
        WorkerApprovalReceipt(entry: receipt, callbacks: callbacks)
        WorkerApprovalCard(entry: entry, state: turn.workerState, callbacks: callbacks)
      }
      try await capture("worker-idle", scheme: scheme, in: directory) {
        ChatTranscript(
          rows: [
            ChatRow(
              item: .init(
                itemId: "answer", sequence: 1,
                kind: .assistantMessage(text: "Tests completed.", isStreaming: false)))
          ], turn: turn, callbacks: callbacks
        ).frame(height: 380)
      }
    }
  }
}

extension WorkerRenderingTests {
  func testOnlyWorkersAtWorkAreCounted() throws {
    let rows = [
      ("a", "worker", "running"), ("b", "worker", "starting"), ("c", "worker", "stopping"),
      ("d", "worker", "saving"), ("e", "worker", "waiting"), ("f", "worker", "needs-you"),
      ("g", "worker", "unavailable"), ("h", "agent", "running"), ("i", "command", "running"),
      ("j", "monitor", "running")
    ]
    var turn = ChatTurnIndicator()
    turn.workerState.dockAvailable = true
    turn.workerState.dockIdentities = try rows.map { row in
      try XCTUnwrap(
        WorkerDockIdentity([
          "id": .string(row.0), "dispatchId": .string(row.0), "kind": .string(row.1),
          "state": .string(row.2)
        ]))
    }
    XCTAssertEqual(WorkerRoster(turn).rows.count, rows.count)
    XCTAssertEqual(WorkerRoster(turn).running, 3)
    turn.workerState.approvals = [try WorkerFixtures.approval("a")]
    XCTAssertEqual(WorkerRoster(turn).running, 2, "It waits for a person")
  }

  func testPriorityPluralizationAndClosedDockIgnoreLaggingSessions() throws {
    var turn = try WorkerFixtures.turn()
    let mira = try WorkerFixtures.approval("a")
    let atlas = try WorkerFixtures.approval("b")
    turn.workerState.elsewhere = []
    turn.workerState.dock = Array(turn.workerState.dock.prefix(1))
    XCTAssertEqual(WorkerRoster(turn).label, "1 needs you")
    for i in ["b", "c", "d", "e"] {
      turn.workerState.dock.insert(
        try WorkerFixtures.entry(i, state: "running", name: "Agent", task: "Task"), at: 0)
    }
    turn.workerState.approvals = [mira, atlas, mira]
    XCTAssertEqual(WorkerRoster(turn).label, "2 need you · 5 workers")
    XCTAssertEqual(WorkerRoster(turn).rows.prefix(2).map(\.badge), [.needsYou, .needsYou])
    XCTAssertEqual(turn.workerState.pinned.count, 2)
    turn.workerState.approvals = []
    XCTAssertEqual(WorkerRoster(turn).label, "Workers · 5 running")
    turn.workerState.sessions = [try AgentFixtures.worker("d")]
    turn.workerState.dockClosed = true
    XCTAssertFalse(WorkerRoster(turn).visible)
    turn.workerState.dockClosed = false
    turn.workerState.background = try XCTUnwrap(
      BackgroundTaskState(["state": "monitoring", "workerDock": ["open": false, "revision": "1"]]))
    XCTAssertFalse(WorkerRoster(turn).visible)
  }

  func testSelectionFollowsDispatchAndApprovalAcrossReordersAndReceipts() throws {
    let first = try WorkerFixtures.approval("a")
    let second = try WorkerFixtures.approval("b")
    XCTAssertEqual(first.id.approvalId, second.id.approvalId)
    var selection = ApprovalSelection()
    XCTAssertEqual(selection.current(in: [first, second]), first.id)
    selection.selected = second.id
    XCTAssertEqual(selection.current(in: [first, second]), second.id)
    XCTAssertEqual(selection.current(in: [second, first]), second.id)
    XCTAssertEqual(selection.current(in: [first]), first.id)
    XCTAssertNil(selection.current(in: []))
    var state = ChatWorkerState()
    state.approvals = [first, second, try WorkerFixtures.approval("b", closed: true)]
    XCTAssertEqual(state.pinned.map(\.id), [first.id])
    XCTAssertEqual(state.receipts.map(\.id), [second.id])
  }

  func testRosterAndApprovalsShareAvailableHeight() {
    let roster = ChatDockMetrics(height: 588, composer: 92, workers: true, expanded: true, requests: 0)
    XCTAssertEqual(roster.roster, 280)
    XCTAssertEqual(roster.approvals, 0)
    let both = ChatDockMetrics(height: 588, composer: 180, workers: true, expanded: true, requests: 6)
    XCTAssertLessThanOrEqual(both.roster + both.approvals, 588 - 180 - 40 - 80)
    XCTAssertLessThan(both.approvals, 196)
  }

  func testSubagentsCannotInflateWorkerDock() throws {
    let entry = try XCTUnwrap(
      SubagentRosterEntry([
        "itemId": "a", "sequence": 1, "revision": 1,
        "entry": ["id": "child", "label": "Review", "state": "working"]
      ]))
    var turn = ChatTurnIndicator(working: true)
    turn.roster = ChatWorker.active(in: [], roster: [entry])
    XCTAssertEqual(turn.roster.count, 1)
    XCTAssertFalse(WorkerRoster(turn).visible)
    XCTAssertEqual(WorkerRoster(turn).running, 0)
  }
}
