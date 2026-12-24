import Foundation

public struct BackgroundTask: Identifiable, Equatable, Sendable {
  public enum State: String, Sendable { case working, monitoring, waiting, blocked, done, idle, unverifiable }
  public let id: String
  public let kind: WorkerKind
  public let description: String?
  public let name: String?
  public let state: State?
  public let startedAt: Double?
  public let totalTokens: Int?
  public let stoppable: Bool

  public init?(_ raw: JSONValue) {
    guard let id = raw.nonemptyString("id"), let kind = raw.nonemptyString("kind") else { return nil }
    self.id = id
    self.kind = WorkerKind(rawValue: kind) ?? .unknown
    description = raw.nonemptyString("description")
    name = raw.nonemptyString("name")
    state = raw["state"]?.stringValue.flatMap(State.init)
    startedAt = raw["startedAt"]?.doubleValue
    totalTokens = raw["totalTokens"]?.intValue
    // Early hosts only sent targetable rows. An explicit false always wins.
    stoppable = raw["stoppable"] == nil || raw["stoppable"] == true
  }
}

public struct AgentOperation: Sendable, Equatable {
  public let toolName: String
  public let input: String?
  public let basis: String?
  public let observedAt: Double?

  public init?(_ raw: JSONValue) {
    guard let tool = raw.nonemptyString("toolName") else { return nil }
    toolName = tool
    input = raw.nonemptyString("input")
    basis = raw.nonemptyString("basis")
    observedAt = raw["observedAt"]?.doubleValue
  }
}

public struct ChildInvocation: Sendable, Hashable {
  public let childWorkId: String
  public let invocationId: String
  public let generation: Int

  init?(_ raw: JSONValue, child: String? = nil) {
    guard let id = child ?? raw.nonemptyString("childWorkId"),
      let invocation = raw.nonemptyString("invocationId"),
      let generation = raw["generation"]?.intValue, generation > 0
    else { return nil }
    childWorkId = id
    invocationId = invocation
    self.generation = generation
  }
}

public struct AgentChildWorkView: Identifiable, Sendable, Equatable {
  public enum Membership: String, Sendable { case live, settled }
  public enum Outcome: String, Sendable { case succeeded, failed, cancelled, unknown }
  public let id: String
  public let providerId: String?
  public let kind: WorkerKind
  public let name: String?
  public let description: String?
  public let agentType: String?
  public let model: String?
  public let effort: String?
  public let state: BackgroundTask.State
  public let membership: Membership
  public let outcome: Outcome?
  public let operation: AgentOperation?
  public let lastMessage: String?
  public let parentChildWorkId: String?
  public let firstObservedAt: Double?
  public let observedAt: Double?
  public let settledAt: Double?
  public let totalTokens: Int?
  public let stoppable: Bool
  public let invocation: ChildInvocation?

  public init?(_ raw: JSONValue) {
    guard let id = raw.nonemptyString("id"), let kind = raw.nonemptyString("kind"),
      let membership = raw["membership"]?.stringValue.flatMap(Membership.init)
    else { return nil }
    self.id = id
    self.kind = WorkerKind(rawValue: kind) ?? .unknown
    providerId = raw.nonemptyString("providerId")
    name = raw.nonemptyString("name")
    description = raw.nonemptyString("description")
    agentType = raw.agentIdentifier(
      preferring: ["agentType", "agent", "agentKind", "provider", "harness", "backend"])
    model = raw.nonemptyString("model")
    effort = raw.nonemptyString("effort")
    state = raw["state"]?.stringValue.flatMap(BackgroundTask.State.init) ?? .unverifiable
    self.membership = membership
    outcome = raw["outcome"]?.stringValue.flatMap(Outcome.init)
    operation = raw["operation"].flatMap(AgentOperation.init)
    lastMessage = raw.nonemptyString("lastMessage")
    parentChildWorkId = raw.nonemptyString("parentChildWorkId")
    firstObservedAt = raw["firstObservedAt"]?.doubleValue
    observedAt = raw["observedAt"]?.doubleValue
    settledAt = raw["settledAt"]?.doubleValue
    totalTokens = raw["totalTokens"]?.intValue
    stoppable = raw["stoppable"] == true
    invocation = raw["invocation"].flatMap { ChildInvocation($0, child: id) }
  }
}

public struct BackgroundTaskState: Equatable, Sendable {
  public enum State: String, Sendable { case monitoring }
  public let state: State
  public let workerDock: WorkerDockPresence?
  public let tasks: [BackgroundTask]
  public let settledTasks: [BackgroundTask]
  public let supportsTaskStop: Bool
  public let supportsStopAll: Bool
  public let children: [AgentChildWorkView]
  public let incomplete: Bool
  public let commandDetailsAvailable: Set<ChildInvocation>

  public init?(_ raw: JSONValue) {
    guard raw["state"] == "monitoring" else { return nil }
    state = .monitoring
    workerDock = raw["workerDock"].flatMap(WorkerDockPresence.init)
    tasks = raw.entries("tasks", BackgroundTask.init)
    settledTasks = raw.entries("settledTasks", BackgroundTask.init)
    supportsTaskStop = raw["supportsTaskStop"] == true
    supportsStopAll = raw["supportsStopAll"] == nil || raw["supportsStopAll"] == true
    children = raw.entries("children", AgentChildWorkView.init)
    incomplete = raw["incomplete"] == true
    let available = raw["commandDetailsAvailable"]?.arrayValue ?? []
    let commands = children.filter { $0.kind == .command }.compactMap(\.invocation)
    let tuples = available.compactMap { value in
      value.objectValue?.count == 3 ? ChildInvocation(value) : nil
    }
    commandDetailsAvailable =
      available.count <= children.count && tuples.count == available.count
      ? Set(commands).intersection(tuples) : []
  }

  /// Child views have authority over older projections of the same provider task.
  public func canStop(taskId: String) -> Bool {
    guard supportsTaskStop, !taskId.isEmpty else { return false }
    let matching = children.filter { $0.providerId == taskId }
    if !matching.isEmpty {
      return matching.count == 1 && matching[0].membership == .live && matching[0].stoppable
        && !tasks.contains { $0.id == taskId && !$0.stoppable }
    }
    return tasks.first { $0.id == taskId }?.stoppable == true
  }
}

public struct SubagentEntry: Identifiable, Sendable, Equatable {
  public enum State: String, Sendable { case working, idle, completed, failed, stopped, unverifiable }
  public let id: String
  public let label: String
  public let state: State
  public let tokens: Int?
  public let startedAt: Double?
  public let settledAt: Double?
  public let earlierRunsMs: Double?
  public let agentType: String?
  public let model: String?
  public let effort: String?
  public let operation: AgentOperation?
  public let lastMessage: String?
  public let groupId: String?
  public let parentId: String?
  public let run: String?
  public let outcomeBasis: String?
  public let background: Bool

  public init?(_ raw: JSONValue) {
    guard let id = raw.nonemptyString("id"), let label = raw["label"]?.stringValue,
      let state = raw["state"]?.stringValue.flatMap(State.init)
    else { return nil }
    self.id = id
    self.label = label
    self.state = state
    tokens = raw["tokens"]?.intValue
    startedAt = raw["startedAt"]?.doubleValue
    settledAt = raw["settledAt"]?.doubleValue
    earlierRunsMs = raw["earlierRunsMs"]?.doubleValue
    agentType = raw.agentIdentifier(
      preferring: ["agentType", "agent", "agentKind", "provider", "harness", "backend"])
    model = raw.nonemptyString("model")
    effort = raw.nonemptyString("effort")
    operation = raw["operation"].flatMap(AgentOperation.init)
    lastMessage = raw.nonemptyString("lastMessage")
    groupId = raw.nonemptyString("groupId")
    parentId = raw.nonemptyString("parentId")
    run = raw.nonemptyString("run")
    outcomeBasis = raw.nonemptyString("outcomeBasis")
    background = raw["background"] == true
  }
}

public struct SubagentRosterEntry: Sendable, Equatable {
  public let itemId: String
  public let sequence: Int
  public let sequenceIndex: Int?
  public let revision: Int
  public let entry: SubagentEntry

  public init?(_ raw: JSONValue) {
    guard let itemId = raw.nonemptyString("itemId"), let sequence = raw["sequence"]?.intValue,
      let revision = raw["revision"]?.intValue, let entry = raw["entry"].flatMap(SubagentEntry.init)
    else { return nil }
    self.itemId = itemId
    self.sequence = sequence
    sequenceIndex = raw["sequenceIndex"]?.intValue
    self.revision = revision
    self.entry = entry
  }
}
