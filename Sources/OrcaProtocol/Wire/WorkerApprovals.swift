import Foundation

public enum WorkerApprovalDecision: String, Sendable, CaseIterable {
  case allow, allowForSession, deny
}

public struct WorkerApproval: Sendable, Equatable {
  public enum State: String, Sendable { case open, answered, expired }

  public struct Worker: Sendable, Equatable {
    public let handle: String
    public let dispatchId: String
    public let taskId: String
  }

  public struct Summary: Sendable, Equatable {
    public let title: String
    public let tool: String?
    public let detail: String?
    public let reason: String?
  }

  public struct Outcome: Sendable, Equatable {
    public enum Answerer: String, Sendable {
      case person, coordinator, auto, unknown
      case workerChat = "worker-chat"
      case workerTerminal = "worker-terminal"
      case terminalOnly = "terminal-only"
      case workerEnded = "worker-ended"
    }
    public let by: Answerer
    public let decision: WorkerApprovalDecision?
    public let forSession: Bool
    public let reason: String?
    public let reasonDelivered: Bool
  }

  public let approvalId: String
  public let state: State
  public let worker: Worker
  public let summary: Summary
  public let allowedActions: [WorkerApprovalDecision]
  public let allowForSession: Bool
  public let fromHelper: Bool
  public let personOnly: Bool
  public let expiresAt: String?
  public let outcome: Outcome?

  public init?(_ raw: JSONValue) {
    guard raw["v"]?.intValue == 1, let id = raw.nonemptyString("approvalId"),
      let state = raw["state"]?.stringValue.flatMap(State.init), let worker = raw["worker"],
      let handle = worker.nonemptyString("handle"), let dispatch = worker.nonemptyString("dispatchId"),
      let task = worker.nonemptyString("taskId"), let summary = raw["summary"],
      let title = summary.nonemptyString("title"), let actions = raw["allowedActions"]?.arrayValue
    else { return nil }
    approvalId = id
    self.state = state
    self.worker = Worker(handle: handle, dispatchId: dispatch, taskId: task)
    self.summary = Summary(
      title: title, tool: summary.nonemptyString("tool"), detail: summary.nonemptyString("detail"),
      reason: summary.nonemptyString("reason"))
    allowedActions = actions.compactMap { $0.stringValue.flatMap(WorkerApprovalDecision.init) }
      .filter { $0 != .allowForSession }
    allowForSession = raw["allowForSession"] == true
    fromHelper = raw["fromHelper"] == true
    personOnly = raw["personOnly"] == true
    expiresAt = raw["expiresAt"]?.stringValue
    outcome = raw["outcome"].map { value in
      Outcome(
        by: value["by"]?.stringValue.flatMap(Outcome.Answerer.init) ?? .unknown,
        decision: value["decision"]?.stringValue.flatMap(WorkerApprovalDecision.init),
        forSession: value["forSession"] == true, reason: value.nonemptyString("reason"),
        reasonDelivered: value["reasonDelivered"] == true)
    }
  }

  /// Session scope is a separate grant. An ordinary Allow never implies it.
  public var decisions: [WorkerApprovalDecision] {
    guard state == .open, outcome == nil else { return [] }
    return WorkerApprovalDecision.allCases.filter {
      $0 == .allowForSession ? allowForSession : allowedActions.contains($0)
    }
  }

  public var expiration: Date? {
    guard let expiresAt else { return nil }
    return (try? Date(expiresAt, strategy: .iso8601.time(includingFractionalSeconds: true)))
      ?? (try? Date(expiresAt, strategy: .iso8601))
  }
}

/// The outer worker supplies display identity. Only the versioned approval names the write target.
public struct WorkerApprovalEntry: Identifiable, Sendable, Equatable {
  public struct CrewWorker: Sendable, Equatable {
    public let partyKey: String?
    public let label: String
    public let agentKind: String?
    public let hostLabel: String?
    public let status: String?
    public let taskTitle: String?
    public let progress: String?
    public let sendAddress: String?
  }
  public struct ID: Hashable, Sendable {
    public let dispatchId: String
    public let approvalId: String
  }
  public var id: ID { ID(dispatchId: approval.worker.dispatchId, approvalId: approval.approvalId) }
  public let approval: WorkerApproval
  public let worker: CrewWorker
  public let at: String
  public let askedAt: String?
  public var pinned: Bool { approval.state == .open || approval.outcome?.by == .terminalOnly }

  public init?(_ raw: JSONValue) {
    guard let approval = raw["approval"].flatMap(WorkerApproval.init),
      let worker = raw["worker"], let label = worker["label"]?.stringValue,
      let at = raw["at"]?.stringValue
    else { return nil }
    self.approval = approval
    self.worker = CrewWorker(
      partyKey: worker.nonemptyString("partyKey"), label: label.nonEmpty ?? approval.worker.handle,
      agentKind: worker.agentIdentifier(
        preferring: ["agentKind", "agent", "agentType", "provider", "harness", "backend"]),
      hostLabel: worker.nonemptyString("hostLabel"),
      status: worker.nonemptyString("status"), taskTitle: worker["task"]?.nonemptyString("title"),
      progress: worker.nonemptyString("progress"), sendAddress: worker.nonemptyString("sendAddress"))
    self.at = at
    askedAt = raw.nonemptyString("askedAt")
  }
}

public enum WorkerApprovalsFrame: Sendable, Equatable {
  case begin
  case approval(WorkerApprovalEntry)
  case complete, end

  public init?(_ raw: JSONValue) {
    switch raw["type"]?.stringValue {
    case "begin": self = .begin
    case "approval":
      guard let entry = raw["entry"].flatMap(WorkerApprovalEntry.init) else { return nil }
      self = .approval(entry)
    case "complete": self = .complete
    case "end": self = .end
    default: return nil
    }
  }
}
