import Foundation
import OrcaProtocol

extension CompanionStore {
  private func trackSSH(_ control: TerminalSSHControl, key: String) {
    guard sshMonitors[key]?.control != control else { return }
    sshMonitors[key]?.stop()
    sshMonitors[key] = SSHForegroundMonitor(control, read: readSSHForeground) { [weak self] in
      self?.rebuild()
    }
  }

  func forgetSSH(_ key: String) {
    sshSessions[key] = nil
    if let monitor = sshMonitors.removeValue(forKey: key) {
      monitor.stop()
      SSHForegroundProbe.remove(monitor.control)
    }
  }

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
    var instances = next.filter(\.connected)
    let known = Dictionary(uniqueKeysWithValues: (inventory(item.id, epoch: epoch) ?? []).map { ($0.id, $0) })
    var changedTitles: [OrcaWorkspace.Key: [OrcaTerminal]] = [:]
    for (index, tty) in instances.enumerated() where !tty.knowsCustomTitle {
      let prior = known[tty.id].flatMap { tty.isSameProcess(as: $0) ? $0 : nil }
      if let prior, prior.knowsCustomTitle { instances[index].customTitle = prior.customTitle }
      if tty.tabTitle != prior?.tabTitle, item.session.navigation.routeIssue(for: tty.workspace) == nil {
        changedTitles[tty.workspace, default: []].append(tty)
      }
    }
    if item.isLocal {
      let restored = sshLinks.restore(instances, runtime: item.session.localRuntimeID)
      for tty in instances {
        guard let alias = restored[tty.id] else { continue }
        let key = terminalKey(tty, source: item.id)
        sshSessions[key] = alias
        if sshMonitors[key] == nil,
          let control = sshLinks.control(for: tty, runtime: item.session.localRuntimeID)
        {
          trackSSH(control, key: key)
        }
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
      if !live.contains(key) { forgetSSH(key) }
    }
    inventories[item.id] = instances
    inventoryEpochs[item.id] = epoch
    lastInventory[item.id] = .now
    rebuild()
    reconcileRoute()
    guard visible else { return }
    if !changedTitles.isEmpty {
      await refreshTerminalTitles(changedTitles, on: item, client: client, ticket: ticket, epoch: epoch)
      guard inventoryTickets[item.id] == ticket, epoch == item.session.connectionID, !Task.isCancelled
      else { return }
    }
    let selected = source?.id == item.id ? shownTerminal : nil
    let visibleRows = instances.filter { tty in
      selected?.isSameProcess(as: tty) == true || (!minimal && isOnPage(tty, of: item.id))
    }
    let uninspected = Set(
      visibleRows.filter {
        let key = terminalKey($0, source: item.id)
        return sshSessions[key] == nil && commandInfo[key] == nil
      }.map(\.id))
    let batch = item.session.terminal.inspectionBatch(
      visibleRows, priority: selected, uninspected: uninspected)
    var changed = false
    await withTaskGroup(of: (OrcaTerminal, TerminalForeground?).self) { tasks in
      for tty in batch {
        let key = terminalKey(tty, source: item.id)
        if sshSessions[key] != nil {
          sshMonitors[key]?.refresh()
          continue
        }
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

  /// terminal.list combines manual and automatic titles. Ask for the distinction only
  /// where the reported tab title changed, including terminals outside the active project.
  private func refreshTerminalTitles(
    _ changes: [OrcaWorkspace.Key: [OrcaTerminal]], on item: WorkspaceSource,
    client: any OrcaUnaryRpcTransport, ticket: UUID, epoch: UUID
  ) async {
    await withTaskGroup(of: (OrcaWorkspace.Key, OrcaTabSnapshot?).self) { tasks in
      var remaining = changes.keys.makeIterator()
      func enqueue(_ key: OrcaWorkspace.Key) {
        tasks.addTask {
          let result = try? await client.call(
            method: "session.tabs.list", params: ["worktree": .string(key.worktree)], timeoutSeconds: 5)
          return (key, result.flatMap { OrcaTabSnapshot($0, in: key) })
        }
      }
      for _ in 0..<3 { if let key = remaining.next() { enqueue(key) } }
      for await (key, snapshot) in tasks {
        guard inventoryTickets[item.id] == ticket, epoch == item.session.connectionID, !Task.isCancelled
        else {
          tasks.cancelAll()
          return
        }
        if let next = remaining.next() { enqueue(next) }
        guard let snapshot else { continue }
        for tty in changes[key] ?? [] {
          guard let tab = snapshot.surface(for: tty) else { continue }
          let title = tab["customTitle"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
          setTerminalTitle(title?.isEmpty == false ? title : nil, for: tty, on: item.id)
        }
      }
    }
    rebuild()
  }

  func setTerminalTitle(_ title: String?, for tty: OrcaTerminal, on sourceID: String) {
    guard let store = source(sourceID)?.session else { return }
    for (index, process) in (inventories[sourceID] ?? []).enumerated() where process.sharesTab(with: tty) {
      inventories[sourceID]?[index].customTitle = title
    }
    if var tabs = store.outline.tabs[tty.workspace] {
      for index in tabs.indices { tabs[index].setCustomTitle(title, for: tty) }
      if tabs != store.outline.tabs[tty.workspace] {
        store.outline.install(
          tabs, tree: tty.workspace, issue: store.outline.issues[.worktree(tty.workspace)])
      }
    }
    if store.navigation.worktreeID == tty.workspace {
      var updated = store.navigation
      for index in updated.currentTabs.indices { updated.currentTabs[index].setCustomTitle(title, for: tty) }
      updated.terminalTab?.setCustomTitle(title, for: tty)
      if updated != store.navigation { store.navigation = updated }
    }
  }

  /// Inspect uninspected live terminals under a newly expanded or hovered sidebar group.
  func inspectTerminals(in target: CompanionTarget) async {
    guard visible else { return }
    let candidates: [(WorkspaceSource, OrcaTerminal)]
    switch target {
    case .project:
      candidates = worktrees(for: target).flatMap { branch -> [(WorkspaceSource, OrcaTerminal)] in
        guard case .worktree(let sourceID, let key, _) = branch.id,
          let item = source(sourceID), item.session.connectionStatus.isConnected
        else { return [] }
        return (inventories[sourceID] ?? []).filter { $0.connected && $0.workspace == key }
          .map { (item, $0) }
      }
    case .worktree(let sourceID, let key, _):
      guard let item = source(sourceID), item.session.connectionStatus.isConnected else { return }
      candidates = (inventories[sourceID] ?? []).filter { $0.connected && $0.workspace == key }
        .map { (item, $0) }
    case .host(let place):
      guard let item = server(at: place), item.session.connectionStatus.isConnected else { return }
      candidates = (inventories[item.id] ?? []).filter {
        $0.connected && hostFor($0, source: item.id) == place
      }.map { (item, $0) }
    default:
      return
    }
    let pending = candidates.filter { item, tty in
      let key = terminalKey(tty, source: item.id)
      return commandInfo[key] == nil && (sshSessions[key] == nil || sshMonitors[key] != nil)
    }.prefix(12)
    guard !pending.isEmpty else { return }
    var changed = false
    await withTaskGroup(of: (String, UUID, OrcaTerminal, TerminalForeground?).self) { tasks in
      for (item, tty) in pending {
        if let monitor = sshMonitors[terminalKey(tty, source: item.id)] {
          monitor.refresh()
          continue
        }
        guard let client = item.session.transport else { continue }
        let sourceID = item.id
        let epoch = item.session.connectionID
        let rpc = CompanionRPC(client)
        tasks.addTask { (sourceID, epoch, tty, try? await rpc.inspect(tty)) }
      }
      for await (sourceID, epoch, tty, observation) in tasks {
        guard let item = source(sourceID), item.session.connectionID == epoch, !Task.isCancelled else {
          continue
        }
        let key = terminalKey(tty, source: sourceID)
        if commandInfo[key] != observation {
          commandInfo[key] = observation
          changed = true
        }
      }
    }
    if changed { rebuild() }
  }

  /// Whether the page on screen has a row for it that is not folded away.
  private func isOnPage(_ tty: OrcaTerminal, of source: String) -> Bool {
    let row = CompanionTarget.terminal(host: hostFor(tty, source: source), handle: tty.id)
    let branch = CompanionTarget.worktree(source: source, key: tty.workspace, tab: nil)
    return groups.contains { group in
      guard !collapsed.contains(group.id) else { return false }
      return group.rows.contains { $0.id == row }
        || (!collapsed.contains(branch) && group.branches.contains { $0.id == branch })
    }
  }

  public var terminalIdentity: String? {
    guard let shownTerminal, let source else { return nil }
    return terminalKey(shownTerminal, source: source.id) + source.session.connectionID.uuidString
  }

  /// A host sends its own Orca's theme with every terminal tab. It is used when it suits the window.
  func palette(
    in workspace: OrcaWorkspace.Key, on item: WorkspaceSource, terminal: OrcaTerminal? = nil
  ) -> TerminalPalette {
    let tabs = item.session.outline.tabs[workspace] ?? []
    let own = tabs.first { tab in terminal.map { tab.terminal?.isSameProcess(as: $0) == true } ?? false }
    return .current(own?.palette ?? tabs.lazy.compactMap(\.palette).first, mode: terminalMode)
  }

  func recolorTerminal() {
    guard let tty = shownTerminal, let source else { return }
    source.session.terminal.use(palette(in: tty.workspace, on: source, terminal: tty))
  }

  public func observeSelection() async {
    guard let tty = shownTerminal, let source, visible, files.document == nil, showsTerminal,
      !Task.isCancelled
    else { return }
    session.prepareWorkspaceSelection()
    let store = session
    let epoch = store.connectionID
    let sourceID = source.id
    let key = terminalKey(tty, source: sourceID)
    let alias = sshSessions[key]
    let isSSHRelay = alias != nil
    let monitor = sshMonitors[key]
    let local = source.isLocal && store.runtimeIsLocal && tty.workspace.host == "local" && !isSSHRelay
    store.terminal.localFileScope = local ? tty : nil
    store.terminal.onSSHInput = monitor.map { monitor in
      { [weak monitor] in monitor?.refresh(afterInput: true) }
    }
    store.terminal.onStateChange = { [weak self, weak store, weak monitor] current, previous, state in
      guard let self, store?.connectionID == epoch else { return }
      if let monitor, let alias, tty.isSameProcess(as: current) {
        monitor.observe(state, after: previous, alias: alias)
      }
      if state.phase == .prompt || state.phase == .finished {
        self.commandInfo[self.terminalKey(current, source: sourceID)] = nil
      }
      self.rebuild()
    }
    store.terminal.onInspection =
      isSSHRelay
      ? nil
      : { [weak self, weak store] current, reading in
        guard let self, store?.connectionID == epoch else { return }
        let key = self.terminalKey(current, source: sourceID)
        if self.commandInfo[key] != reading {
          self.commandInfo[key] = reading
          self.rebuild()
        }
      }
    recolorTerminal()
    // Visible rows rotate on the normal inventory cadence. Follow a running command more
    // closely while selected, even when the remote shell sends no title or prompt markers.
    let follow = monitor.map { monitor in
      Task { [weak self, weak store] in
        monitor.refresh()
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
          guard self?.visible == true, store?.connectionID == epoch, self?.sshMonitors[key] === monitor
          else { return }
          if monitor.observation?.command != nil { monitor.refresh() }
        }
      }
    }
    defer { follow?.cancel() }
    await store.observeStandalone(tty)
  }

  public func createTerminal(in target: CompanionTarget) async {
    await createTerminal(in: target, reuseInitialShell: false)
  }

  /// - Returns: The new terminal's row, also when the person went elsewhere meanwhile.
  @discardableResult
  func createTerminal(in target: CompanionTarget, reuseInitialShell: Bool) async -> CompanionTarget? {
    guard !busy, canNavigate, !refuses(target) else { return nil }
    let item: WorkspaceSource
    let scope: OrcaWorkspace.Key
    var alias: String?
    var registeredTarget: String?
    var fromProject = false
    switch target {
    case .worktree(let id, let key, _):
      guard let host = source(id), tree(id, key) != nil else { return nil }
      item = host
      scope = key
      fromProject = true
    case .bot(let id, let bot, _):
      guard let host = source(id), let folder = host.session.bots.first(where: { $0.id == bot })?.folderKey
      else { return nil }
      item = host
      scope = folder
    case .host(let place) where target.isInFolder, .terminal(let place, _) where target.isInFolder:
      // A terminal that runs there says which folder it is.
      guard let host = server(at: place),
        let other = inventories[host.id]?.first(where: { hostFor($0, source: host.id) == place })
      else {
        error = "Terminal unavailable"
        return nil
      }
      item = host
      scope = other.workspace
    case .host(let id), .terminal(let id, _):
      guard let host = hosts.first(where: { $0.id == id }), let server = source(host.source) else {
        return nil
      }
      item = server
      scope = .floating
      alias = host.sshAlias
      if let alias, !server.isLocal || !SSHHost.isSafeAlias(alias) {
        error = "Invalid SSH host"
        return nil
      }
      if host.executionHost != "local" {
        // Orca reaches this host only through its worktrees, and nobody asked for one of them. This Mac can
        // reach it too if its own SSH configuration has the host.
        guard server.isLocal, host.executionHost.hasPrefix("ssh:"), !aliases.isEmpty else {
          error = Self.unknownSSHHost
          return nil
        }
        registeredTarget = String(host.executionHost.dropFirst(4))
      }
    default: return nil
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
        if request == routeID { error = Self.unknownSSHHost }
        return nil
      }
      guard epoch == store.connectionID, request == routeID, !Task.isCancelled else { return nil }
      alias = match.alias
    }
    if scope != .floating,
      store.navigation.catalog?.workspaces.contains(where: {
        $0.id.worktree == scope.worktree && $0.id.host != scope.host
      }) == true
    {
      error = "Ambiguous worktree host"
      return nil
    }
    if case .liveUnix = store.connectionStatus { await store.upgradeLocalToLiveStream(persist: false) }
    guard request == routeID, !Task.isCancelled else { return nil }
    guard store.wsClient != nil, let client = store.transport else {
      error = "Live terminal connection unavailable"
      return nil
    }
    let epoch = store.connectionID
    do {
      let rpc = CompanionRPC(client)
      let terminal: OrcaTerminal
      let control: TerminalSSHControl? = if let alias { await prepareSSHControl(alias) } else { nil }
      // Current Orca runtimes seed a primary shell when creating a worktree in the background.
      // Only this launch path may adopt it. An explicit New Terminal always requests a new PTY.
      if fromProject, reuseInitialShell,
        let seeded = try await rpc.terminals(workspace: scope).first(where: {
          $0.connected && $0.writable && $0.agentIdentity == nil
        })
      {
        terminal = seeded
      } else {
        guard epoch == store.connectionID, request == routeID, !Task.isCancelled else { return nil }
        terminal = try await rpc.createTerminal(
          workspace: scope, sshAlias: alias, sshControl: control, palette: palette(in: scope, on: item))
      }
      guard store.connectionID == epoch else { return nil }
      if let alias {
        let key = terminalKey(terminal, source: item.id)
        sshSessions[key] = alias
        if let control { trackSSH(control, key: key) }
        sshLinks.record(terminal, runtime: store.localRuntimeID, alias: alias, control: control)
      }
      let row = await install(terminal, on: item)
      if request == routeID { await select(row, sidebar: false) }
      return row
    } catch {
      if request == routeID { self.error = Self.words(for: error, else: "Couldn’t start the terminal") }
      await refreshTerminals(on: item)
      return nil
    }
  }

  private static let unknownSSHHost =
    "Add this host to ~/.ssh/config, or open a terminal in one of its worktrees"

  /// Lists a terminal that was just started here, ahead of the next poll.
  /// - Returns: Its row, in its worktree where it has one.
  func install(_ terminal: OrcaTerminal, on item: WorkspaceSource) async -> CompanionTarget {
    let store = item.session
    let epoch = store.connectionID
    inventoryTickets[item.id] = nil
    var list = inventory(item.id, epoch: epoch) ?? []
    list.removeAll { $0.id == terminal.id }
    list.append(terminal)
    inventories[item.id] = list
    inventoryEpochs[item.id] = epoch
    let scope = terminal.workspace
    if let origin = tree(item.id, scope) {
      _ = await store.loadProjectTabs(origin.workspace, replacing: true)
    }
    rebuild()
    if let origin = tree(item.id, scope),
      let tab = tabs(in: origin).first(where: { $0.terminal?.isSameProcess(as: terminal) == true })
    {
      return .worktree(source: item.id, key: scope, tab: tab.id)
    }
    return .terminal(host: hostFor(terminal, source: item.id), handle: terminal.id)
  }

  /// The terminals this connection listed itself, never those kept from before it dropped.
  func inventory(_ id: String, epoch: UUID) -> [OrcaTerminal]? {
    inventoryEpochs[id] == epoch ? inventories[id] : nil
  }

  func instance(_ target: CompanionTarget) -> (WorkspaceSource, OrcaTerminal)? {
    switch target {
    case .terminal(let place, let handle):
      guard let item = server(at: place),
        let tty = inventories[item.id]?.first(where: {
          $0.id == handle && hostFor($0, source: item.id) == place
        })
      else { return nil }
      return (item, tty)
    case .worktree(let id, let key, let tab?):
      guard let origin = tree(id, key),
        let tty = tabs(in: origin).first(where: { $0.id == tab })?.terminal
      else { return nil }
      return (origin.source, tty)
    default: return nil
    }
  }

  public func bindFiles() async {
    guard showingFiles, visible, !files.dirty, !files.saving, drawerPane == .files else { return }
    let route = routeID
    var service: WorkspaceExplorerService?
    if let workerView {
      if let host = source(workerView.source),
        let tree = host.session.navigation.catalog?.workspaces.first(where: { $0.id == workerView.workspace })
      {
        service = host.session.explorer(for: tree, source: host.id)
      }
    } else if let tty = terminalSelection, let source {
      if source.isLocal, let alias = sshSessions[terminalKey(tty, source: source.id)] {
        if let ssh = SSHFileTransport(alias: alias) {
          service = .init(transport: ssh, host: "ssh:" + alias, root: "~")
        }
      } else if let bot = source.session.bots.first(where: { $0.folderKey == tty.workspace }) {
        service = source.session.explorer(for: bot, source: source.id)
      } else if let workspace = source.session.navigation.catalog?.workspaces.first(where: {
        $0.id == tty.workspace
      }) {
        service = source.session.explorer(for: workspace, source: source.id)
      } else if let client = source.session.transport, tty.workspace == .floating {
        service = WorkspaceExplorerService(
          transport: OrcaFileClient(client, workspace: tty.workspace),
          host: source.session.transferHost ?? source.id,
          root: tty.workingDirectory ?? tty.workspace.worktree
        ).reached(by: source.session.transferDial(), in: tty.workspace)
      }
    } else if case .worktree(let id, let key, _) = selection, let row = tree(id, key) {
      service = row.source.session.explorer(for: row.workspace, source: id)
    } else if let drawer = drawerBot {
      service = drawer.source.session.explorer(for: drawer.bot, source: drawer.source.id)
    }
    let place = service?.place
    async let access: Void = readFileAccess(to: place)
    await files.bind(service)
    await access
    if service == nil, routeID == route, showingFiles { error = "File access unavailable" }
  }
}
