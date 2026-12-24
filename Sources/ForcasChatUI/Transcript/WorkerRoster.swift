import Foundation
import OrcaProtocol

/// Immutable per-visit projection. The chat renderer never owns a client or a polling timer.
public struct ChatWorkerState: Equatable, Sendable {
  public var visit: UUID?
  public var background: BackgroundTaskState?
  public var statusTasks: [BackgroundTask] = []
  public var statusChildren: [AgentChildWorkView] = []
  public var subagents: [SubagentRosterEntry] = []
  public var dockIdentities: [WorkerDockIdentity] = []
  public var dock: [WorkerDockEntry] = []
  public var elsewhere: [WorkerDockElsewhere] = []
  public var dockClosed = false
  public var dockAvailable = false
  public var dockRefused = false
  public var dockGeneration = 0
  public var sessions: [SessionWorker] = []
  public var approvals: [WorkerApprovalEntry] = []
  public var submitting: Set<WorkerApprovalEntry.ID> = []
  public var confirmed: [WorkerApprovalEntry.ID: WorkerApprovalDecision] = [:]
  public var failed: Set<WorkerApprovalEntry.ID> = []
  public var pending: Set<String> = []
  public var stoppingProvider = false
  public var commandGeneration = 0
  public var questionGeneration = 0

  public init() {}

  private var uniqueApprovals: [WorkerApprovalEntry] {
    var seen = Set<WorkerApprovalEntry.ID>()
    return approvals.reversed().filter { seen.insert($0.id).inserted }.reversed()
  }
  var pinned: [WorkerApprovalEntry] { uniqueApprovals.filter(\.pinned) }
  var receipts: [WorkerApprovalEntry] { uniqueApprovals.filter { !$0.pinned } }

  func worker(_ id: String) -> SessionWorker? { sessions.first { $0.dispatchId == id } }
  func approval(_ id: String) -> WorkerApprovalEntry? {
    pinned.first { $0.id.dispatchId == id }
  }
}

struct WorkerBadge: Equatable, Sendable {
  let label: String
  var mark: ActivityMark = .idle
  var failure = false
  var completed = false

  static let needsYou = Self(label: "Needs You", mark: .needsYou)
  static let running = Self(label: "Running", mark: .working)
  static let failed = Self(label: "Failed", failure: true)
  static let done = Self(label: "Completed", completed: true)
  static let unknown = Self(label: "Unavailable")
  static let blocked = Self(label: "Blocked", failure: true)

  static func dock(_ state: WorkerDockState) -> Self {
    switch state {
    case .starting: Self(label: "Starting", mark: .working)
    case .running: .running
    case .waiting: Self(label: "Waiting")
    case .saving: Self(label: "Saving", mark: .working)
    case .failed: .failed
    case .unexpected: Self(label: "Unexpected", failure: true)
    case .stopping: Self(label: "Stopping…", mark: .working)
    case .unavailable: .unknown
    case .needsYou: .needsYou
    case .idle: Self(label: "Idle")
    case .coordinator: Self(label: "Coordinator")
    }
  }

  static func session(_ worker: SessionWorker) -> Self {
    switch worker.state {
    case .completed: return .done
    case .stopped: return Self(label: "Stopped")
    case .failed: return .failed
    case .unverifiable: return .unknown
    case .working:
      // An ask sent to the coordinator is not a prompt for the person viewing the chat.
      if worker.backgroundWait == nil && (worker.activity == .blocked || worker.activity == .waiting) {
        return .needsYou
      }
      if worker.pendingQuestion { return Self(label: "Waiting on coordinator") }
      if worker.backgroundWait != nil { return Self(label: "Waiting on background task") }
      if worker.activity == .done { return Self(label: "Idle") }
      return .running
    }
  }

  static func outcome(_ value: WorkerDockResult.Outcome) -> Self {
    switch value {
    case .succeeded: .done
    case .failed: .failed
    case .stopped: Self(label: "Stopped")
    case .unexpected: Self(label: "Unexpected", failure: true)
    }
  }

  static func provider(_ state: BackgroundTask.State?, settled: Bool, outcome: AgentChildWorkView.Outcome?)
    -> Self
  {
    if settled {
      switch outcome {
      case .failed: return .failed
      case .cancelled: return Self(label: "Stopped")
      case .succeeded: return .done
      case .unknown, nil: return Self(label: "Finished")
      }
    }
    switch state {
    case .blocked: return .needsYou
    case .idle: return Self(label: "Idle")
    case .waiting: return Self(label: "Waiting")
    case .monitoring: return Self(label: "Monitoring", mark: .working)
    case .unverifiable: return .unknown
    case .done: return Self(label: "Finished")
    default: return .running
    }
  }

  static func subagent(_ state: SubagentEntry.State) -> Self {
    switch state {
    case .working: .running
    case .completed: .done
    case .idle: Self(label: "Idle")
    case .failed: .failed
    case .stopped: Self(label: "Stopped")
    case .unverifiable: .unknown
    }
  }
}

struct WorkerRosterRow: Identifiable, Equatable, Sendable {
  let id: String
  let title: String
  let badge: WorkerBadge
  var name: String?
  var agent: String?
  var model: String?
  var note: String?
  var detail: String?
  var start: Double?
  var end: Double?
  var tokens: Int?
  var link: WorkerLink?
  var dock: WorkerDockEntry?
  var providerTarget: String?
  var invocation: ChildInvocation?
  var command = false
  var background = false
  var settled = false
  /// A Worker at work, by the rule that the header and the notch count by.
  var atWork = false
  var subagent: String?
}

struct WorkerRoster: Equatable, Sendable {
  let rows: [WorkerRosterRow]
  let elsewhere: [WorkerDockElsewhere]
  let incomplete: Bool
  let visible: Bool
  let label: String
  let tokens: Int?
  let mark: ActivityMark
  let failed: Int
  let needsYou: Int
  let running: Int
  let backgroundCount: Int

  enum Source { case dock, provider }
  let source: Source

  init(_ turn: ChatTurnIndicator, source: Source = .dock) {
    self.source = source
    let state = turn.workerState
    let isDock = source == .dock
    let closed = isDock && (state.dockClosed || state.background?.workerDock?.open == false)
    let roster = isDock ? (closed ? [] : Self.dispatchRows(state)) : Self.providerRows(turn)
    rows = roster.sorted { lhs, rhs in
      func priority(_ row: WorkerRosterRow) -> Int {
        row.badge.mark == .needsYou ? 0 : row.settled ? 2 : 1
      }
      return priority(lhs) < priority(rhs)
    }
    elsewhere = isDock && !closed ? state.elsewhere : []
    incomplete = !isDock && state.background?.incomplete == true
    needsYou = rows.filter { $0.badge.mark == .needsYou }.count
    failed = rows.filter(\.badge.failure).count
    backgroundCount = rows.filter(\.background).count
    running = rows.filter { isDock ? $0.atWork : $0.badge.mark == .working && !$0.settled }.count
    mark = needsYou > 0 ? .needsYou : running > 0 || !elsewhere.isEmpty ? .working : .idle
    visible =
      !closed
      && (!rows.isEmpty || !elsewhere.isEmpty || incomplete
        || (isDock
          && (turn.workers != nil || (state.background?.workerDock?.open == true && !state.dockAvailable))))
    let sum = rows.compactMap(\.tokens).reduce(0) { $0 + min(Int.max - $0, max(0, $1)) }
    tokens = sum > 0 ? sum : isDock ? turn.tokens : nil
    let total = "\(rows.count) worker" + (rows.count == 1 ? "" : "s")
    if !isDock {
      label = "Background tasks · \(rows.count)"
    } else if needsYou > 0 {
      let pending = needsYou == 1 ? "1 needs you" : "\(needsYou) need you"
      label = rows.count > 1 ? pending + " · " + total : pending
    } else if running > 0 {
      label = "Workers · \(running) running" + (failed > 0 ? " · \(failed) failed" : "")
    } else if failed > 0 {
      label = "Workers · \(failed) failed"
    } else if !rows.isEmpty {
      label = total
    } else if !elsewhere.isEmpty {
      let other = elsewhere.reduce(0) { $0 + min(Int.max - $0, $1.running) }
      label = "\(other) elsewhere"
    } else {
      label = turn.workers ?? (state.dockRefused ? "Workers unavailable" : "Workers")
    }
  }

  private static func dispatchRows(_ state: ChatWorkerState) -> [WorkerRosterRow] {
    let prompts = Dictionary(
      state.pinned.map { ($0.id.dispatchId, $0) }, uniquingKeysWith: { first, _ in first })
    var roster: [WorkerRosterRow] = []
    var dispatches = Set<String>()
    func appendEntry(_ entry: WorkerDockEntry) {
      guard dispatches.insert(entry.dispatchId).inserted else { return }
      let prompt = prompts[entry.dispatchId]
      let worker = state.worker(entry.dispatchId)
      let badge = prompt != nil ? WorkerBadge.needsYou : .dock(entry.state)
      let question = badge.mark == .needsYou ? (entry.reason ?? worker?.summary) : nil
      let progress = entry.progressNote ?? worker?.progressNote ?? entry.reason
      let note = prompt?.approval.summary.title ?? question ?? progress
      roster.append(
        .init(
          id: "dock:" + entry.dispatchId, title: entry.title,
          badge: badge, name: entry.name, agent: entry.agent ?? worker?.agent, model: entry.model,
          note: note,
          detail: entry.reason, start: entry.startedAt ?? worker?.startedAt,
          end: entry.state.failure ? entry.changedAt : nil, link: WorkerLink(dispatch: entry.dispatchId),
          dock: entry, background: ![.agent, .worker].contains(entry.kind), settled: entry.settlement != nil,
          atWork: prompt == nil && entry.kind == .worker && entry.state.isAtWork))
    }
    if state.dockIdentities.isEmpty {
      for entry in state.dock { appendEntry(entry) }
    } else {
      let details = Dictionary(state.dock.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
      for identity in state.dockIdentities {
        if let entry = details[identity.id], entry.dispatchId == identity.dispatchId {
          appendEntry(entry)
          continue
        }
        // Large docks page details. Count every identity now without inventing owner actions.
        guard dispatches.insert(identity.dispatchId).inserted else { continue }
        let prompt = prompts[identity.dispatchId]
        let worker = state.worker(identity.dispatchId)
        roster.append(
          .init(
            id: "dock:" + identity.dispatchId, title: worker?.title ?? prompt?.worker.label ?? "Worker",
            badge: prompt == nil ? .dock(identity.state) : .needsYou, agent: worker?.agent,
            note: prompt?.approval.summary.title ?? (identity.state == .needsYou ? worker?.summary : nil)
              ?? worker?.progressNote,
            start: worker?.startedAt,
            end: identity.state.failure ? identity.changedAt : nil,
            link: WorkerLink(dispatch: identity.dispatchId),
            background: ![.agent, .worker].contains(identity.kind ?? .worker),
            settled: identity.settlement != nil,
            atWork: prompt == nil && (identity.kind ?? .worker) == .worker && identity.state.isAtWork))
      }
    }
    for entry in state.pinned where dispatches.insert(entry.id.dispatchId).inserted {
      roster.append(
        .init(
          id: "dock:" + entry.id.dispatchId, title: entry.worker.taskTitle ?? entry.worker.label,
          badge: .needsYou, name: entry.worker.label, agent: entry.worker.agentKind,
          note: entry.approval.summary.title,
          link: WorkerLink(dispatch: entry.id.dispatchId)))
    }
    // A session list can lag a settlement. A current dock owns its own membership.
    if !state.dockAvailable && state.background?.workerDock?.open != false {
      for worker in state.sessions where worker.running && dispatches.insert(worker.id).inserted {
        roster.append(
          .init(
            id: "dock:" + worker.id, title: worker.title, badge: .session(worker), agent: worker.agent,
            note: WorkerBadge.session(worker).mark == .needsYou
              ? worker.summary ?? worker.progressNote : worker.progressNote ?? worker.summary,
            start: worker.startedAt,
            link: WorkerLink(dispatch: worker.id), atWork: WorkerBadge.session(worker) == .running))
      }
    }
    return roster
  }

  private static func providerRows(_ turn: ChatTurnIndicator) -> [WorkerRosterRow] {
    let state = turn.workerState
    var roster: [WorkerRosterRow] = []
    var providerIds = Set<String>()
    var childIds = Set<String>()
    for child in state.background?.children ?? state.statusChildren where childIds.insert(child.id).inserted {
      if let provider = child.providerId { providerIds.insert(provider) }
      let settled = child.membership == .settled
      let target = child.providerId.flatMap { state.background?.canStop(taskId: $0) == true ? $0 : nil }
      let invocation = child.invocation.flatMap {
        state.background?.commandDetailsAvailable.contains($0) == true ? $0 : nil
      }
      roster.append(
        .init(
          id: "child:" + child.id, title: child.name ?? child.description ?? child.kind.rawValue.capitalized,
          badge: .provider(child.state, settled: settled, outcome: child.outcome),
          agent: child.agentType, model: child.model, note: child.operation?.toolName ?? child.lastMessage,
          detail: child.lastMessage ?? child.operation?.input ?? child.description,
          start: child.firstObservedAt, end: child.settledAt, tokens: child.totalTokens,
          providerTarget: target, invocation: invocation, command: child.kind == .command,
          background: child.kind != .agent, settled: settled,
          subagent: child.kind == .agent ? child.providerId : nil))
    }
    func appendTasks(_ tasks: [BackgroundTask], settled: Bool) {
      for task in tasks where !childIds.contains(task.id) && providerIds.insert(task.id).inserted {
        let target = !settled && state.background?.canStop(taskId: task.id) == true ? task.id : nil
        roster.append(
          .init(
            id: "provider:" + task.id, title: task.name ?? task.description ?? task.kind.rawValue.capitalized,
            badge: .provider(task.state, settled: settled, outcome: nil),
            note: task.name == nil ? nil : task.description, detail: task.description, start: task.startedAt,
            tokens: task.totalTokens, providerTarget: target, command: task.kind == .command,
            background: task.kind != .agent, settled: settled,
            subagent: task.kind == .agent ? task.id : nil))
      }
    }
    appendTasks(state.background?.tasks ?? state.statusTasks, settled: false)
    appendTasks(state.background?.settledTasks ?? [], settled: true)
    return roster
  }
}
