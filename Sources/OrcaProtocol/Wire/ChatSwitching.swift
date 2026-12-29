import Foundation

/// An Agent's name as Orca writes it.
public enum OrcaAgentName {
  private static let names = [
    "claude-agent-teams": "Claude Agent Teams", "codebuddy": "CodeBuddy", "openclaude": "OpenClaude",
    "dsh": "DeepSeek Harness", "zcode": "ZCode", "autohand": "Autohand Code", "opencode": "OpenCode",
    "opencode2": "OpenCode 2", "mimo-code": "MiMo Code", "minimax-code": "MiniMax Code", "omp": "OMP",
    "qoder": "Qoder CLI", "qoder-cn": "Qoder CLI China", "kilo": "Kilocode", "crush": "Charm",
    "aug": "Auggie", "mistral-vibe": "Mistral Vibe", "qwen-code": "Qwen Code", "rovo": "Rovo Dev",
    "openclaw": "OpenClaw", "copilot": "GitHub Copilot"
  ]

  public static func label(_ id: String) -> String {
    names[id] ?? id.split(separator: "-").map(\.capitalized).joined(separator: " ")
  }
}

/// The Agent a chat's next message goes to. The host keeps it, so every client shows the same.
public struct OrcaStagedPick: Sendable, Equatable {
  public enum Source: String, Sendable { case composer, settings, cli }

  public let target: OrcaChatTarget
  public let modelLabel: String?
  public let source: Source?

  /// Settings and the command line outrank even the Agent a message names. To stay on the current Agent,
  /// clear this pick before sending.
  public var outranksSends: Bool { source == .settings || source == .cli }

  public init(target: OrcaChatTarget, modelLabel: String? = nil, source: Source? = nil) {
    self.target = target
    self.modelLabel = modelLabel
    self.source = source
  }

  public init?(_ raw: JSONValue?) {
    guard let raw, let agent = raw.nonemptyString("agent") else { return nil }
    let options = raw["options"]
    target = OrcaChatTarget(
      agent: agent,
      selection: options?.nonemptyString("model").map {
        OrcaChatSelection(model: $0, effort: options?.nonemptyString("effort"))
      })
    modelLabel = raw.nonemptyString("modelLabel")
    source = raw["changedBy"]?["via"]?.stringValue.flatMap(Source.init)
  }
}

/// Agents a host can run chats with, in the host's own order.
public struct OrcaAgentChoices: Sendable, Equatable {
  public struct Choice: Identifiable, Sendable, Equatable {
    public let id: String
    /// Orca's reason, such as `not-installed`. Nil when a chat can start.
    public let reason: String?
    public var isAvailable: Bool { reason == nil }

    public init(id: String, reason: String?) {
      self.id = id
      self.reason = reason
    }

    /// The words at the end of a dimmed row.
    public var note: String? {
      switch reason {
      case nil: nil
      case "not-installed", "not-on-host": "Not installed"
      case "too-old": "Update needed"
      case "off": "Turned off"
      case "sign-in", "signed-out": "Sign in"
      case "windows", "wsl", "ssh", "subfolder": "Not on this host"
      default: "Unavailable"
      }
    }
  }

  public let choices: [Choice]
  public let defaultAgent: String?
  /// A Bot uses Claude when neither the host nor the form names a default. Some
  /// hosts list refused defaults only in the top-level unavailable table.
  public let defaultUnavailable: Bool
  /// An older host starts every chat of a Bot with that Bot's own Agent.
  public let canChoose: Bool

  public init(_ raw: JSONValue) {
    defaultAgent = raw.nonemptyString("defaultAgent")
    let refused = raw["unavailable"]?.objectValue ?? [:]
    let rows = raw["newChatAgents"]?.arrayValue
    canChoose = rows != nil
    let listed: [(id: String, reason: String?)] =
      rows?.compactMap { row in
        row.nonemptyString("agent").map { ($0, row.nonemptyString("unavailable")) }
      } ?? (raw["agents"]?.stringArrayValue ?? []).map { ($0, nil) }
    var reasons = refused.mapValues { $0.stringValue ?? "check-failed" }
    for row in listed {
      if let reason = row.reason { reasons[row.id] = reason }
    }
    defaultUnavailable = reasons[defaultAgent ?? "claude"] != nil
    var seen = Set<String>()
    choices = listed.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }.map {
      Choice(id: $0.id, reason: reasons[$0.id])
    }
  }

  public func choice(_ agent: String?) -> Choice? { choices.first { $0.id == agent } }
}

/// Why a host would not move a chat to another Agent.
public enum OrcaSwitchRefusal: Error, Equatable, Sendable {
  /// The Agent can't run chats on this host.
  case pickUnavailable(String?)
  /// The switch would drop this chat's approvals.
  case dropsApprovals(String?)
  /// The host turned switching off.
  case hostDisabled
  /// The chat is gone.
  case missing
  /// A Worker's task or a background task still runs. The message waits in the queue.
  case unfinishedWork

  /// - Parameter message: The host's own sentence, for refusals that need one.
  public init?(reason: String?, message: String? = nil) {
    switch reason {
    case "pickUnavailable": self = .pickUnavailable(message?.nonEmpty)
    case "pickDropsApprovals": self = .dropsApprovals(message?.nonEmpty)
    case "hostDisabled": self = .hostDisabled
    case "recordMissing": self = .missing
    case "workerTaskOpen", "backgroundTasksRunning": self = .unfinishedWork
    default: return nil
    }
  }

  /// Reads `ok: false` with a refusal, as a chat operation answers.
  public init?(_ reply: JSONValue) {
    guard reply["ok"]?.boolValue == false, let refusal = reply["refusal"] ?? reply["error"] else {
      return nil
    }
    self.init(
      reason: refusal["details"]?["reason"]?.stringValue ?? refusal["data"]?["reason"]?.stringValue,
      message: refusal["message"]?.stringValue)
  }

  public init?(_ error: any Error) {
    guard let rpc = error as? OrcaRpcError else { return nil }
    self.init(reason: rpc.refusal?.reason, message: rpc.hostMessage)
  }

  /// What to tell the person.
  public var text: String {
    switch self {
    case .pickUnavailable(let message): message ?? "This Agent isn’t available on this host."
    case .dropsApprovals(let message): message ?? "Switching would drop this chat’s approvals."
    case .hostDisabled: "This host doesn’t allow switching Agents."
    case .missing: "This chat is no longer on this host."
    case .unfinishedWork: "Starts after this task"
    }
  }
}

/// A chat moved to another Agent or model. The host writes one row about it.
public struct OrcaChatSwitch: Equatable, Sendable {
  public let fromAgent: String
  public let toAgent: String
  public let fromModel: String?
  public let toModel: String?
  public let source: OrcaStagedPick.Source?

  public var changesAgent: Bool { fromAgent != toAgent }

  /// `Switched from Codex to Claude`, or the two models when the Agent stays.
  public var title: String {
    if changesAgent {
      return "Switched from \(OrcaAgentName.label(fromAgent)) to \(OrcaAgentName.label(toAgent))"
    }
    switch (fromModel, toModel) {
    case (let from?, let to?): return "Switched from \(from) to \(to)"
    case (nil, let to?): return "Switched to \(to)"
    default: return "Switched model"
    }
  }

  init?(_ body: JSONValue) {
    guard ["harness-switched", "model-switched"].contains(body["presentation"]?.stringValue),
      let row = body["harnessSwitch"], let from = row.nonemptyString("fromAgent"),
      let to = row.nonemptyString("toAgent")
    else { return nil }
    fromAgent = from
    toAgent = to
    fromModel = row.nonemptyString("fromModelLabel") ?? row.nonemptyString("fromModel")
    toModel = row.nonemptyString("toModelLabel") ?? row.nonemptyString("toModel")
    source = row["changedBy"]?["via"]?.stringValue.flatMap(OrcaStagedPick.Source.init)
  }
}
