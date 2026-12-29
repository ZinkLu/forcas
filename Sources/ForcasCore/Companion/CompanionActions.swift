import Foundation
import OrcaProtocol

extension CompanionStore {
  /// The Bot starts its first turn by itself, so nothing is sent to it.
  /// - Returns: The Bot as its host made it. A taken name gets another one.
  public func createBot(
    _ draft: NewOrcaBot, sourceID: String? = nil, picture: OrcaBotPicture? = nil
  ) async -> OrcaBot? {
    var draft = draft
    draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !draft.name.isEmpty, !busy, canNavigate else { return nil }
    guard let owner = owner(sourceID), owner.isReachable else {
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
    guard let client = await botOwnerClient(owner) else { return nil }
    let epoch = owner.session.connectionID
    do {
      let rpc = CompanionRPC(client)
      // Without a name for it, Orca takes Claude and not the host's default.
      if draft.agent == nil, let choices = try? await rpc.agentChoices() {
        draft.agent = choices.defaultAgent
        guard !choices.defaultUnavailable else {
          error = "The default agent is unavailable. Choose an agent."
          return nil
        }
      }
      guard connection(of: owner.id) == epoch, !Task.isCancelled else { throw OrcaRpcError.notSent }
      var bot = try await rpc.createBot(draft)
      var notes: [String] = []
      if let picture, connection(of: owner.id) == epoch {
        // Creation has committed. A failed upload must never invite a second bots.create.
        do {
          bot = try await rpc.uploadAvatar(picture, for: bot.id)
          if let scope = owner.session.currentIdentity, connection(of: owner.id) == epoch {
            await owner.session.artwork.remember(picture, for: bot, scope: scope)
          }
        } catch {
          notes.append("Bot created. Couldn’t save its avatar. Use Change Avatar to retry.")
        }
      }
      guard connection(of: owner.id) == epoch else { return bot }
      await owner.session.refreshBots()
      guard connection(of: owner.id) == epoch else { return bot }
      if let picture, notes.isEmpty,
        owner.session.bots.contains(where: {
          $0.id == bot.id && $0.avatar == bot.avatar && $0.avatarRevision == bot.avatarRevision
        })
      {
        owner.session.botAvatarData[bot.id] = picture.png
      }
      rebuild()
      if route == routeID, owner.session.bots.contains(where: { $0.id == bot.id }) {
        await select(.bot(source: owner.id, bot: bot.id, chat: nil))
      }
      if let wanted = draft.permission, wanted != .own, bot.permission != wanted {
        notes.append("This host can’t limit Bots yet. This one follows the host’s default permission.")
      }
      if !notes.isEmpty { self.error = notes.joined(separator: " ") }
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

  private func owner(_ sourceID: String?) -> WorkspaceSource? {
    if let sourceID { return source(sourceID) }
    return source ?? directory.sources.first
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
    if drawerVisible { await bindFiles() }
    return true
  }

  /// Opens what a message links. An Agent writes whole paths too, and adds the line.
  public func openPath(_ path: String) async {
    guard drawerBot == nil else {
      await openFile(path)
      return
    }
    let inside: String? =
      switch BotItemPath(path) {
      case .inside(let names): names.joined(separator: "/")
      case .ask(let whole): session.focusedWorkspace?.path.flatMap { OrcaHostPath.relative(whole, to: $0) }
      case .outside: nil
      }
    guard let inside, !inside.isEmpty else {
      error = "This file is outside the folder"
      return
    }
    await openFile(inside)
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
    if !showingFiles {
      await toggleFiles()
    } else if !files.isBound {
      await bindFiles()
    }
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
  private var hostMatches: [CompanionHost] = []

  /// The first route opens on click or Return. A live pairing is the only choice on its row.
  public var hostChoices: [CompanionHost] {
    guard let host = hostMatches.first, host.isLivePairing else { return hostMatches }
    return [host]
  }

  /// Keep the cursor on the same row when a newly connected pairing replaces its SSH alias.
  public func matchesHostCursor(_ cursor: ID) -> Bool {
    id == cursor || hostMatches.contains { .start($0.id) == cursor }
  }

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
          let isBot = group.id.mode == .bots
          append(
            .init(
              id: .show(row.id), title: isBot ? "\(group.header.title) · \(row.title)" : row.title,
              detail: group.header.title,
              icon: isBot && !row.id.isTerminal ? group.header.icon : row.icon, activity: row.activity))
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
      for host in snapshot.hosts {
        let prefix = host.isSSH ? "New SSH Terminal" : "New Terminal"
        append(
          .init(
            id: .start(host.id), title: "\(prefix) · \(host.title)", detail: host.searchDetail,
            icon: .host(local: host.local)))
      }
      return entries.sorted { $0.0 > $1.0 }.map(\.1)
    }
    return hostPicker(query, hosts: snapshot.hosts).rows
  }

  /// A name groups rows for display only. Keep the original IDs for launching, including when
  /// two different servers happen to have the same label. This Mac is always its own destination.
  public static func hostPicker(_ query: String, hosts: [CompanionHost]) -> (rows: [Self], total: Int) {
    var seen = Set<String>()
    var groups: [[CompanionHost]] = []
    var positions: [String: Int] = [:]
    for host in hosts where seen.insert(host.id).inserted {
      let name = host.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if !host.local, let index = positions[name] {
        groups[index].append(host)
      } else {
        if !host.local { positions[name] = groups.count }
        groups.append([host])
      }
    }

    var entries: [(Int, Self)] = []
    for group in groups {
      let available = group.filter { !$0.isOffline }
      let choices = available.isEmpty ? group : available
      let matches = choices.compactMap { host -> (host: CompanionHost, score: Int)? in
        let label = [host.title, host.connectionKind, host.distinctHostname].compactMap { $0 }.joined(
          separator: " ")
        return FuzzySearch.score(query, in: label).map { (host, $0) }
      }.sorted { $0.host.pickerPriority < $1.host.pickerPriority }
      guard let (host, score) = matches.first else { continue }
      let row = Self(
        id: .start(host.id), title: host.title, detail: host.searchDetail, icon: .host(local: host.local),
        hostMatches: matches.map(\.host))
      entries.append((score, row))
    }
    if query.contains("@"), SSHHost.isSafeAlias(query), positions[query.lowercased()] == nil,
      let score = FuzzySearch.score(query, in: query)
    {
      entries.append((score, .init(id: .ssh(query), title: query, detail: "SSH", icon: .host(local: false))))
    }
    return (entries.sorted { $0.0 > $1.0 }.map(\.1), groups.count)
  }
}

private extension CompanionHost {
  var connectionKind: String { isSSH ? "SSH" : local ? "Local" : "Orca" }

  var distinctHostname: String? { hostname.flatMap { $0.lowercased() == title.lowercased() ? nil : $0 } }
  var searchDetail: String { distinctHostname ?? connectionKind }

  /// A registered SSH target still needs to resolve to a verified local alias at launch.
  var pickerPriority: Int {
    if !isSSH { return 0 }
    return sshAlias != nil ? 1 : 2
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
