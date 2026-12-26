import Foundation
import Observation
import OrcaProtocol

/// What the + of a Bot starts in the Bot's own folder besides a chat with the Bot: another Agent, or a terminal.
@MainActor
@Observable
public final class BotLaunch {
  public let bot: CompanionTarget
  /// Lists the Agents. The model is left to the host, because the menu has no place to show it.
  public let pick: AgentPick
  public private(set) var isStarting = false
  /// Why the last start failed.
  public private(set) var problem: String?
  private let store: CompanionStore

  public init(_ bot: CompanionTarget, in store: CompanionStore) {
    self.bot = bot
    self.store = store
    pick = AgentPick(store, for: .launch)
    pick.place = { .init(host: bot.owner) }
  }

  public var host: LaunchHost? { store.launchHosts().first { $0.id == bot.owner } }

  /// Why nothing can start in the folder.
  public var issue: String? { store.launchIssue(at: bot) }

  /// A chat with the Bot itself needs nothing but its host.
  public var canChat: Bool { !isStarting && !store.busy && !store.isOffline(bot) }

  /// - Parameter agent: Nil asks about a terminal.
  public func canStart(_ agent: LaunchAgent?) -> Bool {
    issue == nil && !isStarting && !store.isStarting && !store.busy && (agent.map(pick.canStart) ?? true)
  }

  /// A chat, where Orca has one for the Agent.
  private func surface(of agent: LaunchAgent) -> AgentSurface {
    agent.canStart(in: .chat) ? .chat : .terminal
  }

  /// What has to be known before it starts. Nil for a chat, which is as careful as the Bot.
  public func note(of agent: LaunchAgent) -> String? {
    guard surface(of: agent) == .terminal, agent.canStart(in: .terminal) else {
      return pick.canStart(agent) ? nil : agent.note
    }
    let isOwn = store.permission(of: agent.id, in: .terminal, at: bot) == .own
    return isOwn ? "TUI · Own permissions" : "TUI"
  }

  /// Whether the chosen Agent, mode, model, and effort can start in this Bot's folder.
  public var canStartAgent: Bool {
    guard issue == nil, !isStarting, !store.isStarting, !store.busy,
      let agent = pick.agent, pick.offers(pick.surface)
    else { return false }
    return pick.agents?.first(where: { $0.id == agent }).map(pick.canStart) ?? true
  }

  /// Shown when the selected Agent opens in a terminal that uses its own permission settings.
  public var permissionNote: String? {
    guard pick.surface == .terminal, let agent = pick.agent,
      store.permission(of: agent, in: .terminal, at: bot) == .own
    else { return nil }
    return "TUI · Own permissions"
  }

  /// Starts the selected Agent in this Bot's folder with the chosen mode, model, and effort.
  @discardableResult
  public func startAgent() async -> LaunchReport? {
    guard canStartAgent, let agent = pick.agent else { return nil }
    let use = pick.use
    isStarting = true
    problem = nil
    defer { isStarting = false }
    let tool = NewTask.Tool.agent(agent, pick.surface, pick.selection)
    let report = await store.start(NewTask(tool, in: .existing(bot)))
    if let report {
      if let use { store.launches.record(use) }
      return report
    }
    problem = store.error ?? "Couldn’t start it"
    return nil
  }

  /// - Parameter agent: Nil opens a terminal.
  @discardableResult
  public func start(_ agent: LaunchAgent?) async -> LaunchReport? {
    guard canStart(agent) else { return nil }
    isStarting = true
    problem = nil
    defer { isStarting = false }
    let tool = agent.map { NewTask.Tool.agent($0.id, surface(of: $0), nil) } ?? .terminal
    let report = await store.start(NewTask(tool, in: .existing(bot)))
    if report == nil { problem = store.error ?? "Couldn’t start it" }
    return report
  }
}
