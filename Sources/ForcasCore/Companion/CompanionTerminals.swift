import Foundation
import OrcaProtocol

extension CompanionStore {
  public func refreshTerminals(includeHosts: Bool = false) async {
    let live = directory.sources.filter { $0.available && $0.session.connectionStatus.isConnected }
    await withTaskGroup(of: Void.self) { jobs in
      for item in live {
        let key = item.id
        jobs.addTask { [weak self] in await self?.updateSource(key, includeHosts: includeHosts) }
      }
    }
  }

  private func updateSource(_ id: String, includeHosts: Bool) async {
    if let item = source(id) { await refreshTerminals(on: item, includeHosts: includeHosts) }
  }

  func refreshTerminals(on item: WorkspaceSource, includeHosts: Bool = false) async {
    guard let client = item.session.transport, item.session.connectionStatus.isConnected else { return }
    let ticket = UUID()
    let epoch = item.session.connectionID
    inventoryTickets[item.id] = ticket
    let rpc = CompanionRPC(client)
    async let raw = try? rpc.terminals()
    if includeHosts || targets[item.id] == nil {
      let list = try? await rpc.hosts()
      guard inventoryTickets[item.id] == ticket, epoch == item.session.connectionID, !Task.isCancelled else {
        return
      }
      if let list { targets[item.id] = list }
    }
    guard let next = await raw, inventoryTickets[item.id] == ticket, epoch == item.session.connectionID,
      !Task.isCancelled
    else { return }
    let instances = next.filter(\.connected)
    if item.isLocal {
      let restored = sshLinks.restore(instances, runtime: item.session.localRuntimeID)
      for tty in instances {
        guard let alias = restored[tty.id] else { continue }
        sshSessions[terminalKey(tty, source: item.id)] = alias
        if !directAliases.contains(where: { $0.alias == alias }) { directAliases.append(.init(alias: alias)) }
      }
    }
    let prior = inventories[item.id] ?? []
    let live = Set(instances.map { terminalKey($0, source: item.id) })
    for tty in prior {
      let key = terminalKey(tty, source: item.id)
      if !live.contains(key) || inventoryEpochs[item.id] != epoch {
        commandInfo[key] = nil
      }
      if !live.contains(key) { sshSessions[key] = nil }
    }
    inventories[item.id] = instances
    inventoryEpochs[item.id] = epoch
    lastInventory[item.id] = .now
    rebuild()
    reconcileRoute()
    guard visible, mode == .term || mode == .projects else { return }
    let selected = source?.id == item.id ? terminalSelection : nil
    let visibleRows = instances.filter { tty in
      if selected?.isSameProcess(as: tty) == true { return true }
      if minimal { return false }
      if mode == .term { return !collapsed.contains(.host(hostFor(tty, source: item.id))) }
      return snapshot.projects.contains { group in
        !collapsed.contains(group.id)
          && group.branches.contains { branch in
            branch.id == .worktree(source: item.id, key: tty.workspace, tab: nil)
              && !collapsed.contains(branch.id)
          }
      }
    }
    let batch = item.session.terminal.inspectionBatch(visibleRows, priority: selected)
    var changed = false
    await withTaskGroup(of: (OrcaTerminal, TerminalForeground?).self) { tasks in
      for tty in batch {
        tasks.addTask { (tty, try? await rpc.inspect(tty)) }
      }
      for await (tty, observation) in tasks {
        guard inventoryTickets[item.id] == ticket, epoch == item.session.connectionID, !Task.isCancelled
        else {
          tasks.cancelAll()
          return
        }
        let key = terminalKey(tty, source: item.id)
        if commandInfo[key] != observation {
          commandInfo[key] = observation
          changed = true
        }
      }
    }
    if changed { rebuild() }
  }

  public var terminalIdentity: String? {
    guard let terminalSelection, let source else { return nil }
    return terminalKey(terminalSelection, source: source.id) + source.session.connectionID.uuidString
  }

  public func observeSelection() async {
    guard let tty = terminalSelection, let source, detailTarget?.isTerminal == true, !Task.isCancelled
    else { return }
    session.prepareWorkspaceSelection()
    let store = session
    let epoch = store.connectionID
    let sourceID = source.id
    let local =
      source.isLocal && store.runtimeIsLocal && tty.workspace.host == "local"
      && sshSessions[terminalKey(tty, source: sourceID)] == nil
    store.terminal.localFileScope = local ? tty : nil
    store.terminal.onStateChange = { [weak self, weak store] current, state in
      guard let self, store?.connectionID == epoch else { return }
      if state.phase == .prompt || state.phase == .finished {
        self.commandInfo[self.terminalKey(current, source: sourceID)] = nil
      }
      self.rebuild()
    }
    store.terminal.onInspection = { [weak self, weak store] current, reading in
      guard let self, store?.connectionID == epoch else { return }
      let key = self.terminalKey(current, source: sourceID)
      if self.commandInfo[key] != reading {
        self.commandInfo[key] = reading
        self.rebuild()
      }
    }
    await store.observeStandalone(tty)
  }

  public func createTerminal(in target: CompanionTarget) async {
    await createTerminal(in: target, reuseInitialShell: false)
  }

  func createTerminal(in target: CompanionTarget, reuseInitialShell: Bool) async {
    guard !busy, canNavigate, !refuses(target) else { return }
    let item: WorkspaceSource
    let scope: OrcaWorkspace.Key
    var alias: String?
    var registeredTarget: String?
    var fromProject = false
    switch target {
    case .worktree(let id, let key, _):
      guard let host = source(id), tree(id, key) != nil else { return }
      item = host
      scope = key
      fromProject = true
    case .host(let id), .terminal(let id, _):
      guard let host = hosts.first(where: { $0.id == id }), let server = source(host.source) else { return }
      item = server
      alias = host.sshAlias
      if let alias, !server.isLocal || !SSHHost.isSafeAlias(alias) {
        error = "Invalid SSH host"
        return
      }
      if host.executionHost != "local" {
        if let workspace = server.session.navigation.catalog?.workspaces.first(where: {
          $0.id.host == host.executionHost
        }) {
          scope = workspace.id
        } else if server.isLocal, host.executionHost.hasPrefix("ssh:"), !aliases.isEmpty {
          registeredTarget = String(host.executionHost.dropFirst(4))
          scope = .floating
        } else {
          error = "Open a workspace on this host in Orca"
          return
        }
      } else {
        scope = .floating
      }
    default: return
    }
    busy = true
    defer { busy = false }
    sidebarAction()
    let request = UUID()
    routeID = request
    error = nil
    let store = item.session
    if let registeredTarget {
      let epoch = store.connectionID
      guard let client = store.transport,
        let link = try? await CompanionRPC(client).sshConfiguration(for: registeredTarget),
        let match = aliases.first(where: { $0.matches(link) })
      else {
        if request == routeID { error = "Open a workspace on this host in Orca" }
        return
      }
      guard epoch == store.connectionID, request == routeID, !Task.isCancelled else { return }
      alias = match.alias
    }
    if scope != .floating,
      store.navigation.catalog?.workspaces.contains(where: {
        $0.id.worktree == scope.worktree && $0.id.host != scope.host
      }) == true
    {
      error = "Ambiguous worktree host"
      return
    }
    if case .liveUnix = store.connectionStatus { await store.upgradeLocalToLiveStream(persist: false) }
    guard request == routeID, !Task.isCancelled else { return }
    guard store.wsClient != nil, let client = store.transport else {
      error = "Live terminal connection unavailable"
      return
    }
    let epoch = store.connectionID
    do {
      let rpc = CompanionRPC(client)
      let terminal: OrcaTerminal
      // Current Orca runtimes seed a primary shell when creating a worktree in the background.
      // Only this launch path may adopt it. An explicit New Terminal always requests a new PTY.
      if fromProject, reuseInitialShell,
        let seeded = try await rpc.terminals(workspace: scope).first(where: {
          $0.connected && $0.writable && $0.agentIdentity == nil
        })
      {
        terminal = seeded
      } else {
        guard epoch == store.connectionID, request == routeID, !Task.isCancelled else { return }
        terminal = try await rpc.createTerminal(workspace: scope, sshAlias: alias)
      }
      guard store.connectionID == epoch else { return }
      inventoryTickets[item.id] = nil
      if let alias {
        sshSessions[terminalKey(terminal, source: item.id)] = alias
        sshLinks.record(terminal, runtime: store.localRuntimeID, alias: alias)
      }
      var list = inventory(item.id, epoch: epoch) ?? []
      list.removeAll { $0.id == terminal.id }
      list.append(terminal)
      inventories[item.id] = list
      inventoryEpochs[item.id] = epoch
      if let origin = tree(item.id, scope) {
        _ = await store.loadProjectTabs(origin.workspace, replacing: true)
      }
      guard request == routeID else {
        rebuild()
        return
      }
      rebuild()
      if fromProject,
        let tab = store.outline.tabs[scope]?.first(where: { $0.terminal?.isSameProcess(as: terminal) == true }
        )
      {
        await select(.worktree(source: item.id, key: scope, tab: tab.id), sidebar: false)
      } else {
        await select(.terminal(host: hostFor(terminal, source: item.id), handle: terminal.id), sidebar: false)
      }
    } catch {
      if request == routeID { self.error = "Couldn’t start the terminal" }
      await refreshTerminals(on: item)
    }
  }

  /// The terminals this connection listed itself, never those kept from before it dropped.
  func inventory(_ id: String, epoch: UUID) -> [OrcaTerminal]? {
    inventoryEpochs[id] == epoch ? inventories[id] : nil
  }

  func instance(_ target: CompanionTarget) -> (WorkspaceSource, OrcaTerminal)? {
    switch target {
    case .terminal(let host, let handle):
      guard let link = hosts.first(where: { $0.id == host }), let item = source(link.source),
        let tty = inventories[item.id]?.first(where: {
          $0.id == handle && hostFor($0, source: item.id) == host
        })
      else { return nil }
      return (item, tty)
    case .worktree(let id, let key, let tab?):
      guard let item = source(id), let origin = tree(id, key),
        let tty = (item.session.outline.tabs[key] ?? inferredTabs(in: origin)).first(where: { $0.id == tab })?
          .terminal
      else { return nil }
      return (item, tty)
    default: return nil
    }
  }

  public func bindFiles() async {
    guard showingFiles, visible, !files.dirty, !files.saving else { return }
    let route = routeID
    var service: WorkspaceExplorerService?
    if let tty = terminalSelection, let source {
      if source.isLocal, let alias = sshSessions[terminalKey(tty, source: source.id)] {
        if let ssh = SSHFileTransport(alias: alias) {
          service = .init(transport: ssh, host: "ssh:" + alias, root: "~")
        }
      } else if let workspace = source.session.navigation.catalog?.workspaces.first(where: {
        $0.id == tty.workspace
      }) {
        service = source.session.explorer(for: workspace, source: source.id)
      } else if let client = source.session.transport, tty.workspace == .floating {
        service = .init(
          transport: OrcaFileClient(client, workspace: tty.workspace),
          host: source.session.remoteIdentity?.base64EncodedString() ?? source.id,
          root: tty.workingDirectory ?? tty.workspace.worktree)
      }
    } else if case .worktree(let id, let key, _) = selection, let row = tree(id, key) {
      service = row.source.session.explorer(for: row.workspace, source: id)
    }
    await files.bind(service)
    if service == nil, routeID == route, showingFiles { error = "File access unavailable" }
  }
}
