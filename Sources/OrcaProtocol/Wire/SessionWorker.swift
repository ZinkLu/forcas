import Foundation

/// Dispatch lifecycle and agent activity are distinct. A resting agent can still own an open dispatch.
public struct SessionWorker: Identifiable, Equatable, Sendable {
  public enum State: String, Sendable { case working, completed, failed, stopped, unverifiable }
  public enum Activity: String, Sendable { case working, blocked, waiting, done, unknown }
  public enum Liveness: String, Sendable { case live, unverifiable, exited }
  public enum Host: String, Sendable { case local, remote }

  public struct BackgroundWait: Equatable, Sendable {
    public let since: Double
    public let commands: [String]
  }

  public var id: String { dispatchId }
  public let dispatchId: String
  public let taskId: String
  public let runId: String
  public let title: String
  public let agent: String?
  public let state: State
  public let activity: Activity?
  public let backgroundWait: BackgroundWait?
  public let pendingQuestion: Bool
  public let liveness: Liveness
  public let host: Host
  public let hostEnvironmentId: String?
  public let worktreeId: String?
  public let address: String?
  public let paneKey: String?
  public let chatSessionId: String?
  public let summary: String?
  public let progressNote: String?
  public let progressUpdatedAt: Double?
  public let startedAt: Double
  public let settledAt: Double?
  public var running: Bool { state == .working || state == .unverifiable }

  public init?(_ raw: JSONValue) {
    guard let dispatch = raw.nonemptyString("dispatchId"), let task = raw.nonemptyString("taskId"),
      let run = raw.nonemptyString("runId"), let title = raw["title"]?.stringValue,
      let state = raw["state"]?.stringValue.flatMap(State.init),
      let liveness = raw["liveness"]?.stringValue.flatMap(Liveness.init),
      let host = raw["host"]?.stringValue.flatMap(Host.init),
      let started = raw["startedAt"]?.doubleValue
    else { return nil }
    dispatchId = dispatch
    taskId = task
    runId = run
    self.title = title
    agent = raw.nonemptyString("agent")
    self.state = state
    activity = raw["activity"]?.stringValue.flatMap(Activity.init)
    if let wait = raw["backgroundWait"], let since = wait["since"]?.doubleValue,
      let commands = wait["commands"]?.stringArrayValue
    {
      backgroundWait = BackgroundWait(since: since, commands: commands)
    } else {
      backgroundWait = nil
    }
    pendingQuestion = raw["pendingQuestion"] == true
    self.liveness = liveness
    self.host = host
    hostEnvironmentId = raw.nonemptyString("hostEnvironmentId")
    worktreeId = raw.nonemptyString("worktreeId")
    address = raw.nonemptyString("address")
    paneKey = raw.nonemptyString("paneKey")
    chatSessionId = raw.nonemptyString("chatSessionId")
    summary = raw.nonemptyString("summary")
    progressNote = raw.nonemptyString("progressNote")
    progressUpdatedAt = raw["progressUpdatedAt"]?.doubleValue
    startedAt = started
    settledAt = raw["settledAt"]?.doubleValue
  }
}

public struct SessionWorkers: Equatable, Sendable {
  public let workers: [SessionWorker]
  public let workerNotices: Bool

  public init?(_ raw: JSONValue) {
    guard raw["workers"]?.arrayValue != nil else { return nil }
    var seen = Set<String>()
    workers = raw.entries("workers", SessionWorker.init).filter { seen.insert($0.id).inserted }
    workerNotices = raw["workerNotices"] == true
  }
}
