import Foundation
import OrcaProtocol

extension CompanionStore {
  /// What a new worktree can start from, the repository's own default first.
  public func baseBranches(for target: CompanionTarget) async -> [OrcaBranch] {
    guard case .worktree(let id, let key, _) = target, let repository = tree(id, key)?.workspace.repoId
    else { return [] }
    async let page = bases(of: repository, on: id)
    let first = await defaultBase(of: repository, on: id)
    let refs = await page?.refs ?? []
    return [first].compactMap(\.self) + refs.filter { $0 != first }
  }

  public func launch(in target: CompanionTarget, agent: String?, branch: String? = nil, base: String = "")
    async -> Bool
  {
    let destination: CompanionTarget
    if let branch {
      guard let created = await newWorktree(from: target, name: branch, base: base, agent: agent),
        !Task.isCancelled,
        selection == created
      else { return false }
      destination = created
    } else {
      destination = target
    }
    if let agent { return await newChat(in: destination, agent: agent) }
    await createTerminal(in: destination, reuseInitialShell: branch != nil)
    return selection?.isTerminal == true && error == nil
  }

  public func availableAgents(for target: CompanionTarget? = nil, creatingBot: Bool = false) async -> [String]
  {
    let owner: WorkspaceSource?
    switch target {
    case .bot(let id, _, _), .project(let id, _), .worktree(let id, _, _): owner = source(id)
    default: owner = source ?? directory.sources.first
    }
    guard let client = owner?.session.transport,
      let inventory = try? await client.call(method: "bots.agentChoices", timeoutSeconds: 14)
    else { return [] }
    let rows =
      (creatingBot ? nil : inventory["newChatAgents"]?.arrayValue?.compactMap { $0["agent"]?.stringValue })
      ?? inventory["agents"]?.stringArrayValue ?? []
    let rejected = inventory["unavailable"]?.objectValue ?? [:]
    var seen = Set<String>()
    return rows.filter { !$0.isEmpty && rejected[$0] == nil && seen.insert($0).inserted }
  }

  @discardableResult
  public func createBot(_ name: String, agent: String? = nil, sourceID: String? = nil) async -> Bool {
    await createBot(NewOrcaBot(name: name, agent: agent), sourceID: sourceID) != nil
  }

  /// The Bot starts its first turn by itself, so nothing is sent to it.
  /// - Returns: The Bot as its host made it. A taken name gets another one.
  public func createBot(_ draft: NewOrcaBot, sourceID: String? = nil) async -> OrcaBot? {
    var draft = draft
    draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !draft.name.isEmpty, !busy, canNavigate else { return nil }
    guard let owner = owner(sourceID), owner.isReachable, let client = owner.session.transport else {
      error = "Host unavailable"
      return nil
    }
    guard owner.session.roster.botsEnabled else {
      error = "Bots are turned off on this host"
      return nil
    }
    busy = true
    defer { busy = false }
    let route = routeID
    error = nil
    do {
      let rpc = CompanionRPC(client)
      // Without a name for it, Orca takes Claude and not the host's default.
      if draft.agent == nil { draft.agent = try? await rpc.agentChoices().defaultAgent }
      let bot = try await rpc.createBot(draft)
      await owner.session.refreshBots()
      rebuild()
      if route == routeID, owner.session.bots.contains(where: { $0.id == bot.id }) {
        await select(.bot(source: owner.id, bot: bot.id, chat: nil))
      }
      if let wanted = draft.permission, wanted != .own, bot.permission != wanted {
        self.error = "This host can’t limit Bots yet. This one follows the host’s default permission."
      }
      return bot
    } catch {
      let problem = error as? OrcaRpcError
      if problem?.leavesOutcomeUnknown == true {
        self.error = "The host may have made this Bot. Look in the sidebar before you try again."
      } else if problem?.code == "method_not_found" {
        self.error = "Update Orca on this host to create Bots"
      } else {
        self.error = Self.words(for: error, else: "Couldn’t create the bot")
      }
      return nil
    }
  }

  @discardableResult
  public func addProject(path: String, sourceID: String? = nil) async -> Bool {
    guard !busy, canNavigate else { return false }
    guard let owner = owner(sourceID), owner.isReachable else {
      error = "Host unavailable"
      return false
    }
    busy = true
    defer { busy = false }
    let route = routeID
    error = nil
    do {
      let added = try await add(path, on: owner)
      await reveal(added.id, on: owner, ifStill: route)
      return true
    } catch {
      self.error = Self.words(for: error, else: "Couldn’t add the project")
      return false
    }
  }

  private func owner(_ sourceID: String?) -> WorkspaceSource? {
    if let sourceID { return source(sourceID) }
    return source ?? directory.sources.first
  }

  public func newWorktree(
    from target: CompanionTarget, name: String, base: String, agent: String? = nil
  ) async -> CompanionTarget? {
    let branch = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !busy, canNavigate, !branch.isEmpty, !refuses(target),
      case .worktree(let id, let key, _) = target, let row = tree(id, key)
    else { return nil }
    busy = true
    defer { busy = false }
    error = nil
    do {
      let launcher = try await AgentLauncher.connect(row.source.session, live: false, pause: setupPause)
      let made = try await launcher.create(
        NewOrcaWorktree(
          repository: row.workspace.repoId ?? "", repositoryHost: row.workspace.id.host, name: branch,
          base: base.trimmingCharacters(in: .whitespacesAndNewlines), agent: agent))
      let next = await list(made.id, host: key.host, on: row.source)
      guard case .worktree(_, let created, _) = next, tree(id, created) != nil else {
        self.error = "Worktree created. Refresh to open it"
        return nil
      }
      await select(next)
      return next
    } catch {
      self.error =
        (error as? AgentLauncher.Problem)?.text
        ?? Self.words(for: error, else: "Couldn’t create the worktree")
      return nil
    }
  }

  @discardableResult
  public func newChat(in target: CompanionTarget, agent: String? = nil) async -> Bool {
    guard !busy, canNavigate, !refuses(target) else { return false }
    busy = true
    defer { busy = false }
    sidebarAction()
    let request = UUID()
    routeID = request
    error = nil
    let item: WorkspaceSource
    let store: ForcasStore
    switch target {
    case .bot(let sourceID, let bot, _):
      guard let source = source(sourceID), let owner = source.session.bots.first(where: { $0.id == bot }),
        directory.activate(source), source.session.focusBot(owner)
      else { return false }
      item = source
      store = item.session
      store.outline.reveal(.bot(bot))
    case .worktree(let sourceID, let key, _):
      guard let row = tree(sourceID, key), directory.activate(row.source),
        row.source.session.focusProject(row.project, worktree: row.workspace)
      else { return false }
      item = row.source
      store = row.source.session
      store.outline.reveal(.worktree(key))
    default: return false
    }
    store.cancelCreation()
    terminalSelection = nil
    previewReturn = nil
    files.unbind()
    mode = target.mode
    selection = target
    if target.mode == .bots && agent == nil {
      await store.startNewChatForSelectedBot()
    } else {
      store.beginChatCreation()
      guard let form = store.creation else {
        error = store.workspaceRestriction ?? "Chat creation unavailable"
        return false
      }
      await store.loadAgents(for: form)
      guard request == routeID, !Task.isCancelled else { return false }
      if let agent, form.agent != agent {
        guard form.agents.contains(agent) else {
          error = "Agent unavailable"
          store.cancelCreation()
          return false
        }
        await store.selectAgent(agent, for: form)
      }
      if form.ready { await store.createChat(form) }
      if store.creation === form {
        error = form.error ?? "Couldn’t create a chat"
        store.cancelCreation()
        return false
      }
    }
    guard request == routeID, !Task.isCancelled else { return false }
    guard let chat = store.activeSessionId else {
      error = store.lastErrorMessage ?? "Couldn’t create a chat"
      return false
    }
    switch target {
    case .bot(_, let bot, _): selection = .bot(source: item.id, bot: bot, chat: chat)
    case .worktree(_, let key, _): selection = .worktree(source: item.id, key: key, tab: .chat(chat))
    default: return false
    }
    previous[mode] = selection
    rebuild()
    if let group { collapsed.remove(group.id) }
    if showingFiles { await bindFiles() }
    return true
  }

  public func openFile(_ path: String) async {
    if drawerBot != nil {
      if let problem = await openLinkedFile(path).problem { error = problem }
      return
    }
    guard canNavigate, !path.hasPrefix("/") else { return }
    let parts = path.components(separatedBy: "/")
    guard parts.allSatisfy(OrcaFileClient.valid) else { return }
    let route = routeID
    if !showingFiles { await toggleFiles() }
    guard route == routeID, showingFiles, !Task.isCancelled else { return }
    await files.select(.init(components: parts, isDirectory: false, canOpen: true))
  }

  public func refreshHosts() async {
    aliases = await Task.detached(priority: .utility) { SSHConfig().read() }.value
    rebuild()
    await refreshTerminals(includeHosts: true)
  }

  public func startSSH(_ alias: String) async {
    guard alias.contains("@"), SSHHost.isSafeAlias(alias), directory.sources.contains(where: \.isLocal) else {
      error = "Invalid SSH host"
      return
    }
    if !directAliases.contains(where: { $0.alias == alias }) { directAliases.append(.init(alias: alias)) }
    rebuild()
    await createTerminal(in: .host("alias:" + alias.lowercased()))
  }
}

public struct QuickDestination: Identifiable, Equatable, Sendable {
  public enum ID: Hashable, Sendable {
    case show(CompanionTarget)
    case start(String)
    case ssh(String)
    case port(UInt16)
  }
  public let id: ID
  public let title: String
  public let detail: String
  public let icon: CompanionIcon
  public var activity: CompanionActivity = .idle
  public var primary: Bool {
    if case .show(let target) = id { return target.mode != .term }
    return false
  }

  public static func search(
    _ query: String, in snapshot: CompanionSnapshot, ports: [PortMapping], hostsOnly: Bool = false,
    allBranches: [CompanionTarget: [CompanionBranch]] = [:]
  ) -> [Self] {
    var entries: [(Int, Self)] = []
    var keys = Set<ID>()
    func append(_ item: Self) {
      guard !keys.contains(item.id), let score = FuzzySearch.score(query, in: item.title + " " + item.detail)
      else { return }
      entries.append((score, item))
      keys.insert(item.id)
    }
    if !hostsOnly {
      for group in snapshot.bots + snapshot.projects + snapshot.terminals {
        if group.id.mode != .term {
          append(
            .init(
              id: .show(group.id), title: group.header.title, detail: group.id.mode.rawValue,
              icon: group.header.icon, activity: group.header.activity))
        }
        for row in group.rows {
          let label = group.id.mode == .bots ? "\(group.header.title) · \(row.title)" : row.title
          append(
            .init(
              id: .show(row.id), title: label, detail: group.header.title,
              icon: group.id.mode == .bots ? group.header.icon : row.icon, activity: row.activity))
        }
        for branch in allBranches[group.id] ?? group.branches {
          let context = group.header.title + " · " + branch.title
          append(.init(id: .show(branch.id), title: context, detail: branch.host, icon: .asset("repo")))
          for row in branch.rows {
            append(
              .init(
                id: .show(row.id), title: context + " · " + row.title, detail: branch.host,
                icon: row.icon, activity: row.activity))
          }
        }
      }
      for port in ports {
        append(
          .init(
            id: .port(port.local), title: "Open \(port.endpoint) ← \(port.target)", detail: "Ports",
            icon: .asset("port-globe")))
      }
    }
    for host in snapshot.hosts {
      let prefix = host.isSSH ? "New SSH Terminal" : "New Terminal"
      let name = host.hostname.flatMap { $0.lowercased() == host.title.lowercased() ? nil : $0 }
      append(
        .init(
          id: .start(host.id), title: hostsOnly ? host.title : "\(prefix) · \(host.title)",
          detail: name ?? (host.isSSH ? "SSH" : host.local ? "Local" : "Orca"), icon: .host(local: host.local)
        ))
    }
    if hostsOnly, query.contains("@"), SSHHost.isSafeAlias(query),
      !snapshot.hosts.contains(where: { $0.title.caseInsensitiveCompare(query) == .orderedSame })
    {
      append(.init(id: .ssh(query), title: query, detail: "SSH", icon: .host(local: false)))
    }
    return entries.sorted { $0.0 > $1.0 }.map(\.1)
  }
}

extension CompanionStore {
  public func quickJump(_ query: String, hostsOnly: Bool = false) -> [QuickDestination] {
    let all =
      hostsOnly
      ? [:] : Dictionary(uniqueKeysWithValues: snapshot.projects.map { ($0.id, worktrees(for: $0.id)) })
    return QuickDestination.search(
      query, in: snapshot, ports: forwards.active, hostsOnly: hostsOnly, allBranches: all)
  }
}
