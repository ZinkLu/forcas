import Foundation
import OrcaProtocol

extension CompanionStore {
  func rebuild() {
    var waiting: [CompanionTarget: Int] = [:]
    var groups: [CompanionGroup] = []
    let places = terminalPlaces()
    for value in directory.allBots {
      let store = value.source.session
      let bot = value.bot
      let id = CompanionTarget.bot(source: value.source.id, bot: bot.id, chat: nil)
      guard value.source.isShown, bot.hostId == "local" else { continue }
      let open = (store.outline.chats[bot.id] ?? []).filter { !$0.closed }
      let home = store.mainChat(of: bot.id)
      let side = open.filter { $0.sessionID != home }
      let names = WorkspaceTitles.chats(side)
      func row(_ chat: OrcaBotChatRow, _ title: String) -> CompanionRow {
        chatRow(
          .bot(source: value.source.id, bot: bot.id, chat: chat.sessionID), chat: chat, source: value.source,
          title: title, fallbackAgent: bot.agent)
      }
      let main = open.first { $0.sessionID == home }.map { row($0, "Main Chat") }
      let rows = side.map { row($0, names[$0.id] ?? $0.displayTitle) }
      let entries = (main.map { [$0] } ?? []) + rows
      let count = value.source.isReachable ? store.needsYouCounts[bot.id] ?? 0 : 0
      let mark = count > 0 ? CompanionActivity.needsYou : entries.map(\.activity).max() ?? .idle
      let icon = CompanionIcon.bot(
        data: store.botAvatarData[bot.id], avatar: bot.avatar, color: bot.avatarColor)
      let header = CompanionRow(
        id, title: bot.name, icon: icon, activity: mark, updated: entries.map(\.updated).max() ?? 0,
        agent: bot.agent)
      waiting[id] = count
      let place = CompanionTarget.place(bot: bot.id, on: value.source.id)
      let terminals = terminalRows(places[place] ?? [], at: place)
      groups.append(.init(header: header, main: main, rows: rows + terminals))
    }
    let statuses = Dictionary(
      uniqueKeysWithValues: directory.sources.filter { !$0.session.drivesSidebar }.map { source in
        (source.id, Dictionary(grouping: source.session.sessionStatuses.values, by: \.workspaceId))
      })
    var allBranches: [CompanionTarget: [CompanionBranch]] = [:]
    let merged = directory.projects
    projectHosts = Dictionary(
      uniqueKeysWithValues: merged.map { project in
        let setups = project.setups.filter { !$0.project.repositories.isEmpty }
        return (project.id, setups.map { $0.source.launchHost(repositories: $0.project.repositories) })
      })
    let projects = merged.compactMap { project -> CompanionGroup? in
      guard let first = project.trees.first else {
        for source in directory.sources where source.isShown {
          if let root = source.session.navigation.catalog?.projects.first(where: {
            WorkspaceProjectGroup.ID(source: source.id, project: $0.id) == project.id
          }) {
            return .init(
              header: .init(
                .project(source: source.id, id: root.id), title: project.title,
                icon: .project(icon: source.session.icon(for: root), color: root.badgeColor)))
          }
        }
        return nil
      }
      let trees = project.trees.enumerated().map { index, tree in
        branch(tree, index: index, activity: statuses[tree.source.id]?[tree.workspace.id.worktree] ?? [])
      }
      let all = order.arranged(trees, .worktrees, id: \.id.orderKey)
      let branches = all.filter { item in
        guard let key = item.id.groupKey else { return false }
        return retention.visible(key, count: item.rows.count)
      }
      let rows = branches.flatMap(\.rows)
      let id = CompanionTarget.project(source: first.source.id, id: first.project.id)
      allBranches[id] = all
      let header = CompanionRow(
        id, title: project.title,
        icon: .project(icon: first.source.session.icon(for: first.project), color: first.project.badgeColor),
        activity: rows.lazy.filter { !$0.id.isTerminal }.map(\.activity).max() ?? .idle,
        updated: rows.map(\.updated).max() ?? 0)
      return .init(header: header, branches: branches, count: all.count)
    }
    catalogBranches = allBranches
    let shown = shownHosts()
    let reachable = Set(directory.sources.filter { $0.isReachable }.map(\.id))
    let hosts = shown.filter { reachable.contains($0.source) }
    let terminals = shown.compactMap { host -> CompanionGroup? in
      let key = GroupRetention.Key.host(host.id)
      // A terminal of a worktree stands with its project, and only there.
      let instances = (places[host.id] ?? []).filter { $0.workspace == .floating }
      guard retention.visible(key, count: instances.count) else { return nil }
      let header = CompanionRow(.host(host.id), title: host.title, icon: .host(local: host.local))
      return .init(header: header, rows: terminalRows(instances, at: host.id, source: host.source))
    }
    let next = CompanionSnapshot(
      bots: order.arranged(groups, .bots, id: \.id.orderKey),
      projects: order.arranged(projects + folders(places), .projects, id: \.id.orderKey),
      terminals: order.arranged(terminals, .hosts, id: \.id.orderKey), hosts: hosts, waiting: waiting)
    if snapshot != next { snapshot = next }
    followItems()
    recolorTerminal()
  }

  private func branch(_ tree: WorkspaceProjectGroup.Tree, index: Int, activity: [OrcaSessionStatus])
    -> CompanionBranch
  {
    let key = tree.workspace.id
    let source = tree.source
    let identity = CompanionTarget.worktree(source: source.id, key: key, tab: nil)
    var tabs = self.tabs(in: tree)
    // A chat can start in Orca while the companion is folded and the tab list is asleep.
    // Surface live and newly completed rows immediately. Selection still verifies the tab.
    if !source.session.drivesSidebar, source.session.wsClient == nil, source.session.outline.tabs[key] == nil,
      !activity.isEmpty, source.session.navigation.routeIssue(for: key) == nil
    {
      let known = Set(tabs.compactMap { $0.chat?.id })
      let fresh = activity.filter { row in
        !known.contains(row.sessionId)
          && (row.status != .idle || reads.tracks(chatKey(source: source.id, chat: row.sessionId)))
      }.sorted { ($0.updatedAt, $0.sessionId) > ($1.updatedAt, $1.sessionId) }
      tabs += fresh.map { status in
        .init(
          chat: .init(
            id: status.sessionId, title: status.conversationName ?? status.agent,
            lastActivityAt: status.updatedAt, lastAsked: nil, lastSaid: nil,
            home: false, closed: false, agent: status.agent))
      }
    }
    let summaries = Dictionary(
      tree.workspace.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let names = WorkspaceTitles.tabs(tabs)
    let rows = tabs.compactMap { tab -> CompanionRow? in
      let route = CompanionTarget.worktree(source: source.id, key: key, tab: tab.id)
      if let chat = tab.chat {
        return chatRow(
          route, chat: summaries[chat.id] ?? chat, source: source, title: names[tab.id] ?? tab.title,
          fallbackAgent: chat.agent)
      }
      if let tty = tab.terminal, tty.connected {
        let current = inventories[source.id]?.first { $0.isSameProcess(as: tty) }
        if inventories[source.id] != nil && current == nil { return nil }
        return terminalRow(
          route, tty: current ?? tty, source: source.id, agent: tab.agent, worktree: tree.workspace.path)
      }
      return nil
    }
    return .init(
      identity, title: tree.title, baseBranch: tree.baseBranch,
      host: hostLabel(for: key.host, source: source), rail: index % 3, rows: rows)
  }

  /// The tabs of a worktree. A terminal can run there before its tab is listed, or without any.
  func tabs(in tree: WorkspaceProjectGroup.Tree) -> [OrcaWorkspaceTab] {
    let inventory = inventories[tree.source.id] ?? []
    guard let listed = tree.source.session.outline.tabs[tree.workspace.id] else {
      return tree.workspace.sessions.map { OrcaWorkspaceTab(chat: $0) }
        + tree.workspace.tabs(snapshot: nil, agents: nil, terminals: inventory)
    }
    let handles = Set(listed.compactMap { $0.terminal?.id })
    let added = inventory.filter { $0.workspace == tree.workspace.id && !handles.contains($0.id) }
    guard !added.isEmpty else { return listed }
    return listed
      + tree.workspace.tabs(snapshot: nil, agents: nil, terminals: added, besides: Set(listed.map(\.id)))
  }

  /// Every running terminal, by the place that lists it.
  private func terminalPlaces() -> [String: [OrcaTerminal]] {
    var places: [String: [OrcaTerminal]] = [:]
    for source in directory.sources where source.isShown {
      for tty in inventories[source.id] ?? [] where tty.connected {
        places[hostFor(tty, source: source.id), default: []].append(tty)
      }
    }
    return places
  }

  /// Folders that are neither a worktree nor a Bot's. The sidebar has no row for one until a terminal runs
  /// there. Its name comes with the workspaces, and by then the host has listed its Bots as well.
  private func folders(_ places: [String: [OrcaTerminal]]) -> [CompanionGroup] {
    places.compactMap { place, terminals -> CompanionGroup? in
      let id = CompanionTarget.host(place)
      guard id.page == .projects, let first = terminals.first,
        let catalog = source(id.owner)?.session.navigation.catalog
      else { return nil }
      let name =
        catalog.workspaces.first { $0.id == first.workspace }?.name
        ?? first.worktreePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Folder"
      return .init(
        header: .init(id, title: name, icon: .asset("folder")), rows: terminalRows(terminals, at: place))
    }.sorted {
      let names = $0.header.title.localizedStandardCompare($1.header.title)
      return names == .orderedSame ? $0.id.orderKey < $1.id.orderKey : names == .orderedAscending
    }
  }

  /// - Parameter source: Nil for a folder, whose ID begins with it.
  private func terminalRows(_ terminals: [OrcaTerminal], at place: String, source: String? = nil)
    -> [CompanionRow]
  {
    let source = source ?? CompanionTarget.host(place).owner
    let catalog = self.source(source)?.session.navigation.catalog
    return terminals.map { tty in
      terminalRow(
        .terminal(host: place, handle: tty.id), tty: tty, source: source, agent: nil,
        worktree: catalog?.workspaces.first { $0.id == tty.workspace }?.path)
    }
  }

  private func chatRow(
    _ id: CompanionTarget, chat: OrcaBotChatRow, source: WorkspaceSource, title: String,
    fallbackAgent: String?
  ) -> CompanionRow {
    let agent = chat.agent ?? fallbackAgent
    // An offline host says nothing about what runs or waits there, and is never the latest.
    guard source.isReachable else { return .init(id, title: title, icon: .harness(agent), agent: agent) }
    let store = source.session
    let key = (store.currentIdentity ?? source.id) + "\u{1f}" + chat.sessionID
    let workspace: String
    switch id {
    case .worktree(_, let key, _): workspace = key.worktree
    case .bot(_, let bot, _): workspace = store.bots.first { $0.id == bot }?.folderWorkspaceId ?? ""
    default: workspace = ""
    }
    let status = store.sidebarStatus(chat, workspace: workspace)
    let updated = max(chat.lastActivityAt, chat.completedAt ?? 0, status.updatedAt)
    let viewing =
      detailTarget == id && store.activeSessionId == chat.sessionID
      && !store.workspaceSuspended && store.chatReady
    let completed = status.status == .idle && (status.turnOutcome == nil || status.turnOutcome == .success)
    let event =
      completed ? status.statusStartedAt ?? (status.turnOutcome == .success ? status.updatedAt : nil) : nil
    let readStamp = event ?? updated
    reads.observe(
      id: key, running: status.status == .working, settled: completed,
      updated: readStamp, visible: viewing, completion: event,
      failed: status.status == .idle && !completed)
    let mark = CompanionActivity(
      status: status.status,
      unread: !viewing && reads.unread(key, at: readStamp, hostUnseen: chat.unread || chat.unseen))
    return .init(
      id, title: title, icon: .harness(agent ?? status.agent), activity: mark, updated: updated,
      agent: agent ?? status.agent)
  }

  private func terminalRow(
    _ id: CompanionTarget, tty: OrcaTerminal, source: String, agent: String?, worktree: String? = nil
  ) -> CompanionRow {
    let reading = commandInfo[terminalKey(tty, source: source)]
    let owner = self.source(source)
    let state = owner?.session.terminal.state(for: tty) ?? TerminalLiveState()
    let row = state.row(id, terminal: tty, inspection: reading, agent: agent, worktree: worktree)
    guard owner?.isOffline == true else { return row }
    return .init(id, title: row.title, icon: row.icon, agent: row.agent)
  }

  func chatKey(source: String, chat: String) -> String {
    let identity = self.source(source)?.session.currentIdentity ?? source
    return identity + "\u{1f}" + chat
  }
  func terminalKey(_ terminal: OrcaTerminal, source: String) -> String {
    [source, terminal.workspace.host, terminal.id, terminal.incarnation ?? ""].joined(separator: "\u{1f}")
  }
  /// The place that lists a terminal, unless that is a worktree: a host, a Bot or a folder.
  func hostFor(_ terminal: OrcaTerminal, source: String) -> String {
    if let alias = sshSessions[terminalKey(terminal, source: source)] { return "alias:" + alias.lowercased() }
    let key = terminal.workspace
    guard key.isFolder else { return key.host == "local" ? source : source + "|" + key.host }
    // The sidebar shows no Bots of a host behind this one.
    let bot = self.source(source)?.session.bots.first { $0.hostId == "local" && $0.folderKey == key }
    return bot.map { CompanionTarget.place(bot: $0.id, on: source) }
      ?? CompanionTarget.place(folder: key, on: source)
  }
  /// The server behind such a place. Nil while it is away.
  func server(at place: String) -> WorkspaceSource? {
    let target = CompanionTarget.host(place)
    guard target.isInFolder else { return hosts.first { $0.id == place }.flatMap { source($0.source) } }
    return source(target.owner).flatMap { $0.isReachable ? $0 : nil }
  }
  func hostLabel(for host: String, source: WorkspaceSource) -> String {
    if host == "local" { return source.isLocal ? "Local" : source.label }
    if host.hasPrefix("ssh:"), let target = targets[source.id]?.first(where: { "ssh:" + $0.id == host }) {
      return target.title
    }
    return host
  }
  /// Offline paired hosts stay in their place in the list. Pickers only get the reachable ones.
  private func shownHosts() -> [CompanionHost] {
    var hosts: [CompanionHost] = []
    var used = Set<String>()
    for source in directory.sources where source.isShown {
      let label = hostLabel(for: "local", source: source)
      if used.insert(source.id).inserted {
        hosts.append(
          .init(
            id: source.id, source: source.id, title: label,
            connected: source.session.connectionStatus.isConnected, local: source.isLocal))
      }
      func addHost(_ host: String, connected: Bool) {
        let key = source.id + "|" + host
        guard host != "local", used.insert(key).inserted else { return }
        hosts.append(
          .init(
            id: key, source: source.id, title: hostLabel(for: host, source: source),
            connected: connected, executionHost: host))
      }
      for tty in inventories[source.id] ?? [] { addHost(tty.workspace.host, connected: tty.connected) }
      for target in targets[source.id] ?? [] { addHost("ssh:" + target.id, connected: target.connected) }
    }
    if let local = directory.sources.first(where: { $0.isLocal && $0.session.connectionStatus.isConnected }) {
      for alias in aliases + directAliases {
        let key = "alias:" + alias.id
        guard used.insert(key).inserted else { continue }
        hosts.append(
          .init(
            id: key, source: local.id, title: alias.alias,
            connected: sshSessions.values.contains(alias.alias),
            sshAlias: alias.alias, hostname: alias.hostname))
      }
    }
    return hosts
  }
}
