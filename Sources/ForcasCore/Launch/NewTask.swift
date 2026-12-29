import Foundation
import OrcaProtocol

/// An Orca that something can be made on. A server that is only an SSH target of one is not among them.
public struct LaunchHost: Identifiable, Equatable, Sendable {
  /// The workspace source.
  public let id: String
  public let title: String
  public let isLocal: Bool
  public let availability: HostAvailability
  /// The repositories of the project that was asked about. Nearly always one.
  public let repositories: [String]

  /// Why it can't be picked, or else what it is.
  public var note: String { availability.note ?? (isLocal ? "This Mac" : "Orca") }
}

extension WorkspaceSource {
  func launchHost(needing features: [OrcaHostCapabilities.Feature] = [], repositories: [String] = [])
    -> LaunchHost
  {
    LaunchHost(
      id: id, title: isLocal ? "Local" : label, isLocal: isLocal, availability: availability(for: features),
      repositories: repositories)
  }
}

/// An Agent on one host. One that can't start stays in the list and is dimmed.
public struct LaunchAgent: Identifiable, Equatable, Sendable {
  public let id: String
  /// It is installed there.
  public let runsInTerminal: Bool
  /// Nil when Orca has no chat for it.
  public let chat: OrcaAgentChoices.Choice?

  public func canStart(in surface: AgentSurface) -> Bool {
    switch surface {
    case .chat: chat?.isAvailable == true
    case .terminal: runsInTerminal
    }
  }

  /// How it can open, or why it can't.
  public var note: String {
    let ways = [canStart(in: .chat) ? "Chat" : nil, canStart(in: .terminal) ? "TUI" : nil]
    let text = ways.compactMap(\.self).joined(separator: " · ")
    return text.isEmpty ? chat?.note ?? "Unavailable" : text
  }
}

public struct LaunchAgents: Equatable, Sendable {
  /// In the host's own order, then those that only run in a terminal.
  public let rows: [LaunchAgent]
  public let defaultAgent: String?
  let defaultUnavailable: Bool

  init(chats: OrcaAgentChoices?, installed: [String]) {
    let known = Set(installed)
    var rows = (chats?.choices ?? []).map {
      LaunchAgent(id: $0.id, runsInTerminal: known.contains($0.id), chat: $0)
    }
    var seen = Set(rows.map(\.id))
    for agent in installed where !agent.isEmpty && seen.insert(agent).inserted {
      rows.append(LaunchAgent(id: agent, runsInTerminal: true, chat: nil))
    }
    self.rows = rows
    defaultAgent = chats?.defaultAgent
    defaultUnavailable = chats?.defaultUnavailable == true
  }
}

/// Something to start, and where.
public struct NewTask: Equatable, Sendable {
  public enum Place: Equatable, Sendable {
    /// A worktree, or a Bot for its folder.
    case existing(CompanionTarget)
    /// A worktree that is made for it on the host `source`.
    case newWorktree(source: String, NewOrcaWorktree)
  }

  public enum Tool: Equatable, Sendable {
    case terminal
    case agent(String, AgentSurface, OrcaChatSelection?)
  }

  public var place: Place
  public var tool: Tool

  public init(_ tool: Tool, in place: Place) {
    self.place = place
    self.tool = tool
  }
}

/// What really started. A host can number a branch, leave out a setup, or open a terminal where a chat
/// was asked for.
public struct LaunchReport: Equatable, Sendable {
  /// The new session's row, or its worktree's or Bot's while the host has not listed it yet.
  public let target: CompanionTarget
  /// The branch of a new worktree as it really is.
  public let branch: OrcaBranch?
  /// What the person should know, in the host's own words.
  public let notes: [String]
}

extension CompanionStore {
  // MARK: - What a form offers

  /// Every Orca this Mac knows, also one that is away or has to be paired again.
  public func launchHosts(for features: [OrcaHostCapabilities.Feature] = []) -> [LaunchHost] {
    directory.sources.map { $0.launchHost(needing: features) }
  }

  /// Where something new goes until somebody picks another host. The one in use comes first.
  func preferredHost(among hosts: [LaunchHost]) -> LaunchHost? {
    let usable = hosts.filter(\.availability.isUsable)
    return usable.first { $0.id == source?.id } ?? usable.first ?? hosts.first
  }

  /// Those that have the project, for a new worktree in it.
  public func projectHosts(for target: CompanionTarget) -> [LaunchHost] {
    guard case .project(let source, let id) = target else { return [] }
    return projectHosts[.init(source: source, project: id)] ?? []
  }

  /// Another one after every reconnect. Nil while the host is away.
  func connection(of id: String) -> UUID? {
    source(id).flatMap { $0.isReachable ? $0.session.connectionID : nil }
  }

  func repository(of key: OrcaWorkspace.Key, on id: String) -> String? {
    source(id)?.session.navigation.catalog?.workspaces.first { $0.id == key }?.repoId
  }

  /// - Returns: Nil when the host did not answer, or is another one by now.
  private func read<Value: Sendable>(
    on id: String,
    _ body: @MainActor (any OrcaUnaryRpcTransport, OrcaHostCapabilities) async throws -> Value?
  ) async -> Value? {
    guard let item = source(id), item.isReachable, let client = item.session.transport else { return nil }
    let epoch = item.session.connectionID
    guard let capabilities = try? await item.session.connection.readCapabilities(),
      let value = try? await body(client, capabilities), epoch == item.session.connectionID,
      !Task.isCancelled
    else { return nil }
    return value
  }

  /// - Parameter repository: Agents can differ between repositories on Windows. Nil asks about the host.
  public func launchAgents(on source: String, repository: String? = nil) async -> LaunchAgents? {
    await read(on: source) { client, capabilities in
      // The host's own check of its Agents can take ten seconds.
      async let raw = try? client.call(method: "bots.agentChoices", timeoutSeconds: 14)
      let installed = try? await WorktreeClient(client, capabilities: capabilities).agents(for: repository)
      let chats = await raw.map(OrcaAgentChoices.init)
      guard chats != nil || installed != nil else { return nil }
      return LaunchAgents(chats: chats, installed: installed ?? [])
    }
  }

  /// The models an Agent can start with. Its `terminalEfforts` are the ones a terminal takes.
  public func launchModels(of agent: String, on source: String, selected: String? = nil) async
    -> OrcaModelCatalog?
  {
    guard let store = self.source(source)?.session else { return nil }
    return await read(on: source) { client, _ in
      try await store.modelService.models(
        of: agent, in: nil, on: client, epoch: store.connectionID, selected: selected)
    }
  }

  /// Whether a start with these choices would use them. Orca drops the others without a word.
  public func takesModel(_ agent: String, in surface: AgentSurface, newWorktree: Bool, on source: String)
    -> Bool
  {
    if surface == .chat {
      guard agent == "opencode2", newWorktree else { return true }
      guard let known = self.source(source)?.session.connection.capabilities else { return false }
      // Hosts without a combined launch create the worktree and chat separately.
      return !known.missing([.agentLaunch, .launchSurface]).isEmpty || known.has(.launchOpenCode2Model)
    }
    guard let known = self.source(source)?.session.connection.capabilities else { return false }
    return TerminalAgentSupport.acceptsModel(agent, newWorktree: newWorktree, capabilities: known)
  }

  public func takesEffort(
    _ agent: String, model: String?, in surface: AgentSurface, newWorktree: Bool, on source: String
  ) -> Bool {
    if surface == .chat {
      guard agent == "opencode2", newWorktree else { return true }
      return model?.contains("#") == false && takesModel(agent, in: surface, newWorktree: true, on: source)
    }
    guard let known = self.source(source)?.session.connection.capabilities else { return false }
    return TerminalAgentSupport.acceptsEffort(
      agent, model: model, newWorktree: newWorktree, capabilities: known)
  }

  public func defaultBase(of repository: String, on source: String) async -> OrcaBranch? {
    await read(on: source) { client, capabilities in
      try await WorktreeClient(client, capabilities: capabilities).defaultBase(of: repository)
    }
  }

  public func bases(of repository: String, on source: String, matching query: String = "") async
    -> OrcaBaseBranches?
  {
    await read(on: source) { client, capabilities in
      try await WorktreeClient(client, capabilities: capabilities).bases(of: repository, matching: query)
    }
  }

  /// What runs after the worktree is made. With `needsChoice` the person has to say run or skip first.
  public func setupPlan(of repository: String, on source: String, base: String?) async -> OrcaSetupPlan? {
    await read(on: source) { client, capabilities in
      try await WorktreeClient(client, capabilities: capabilities).setup(of: repository, base: base)
    }
  }

  // MARK: - Start

  /// Starts something new. A worktree can take minutes, so the window moves to it only while the person
  /// stays where they are.
  /// - Returns: Nil when nothing started, or when nobody knows. `error` then says why.
  @discardableResult
  public func start(_ task: NewTask) async -> LaunchReport? {
    guard !isStarting, !busy, canNavigate else { return nil }
    let place: CompanionTarget =
      switch task.place {
      case .existing(let target): target
      case .newWorktree(let source, _): .host(source)
      }
    guard !refuses(place) else { return nil }
    guard let item = source(place.owner), item.isReachable else {
      error = "Host unavailable"
      return nil
    }
    isStarting = true
    defer { isStarting = false }
    error = nil
    let route = routeID
    do { return try await start(task, on: item, route: route) } catch {
      if route == routeID {
        self.error =
          (error as? AgentLauncher.Problem)?.text ?? Self.words(for: error, else: "Couldn’t start it")
      }
      return nil
    }
  }

  private func start(_ task: NewTask, on item: WorkspaceSource, route: UUID) async throws -> LaunchReport {
    let launcher = try await AgentLauncher.connect(item.session, pause: setupPause)
    switch (task.tool, task.place) {
    case (.terminal, .existing(let target)):
      guard let made = await createTerminal(in: target, reuseInitialShell: false) else {
        throw AgentLauncher.Problem(text: error ?? "Couldn’t start the terminal")
      }
      return LaunchReport(target: made, branch: nil, notes: [])
    case (.terminal, .newWorktree(_, let draft)):
      let made = try await launcher.create(draft)
      let tree = await list(made.id, on: item)
      let report = LaunchReport(target: tree, branch: made.branch, notes: [made.warning].compactMap(\.self))
      guard route == routeID, let shell = await createTerminal(in: tree, reuseInitialShell: true) else {
        return report
      }
      return LaunchReport(target: shell, branch: report.branch, notes: report.notes)
    case (.agent(let agent, let surface, let pick), .existing(let target)):
      let folder = try folder(of: target)
      let started = try await launcher.start(
        AgentLaunchDraft(
          agent: agent, surface: surface, target: .existing(selector: folder.key.selector),
          model: pick?.model, effort: pick?.effort, permission: folder.permission))
      return await show(started, from: target, on: item, route: route)
    case (.agent(let agent, let surface, let pick), .newWorktree(_, let draft)):
      let started = try await launcher.start(
        AgentLaunchDraft(
          agent: agent, surface: surface, target: .new(draft), model: pick?.model, effort: pick?.effort))
      let tree = await list(started.worktree?.id ?? started.result?.worktree, on: item)
      return await show(started, from: tree, on: item, route: route, isNew: true)
    }
  }

  /// The folder behind a row, and how careful an Agent has to be in it.
  private func folder(of target: CompanionTarget) throws -> (
    key: OrcaWorkspace.Key, permission: OrcaPermissionMode?
  ) {
    switch target {
    case .worktree(let source, let key, _):
      guard let row = tree(source, key), row.source.session.navigation.routeIssue(for: key) == nil else {
        break
      }
      return (key, nil)
    case .bot(let source, let id, _):
      guard let store = self.source(source)?.session, let bot = store.bots.first(where: { $0.id == id }),
        let key = bot.folderKey, bot.hostId == "local"
      else { break }
      guard !bot.paused else { throw AgentLauncher.Problem(text: "This Bot is paused") }
      return (key, store.permission(in: key))
    default: break
    }
    throw AgentLauncher.Problem(text: "Workspace unavailable")
  }

  /// Why nothing can start in the folder of a row now.
  func launchIssue(at target: CompanionTarget) -> String? {
    guard source(target.owner)?.isReachable == true else { return "Host unavailable" }
    do {
      _ = try folder(of: target)
      return nil
    } catch { return (error as? AgentLauncher.Problem)?.text ?? "Workspace unavailable" }
  }

  /// What an Agent started here may do without asking. Nil follows the host's own default, like the Bot.
  /// - Returns: `.own` where a terminal has no such mode. The Agent then follows its own settings, and the
  ///   form has to say so.
  public func permission(of agent: String, in surface: AgentSurface, at target: CompanionTarget)
    -> OrcaPermissionMode?
  {
    guard let wanted = (try? folder(of: target))?.permission else { return nil }
    return surface == .terminal ? TerminalAgentSupport.permission(wanted, for: agent) : wanted
  }

  // MARK: - Show

  /// Lists a new worktree. Orca's own list can be a moment behind its answer.
  func list(_ id: String?, host: String = "local", on item: WorkspaceSource) async -> CompanionTarget {
    guard let id else { return .host(item.id) }
    let key = OrcaWorkspace.Key(host: host, worktree: id)
    for delay in Self.looks {
      if delay > .zero { try? await Task.sleep(for: delay) }
      await item.session.reloadWorkspaces()
      if item.session.navigation.catalog?.workspaces.contains(where: { $0.id == key }) == true { break }
    }
    rebuild()
    return .worktree(source: item.id, key: key, tab: nil)
  }

  /// When to look for something that was just started.
  private static let looks: [Duration] = [.zero, .milliseconds(300), .milliseconds(900)]

  private func show(
    _ started: AgentLauncher.Started, from place: CompanionTarget, on item: WorkspaceSource, route: UUID,
    isNew: Bool = false
  ) async -> LaunchReport {
    var row: CompanionTarget?
    switch started.result?.outcome {
    case .chat(let session): row = await listed(chat: session, at: place, on: item)
    case .terminal(let handle, _): row = await listed(terminal: handle, at: place, on: item)
    case nil: break
    }
    var branch = started.worktree?.branch
    if isNew, branch == nil, case .worktree(let id, let key, _) = place {
      branch = tree(id, key)?.baseBranch
    }
    let notes = [
      started.problem, started.worktree?.warning, started.result?.warning, started.result?.fallback
    ]
    let report = LaunchReport(target: row ?? place, branch: branch, notes: notes.compactMap(\.self))
    guard route == routeID, !files.dirty, !files.saving else { return report }
    await select(report.target, sidebar: false)
    let store = item.session
    if let pick = started.pick, let session = row?.session, store.activeSessionId == session {
      store.activeDraft.models.choice = pick
      await store.loadModels(for: store.activeDraft)
    }
    return report
  }

  private func listed(chat session: String, at place: CompanionTarget, on item: WorkspaceSource) async
    -> CompanionTarget?
  {
    let store = item.session
    for delay in Self.looks {
      if delay > .zero { try? await Task.sleep(for: delay) }
      switch place {
      case .worktree(let id, let key, _):
        guard let row = tree(id, key) else { continue }
        _ = await store.loadProjectTabs(row.workspace, replacing: true)
        guard store.outline.tabs[key]?.contains(where: { $0.id == .chat(session) }) == true else { continue }
        rebuild()
        return .worktree(source: id, key: key, tab: .chat(session))
      case .bot(let id, let bot, _):
        guard let owner = store.bots.first(where: { $0.id == bot }),
          let rows = await store.loadBotChats(owner, replacing: true),
          rows.contains(where: { $0.sessionID == session })
        else { continue }
        rebuild()
        return .bot(source: id, bot: bot, chat: session)
      default: return nil
      }
    }
    return nil
  }

  private func listed(terminal handle: String, at place: CompanionTarget, on item: WorkspaceSource) async
    -> CompanionTarget?
  {
    for delay in Self.looks {
      if delay > .zero { try? await Task.sleep(for: delay) }
      guard let client = item.session.transport else { return nil }
      guard let terminal = try? await CompanionRPC(client).terminals(handle: handle).first else { continue }
      return await install(terminal, on: item)
    }
    return nil
  }
}
