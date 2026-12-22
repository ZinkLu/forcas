import Foundation
import OrcaProtocol

extension CompanionStore {
  public func baseBranches(for target: CompanionTarget) async -> [OrcaBranch] {
    guard case .worktree(let id, let key, _) = target,
      let item = tree(id, key), let client = item.source.session.transport
    else { return [] }
    let epoch = item.source.session.connectionID
    let result = try? await client.call(
      method: "git.localBranches", params: ["worktree": .string(key.selector)], timeoutSeconds: 6)
    guard !Task.isCancelled, epoch == item.source.session.connectionID else { return [] }
    return (result?["branches"]?.stringArrayValue ?? []).map(OrcaBranch.init)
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
    let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, !busy, canNavigate else { return false }
    guard let owner = owner(sourceID), let client = owner.session.transport else {
      error = "Host unavailable"
      return false
    }
    busy = true
    defer { busy = false }
    let epoch = owner.session.connectionID
    error = nil
    do {
      let id = try await CompanionRPC(client).createBot(name: value, agent: agent)
      guard epoch == owner.session.connectionID else { return false }
      await owner.session.refreshBots()
      rebuild()
      if owner.session.bots.contains(where: { $0.id == id }) {
        await select(.bot(source: owner.id, bot: id, chat: nil))
      }
      return true
    } catch {
      self.error = "Couldn’t create the bot"
      return false
    }
  }

  @discardableResult
  public func addProject(path: String, sourceID: String? = nil) async -> Bool {
    guard !busy, canNavigate else { return false }
    guard let owner = owner(sourceID), let client = owner.session.transport else {
      error = "Host unavailable"
      return false
    }
    let epoch = owner.session.connectionID
    busy = true
    defer { busy = false }
    error = nil
    do {
      let projects = ProjectClient(
        client, capabilities: OrcaHostCapabilities(status: [:]), isPaired: !owner.isLocal)
      let repo = try await projects.add(path, isRepository: true).id
      guard epoch == owner.session.connectionID else { return false }
      await owner.session.reloadWorkspaces()
      rebuild()
      if let project = owner.session.navigation.catalog?.projects.first(where: {
        $0.workspaces.contains { $0.repoId == repo }
      }) {
        await select(.project(source: owner.id, id: project.id))
      }
      return true
    } catch {
      self.error = "Couldn’t add the project"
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
      case .worktree(let id, let key, _) = target, let row = tree(id, key),
      let client = row.source.session.transport
    else { return nil }
    let epoch = row.source.session.connectionID
    busy = true
    defer { busy = false }
    error = nil
    do {
      let made = try await WorktreeClient(client, capabilities: OrcaHostCapabilities(status: [:])).create(
        NewOrcaWorktree(
          repository: row.workspace.repoId ?? "", repositoryHost: row.workspace.id.host, name: branch,
          base: base.trimmingCharacters(in: .whitespacesAndNewlines), agent: agent))
      let created = OrcaWorkspace.Key(host: row.workspace.id.host, worktree: made.id)
      guard epoch == row.source.session.connectionID else { return nil }
      await row.source.session.reloadWorkspaces()
      rebuild()
      guard let entry = tree(id, created) else {
        self.error = "Worktree created. Refresh to open it"
        return nil
      }
      let next = CompanionTarget.worktree(source: id, key: entry.workspace.id, tab: nil)
      await select(next)
      return next
    } catch {
      self.error = "Couldn’t create the worktree"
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
    if mode == .bots { showingFiles = false }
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
    guard mode != .bots, canNavigate, !path.hasPrefix("/") else { return }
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
