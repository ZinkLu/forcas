import Foundation

/// How much an Agent may do without asking.
public enum OrcaPermissionMode: String, Sendable, CaseIterable {
  /// The Agent's own configuration decides. Orca adds nothing.
  case own
  case ask
  case acceptEdits = "accept-edits"
  case auto
  case fullAccess = "full-access"

  /// Orca's own words.
  public var label: String {
    switch self {
    case .own: "Agent’s own"
    case .ask: "Ask for approval"
    case .acceptEdits: "Accept edits"
    case .auto: "Approve for me"
    case .fullAccess: "Full access"
    }
  }
}

/// What each Agent's chats can be limited to. Orca has no call that says so, and asks for everything when it
/// gets a mode the Agent lacks.
public enum ChatAgentSupport {
  private static let edits: Set<String> = [
    "claude", "antigravity", "qwen-code", "devin", "codebuddy", "hermes", "zcode"
  ]
  private static let reviews: Set<String> = [
    "claude", "codex", "copilot", "kimi", "goose", "droid", "antigravity", "qwen-code", "devin", "codebuddy",
    "muse", "minimax-code"
  ]
  /// These never ask, so there is nothing to choose.
  private static let unlimited: Set<String> = ["pi", "aug"]

  public static func permissions(of agent: String) -> [OrcaPermissionMode] {
    guard !unlimited.contains(agent) else { return [] }
    return [.ask] + (edits.contains(agent) ? [.acceptEdits] : [])
      + (reviews.contains(agent) ? [.auto] : []) + [.fullAccess]
  }
}

/// What each Agent accepts when Orca starts it in a terminal. Orca has no call that says so, and drops a
/// value it can't use without a word, so the form has to know first.
public enum TerminalAgentSupport {
  private static let both: Set<String> = [
    "claude", "codex", "cursor", "grok", "antigravity", "copilot", "codebuddy", "omp", "muse", "pi",
    "opencode"
  ]

  /// - Parameter newWorktree: The launch also creates its worktree.
  public static func acceptsModel(
    _ agent: String, newWorktree: Bool = false, capabilities: OrcaHostCapabilities
  ) -> Bool {
    switch agent {
    case "gemini": true
    case "pi": capabilities.has(.launchPiModel)
    case "opencode": !newWorktree
    default: both.contains(agent)
    }
  }

  /// - Parameter model: An Antigravity model named `…-high` already holds its effort.
  public static func acceptsEffort(
    _ agent: String, model: String?, newWorktree: Bool = false, capabilities: OrcaHostCapabilities
  ) -> Bool {
    guard agent != "gemini", acceptsModel(agent, newWorktree: newWorktree, capabilities: capabilities) else {
      return false
    }
    return agent != "antigravity"
      || !["-low", "-medium", "-high", "-xhigh"].contains { model?.hasSuffix($0) == true }
  }

  private static let asks: Set<String> = ["claude", "claude-agent-teams", "codex", "grok"]
  private static let edits: Set<String> = ["claude", "claude-agent-teams"]
  private static let reviews: Set<String> = [
    "claude", "claude-agent-teams", "codex", "cursor", "antigravity"
  ]
  private static let runsFree: Set<String> = [
    "claude", "claude-agent-teams", "openclaude", "codex", "codebuddy", "qoder", "qoder-cn", "gemini",
    "antigravity", "aider", "amp", "kiro", "crush", "autohand", "cline", "command-code", "continue", "cursor",
    "kimi", "muse", "zcode", "mistral-vibe", "qwen-code", "rovo", "hermes", "copilot", "grok", "devin",
    "ante",
    "trae", "droid", "goose", "dsh"
  ]

  /// The mode to send for a wanted one. An Agent without it would start with the host's default, which is
  /// full access on a new Orca. `own` leaves the Agent to its own configuration instead.
  public static func permission(_ wanted: OrcaPermissionMode, for agent: String) -> OrcaPermissionMode {
    let supported =
      switch wanted {
      case .own: true
      case .ask: asks.contains(agent)
      case .acceptEdits: edits.contains(agent)
      case .auto: reviews.contains(agent)
      case .fullAccess: runsFree.contains(agent)
      }
    return supported ? wanted : .own
  }
}

public enum AgentSurface: String, Codable, Sendable { case chat, terminal }

/// One Agent to start.
public struct AgentLaunchDraft: Equatable, Sendable {
  public enum Target: Equatable, Sendable {
    /// A worktree or a Bot's folder, as `OrcaWorkspace.Key.selector` writes it.
    case existing(selector: String)
    case new(NewOrcaWorktree)
  }

  public var agent: String
  public var surface: AgentSurface
  public var target: Target
  public var model: String?
  public var effort: String?
  /// The mode this Agent must run in. Always set it in a Bot's folder: Orca uses the host's default there,
  /// not the Bot's.
  public var permission: OrcaPermissionMode?
  /// Keep it for a repeat. A new one would start a second Agent.
  public let operation: String

  public init(
    agent: String, surface: AgentSurface, target: Target, model: String? = nil, effort: String? = nil,
    permission: OrcaPermissionMode? = nil, operation: String = CanonicalFingerprint.makeOperationId()
  ) {
    self.agent = agent
    self.surface = surface
    self.target = target
    self.model = model
    self.effort = effort
    self.permission = permission
    self.operation = operation
  }

  var isNew: Bool {
    if case .new = target { return true }
    return false
  }

  /// agent.launch has a separate gate from agentSession.create in an existing workspace.
  func launchOptions(_ capabilities: OrcaHostCapabilities) -> [String: String] {
    var result = options(capabilities)
    if agent == "opencode2", surface == .chat {
      if !capabilities.has(.launchOpenCode2Model) { result["model"] = nil }
      if result["model"]?.contains("#") != false { result["effort"] = nil }
    }
    return result
  }

  /// The options this surface really takes.
  func options(_ capabilities: OrcaHostCapabilities) -> [String: String] {
    var options: [String: String] = [:]
    let inTerminal = surface == .terminal
    if let model = model?.nonEmpty,
      !inTerminal
        || TerminalAgentSupport.acceptsModel(agent, newWorktree: isNew, capabilities: capabilities)
    {
      options["model"] = model
    }
    if let effort = effort?.nonEmpty,
      !inTerminal
        || TerminalAgentSupport.acceptsEffort(
          agent, model: model, newWorktree: isNew, capabilities: capabilities)
    {
      options["effort"] = effort
    }
    if let permission {
      options["permissionMode"] =
        (inTerminal ? TerminalAgentSupport.permission(permission, for: agent) : permission).rawValue
    }
    return options
  }
}

/// Which call starts an Agent on this host.
public enum AgentLaunchRoute: Equatable, Sendable {
  /// `agent.launch`: it can also create the worktree, and answers a repeat with the first result.
  case launch
  /// `terminal.createAgentSession`, for hosts that can't take a surface.
  case hostedTerminal
  /// `agentSession.create`, which every host has.
  case chat
  /// Create the worktree first, then start the Agent in it.
  case worktreeFirst
  /// The host lacks these. Starting anyway would lose the chosen surface or permission without a word.
  case needsUpdate([OrcaHostCapabilities.Feature])

  public static func choose(_ draft: AgentLaunchDraft, capabilities: OrcaHostCapabilities) -> Self {
    var needed: [OrcaHostCapabilities.Feature] = [.agentLaunch, .launchSurface]
    if draft.permission != nil { needed.append(.launchChatOptions) }
    let missing = capabilities.missing(needed)
    if draft.isNew {
      if missing.isEmpty { return .launch }
      let later = AgentLaunchDraft(
        agent: draft.agent, surface: draft.surface, target: .existing(selector: ""),
        permission: draft.permission)
      if case .needsUpdate(let features) = choose(later, capabilities: capabilities) {
        return .needsUpdate(features)
      }
      return .worktreeFirst
    }
    if draft.surface == .chat { return .chat }
    if missing.isEmpty { return .launch }
    return capabilities.has(.hostedTerminalAgents) ? .hostedTerminal : .needsUpdate(missing)
  }
}

/// What the host really started. It can differ from what was asked.
public struct AgentLaunchResult: Equatable, Sendable {
  public enum Outcome: Equatable, Sendable {
    case chat(session: String)
    case terminal(handle: String, pane: String?)
  }

  public let outcome: Outcome
  public let worktree: String?
  /// Something was left out, such as a setup nobody approved.
  public let warning: String?
  /// Why a terminal opened when a chat was asked for. Nil when the request was followed.
  public let fallback: String?

  public init(outcome: Outcome, worktree: String? = nil, warning: String? = nil, fallback: String? = nil) {
    self.outcome = outcome
    self.worktree = worktree
    self.warning = warning
    self.fallback = fallback
  }

  /// Both outcomes have to be read before a client may announce `agent.launch.v2`.
  init?(_ raw: JSONValue) {
    guard let result = raw["outcome"], let handle = result.nonemptyString("handle") else { return nil }
    switch result["kind"]?.stringValue {
    case "structured":
      guard let session = result.nonemptyString("sessionId") else { return nil }
      outcome = .chat(session: session)
    case "terminal": outcome = .terminal(handle: handle, pane: result.nonemptyString("paneKey"))
    default: return nil
    }
    worktree = raw.nonemptyString("worktreeId")
    warning = raw.nonemptyString("warning")
    let receipt = raw["receipt"]
    let moved = receipt?["mode"] == "terminal" && receipt?["preferred"] == "structured"
    fallback = moved ? receipt?.nonemptyString("detail") : nil
  }
}
