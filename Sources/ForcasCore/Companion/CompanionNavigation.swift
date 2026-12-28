import Foundation
import OrcaProtocol

extension CompanionStore {
  /// Reveal the existing route without suspending its session or reclaiming its retained empty group.
  /// - Returns: The row to scroll to. That is the Bot's own one for its Main Chat, folded or not.
  public func revealSelectionInSidebar() -> CompanionTarget? {
    guard let selection, let group else { return nil }
    if minimal {
      minimal = false
      preferences.save(false, key: "companion.minimal")
    }
    if mode != selection.page { mode = selection.page }
    if group.carries(selection) { return group.id }
    if collapsed.contains(group.id) { collapsed.remove(group.id) }
    if case .worktree(let source, let key, _) = selection {
      let branch = CompanionTarget.worktree(source: source, key: key, tab: nil)
      if collapsed.contains(branch) { collapsed.remove(branch) }
    }
    return selection
  }

  public var canNavigate: Bool {
    if files.saving {
      error = "Saving file"
      return false
    }
    if files.dirty {
      error = "Save or discard file changes"
      return false
    }
    return true
  }

  public func changeMode(_ next: CompanionMode) async {
    guard canNavigate else { return }
    sidebarAction()
    if mode == next { return }
    routeID = UUID()
    opening = nil
    previewReturn = nil
    leaveWorker()
    session.cancelCreation()
    session.suspendWorkspace()
    mode = next
    selection = nil
    terminalSelection = nil
    if drawerVisible { showingFiles = false }
    files.unbind()
    if let last = previous[next], snapshot.row(last) != nil, !isOffline(last) {
      await select(last, sidebar: false)
    } else if let first = snapshot.groups(next).first(where: { !isOffline($0.id) }) {
      let target = first.entries.first { !isOffline($0.id) }?.id ?? first.id
      await select(target, sidebar: false)
    }
    if next == .term || next == .projects { await refreshTerminals(includeHosts: next == .term) }
  }

  public func toggle(_ id: CompanionTarget) async {
    sidebarAction()
    if collapsed.remove(id) != nil {
      await loadChildren(id)
    } else {
      collapsed.insert(id)
    }
  }

  public func loadChildren(_ target: CompanionTarget) async {
    switch target {
    case .bot(let sourceID, let id, _):
      guard let item = source(sourceID), let bot = item.session.bots.first(where: { $0.id == id }) else {
        return
      }
      item.session.outline.reveal(.bot(id))
      _ = await item.session.loadBotChats(bot)
    case .project:
      // Worktrees and their active sessions already came from worktree.ps; inspect any
      // uninspected terminals so expanded projects and rail popovers show live program icons.
      await inspectTerminals(in: target)
    case .worktree(let id, let key, _):
      if let row = tree(id, key) {
        row.source.session.outline.reveal(.worktree(key))
        _ = await row.source.session.loadProjectTabs(row.workspace)
      }
      await inspectTerminals(in: target)
    case .host:
      await inspectTerminals(in: target)
    default: break
    }
    rebuild()
  }

  private func validate(_ read: @escaping @MainActor () async -> Bool) async -> Bool {
    let task = Task { await read() }
    validationTask = task
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  public func select(_ target: CompanionTarget, sidebar: Bool = true) async {
    guard canNavigate, !Task.isCancelled, !refuses(target) else { return }
    switch target {
    case .bot(let sourceID, let id, _):
      guard let host = source(sourceID), host.available, host.session.connectionStatus.isConnected,
        host.session.bots.contains(where: { $0.id == id && $0.hostId == "local" })
      else { return }
    case .worktree(let sourceID, let key, _):
      guard let row = tree(sourceID, key), row.source.session.navigation.routeIssue(for: key) == nil else {
        error = "Workspace unavailable"
        return
      }
    case .terminal:
      guard instance(target) != nil else {
        error = "Terminal unavailable"
        return
      }
    default: break
    }
    let parent = snapshot.parent(target)
    if sidebar { sidebarAction() }
    if target == selection, target.isLeaf, files.document != nil, workerView == nil {
      dismissPreview()
      return
    }
    if target == selection, target.isLeaf, !session.workspaceSuspended, files.document == nil,
      !target.isTerminal, workerView == nil
    {
      return
    }
    let request = UUID()
    routeID = request
    opening = request
    defer {
      if opening == request {
        opening = nil
        validationTask = nil
        reconcileRoute()
      }
    }
    previewReturn = nil
    leaveWorker()
    session.suspendWorkspace()
    if mode != target.page, drawerVisible { showingFiles = false }
    mode = target.page
    files.unbind()
    error = nil
    session.cancelCreation()
    selection = target
    previous[mode] = target
    stickyMemory.recordVisibleSelection(target)
    // A Bot's row carries the selection of its Main Chat, folded or not.
    if let parent, target.mode != .bots || !parent.carries(target) { collapsed.remove(parent.id) }
    terminalSelection = nil
    var actual = target
    switch target {
    case .bot(let sourceID, let id, let wanted):
      guard let item = source(sourceID) else { return }
      let store = item.session
      // Owner-only item reads need a paired connection. Upgrading clears the chat index,
      // so do it before validating the requested chat or starting its question reads.
      if case .liveUnix = store.connectionStatus {
        await store.upgradeLocalToLiveStream(persist: false)
      }
      if showingFiles { await store.botItems.prepare() }
      guard request == routeID, !Task.isCancelled,
        let bot = store.bots.first(where: { $0.id == id && $0.hostId == "local" })
      else { return }
      store.outline.reveal(.bot(id))
      func listed(_ chat: String?) -> Bool {
        store.outline.chats[id]?.contains { $0.sessionID == chat } == true
      }
      if !listed(wanted ?? store.mainChat(of: id)) {
        _ = await validate { await store.loadBotChats(bot, replacing: true) != nil }
      }
      guard request == routeID, !Task.isCancelled else { return }
      // The Bot itself stands for its Main Chat. An old host may not say which one that is.
      let chat = wanted ?? store.mainChat(of: id).flatMap { listed($0) ? $0 : nil }
      guard chat == nil || listed(chat) else {
        selection = nil
        previous[mode] = nil
        error = "Chat no longer available"
        return
      }
      await directory.open(bot, on: item, selecting: chat, preferActivity: chat == nil)
      if let sessionID = store.activeSessionId, store.selectedBotId == id {
        actual = .bot(source: sourceID, bot: id, chat: sessionID)
      }
    case .project:
      guard request == routeID else { return }
      if let row = snapshot.parent(target)?.leaves.first(where: { !isOffline($0.id) }) {
        await select(row.id, sidebar: false)
        return
      }
      if let first = destinations(for: target).first {
        await select(first.id, sidebar: false)
        return
      }
      session.closeChatView()
    case .worktree(let id, let key, let tabID):
      guard let row = tree(id, key), directory.activate(row.source) else { return }
      let store = row.source.session
      store.outline.reveal(.worktree(key))
      if let tabID {
        if target.isTerminal, case .liveUnix = store.connectionStatus {
          await store.upgradeLocalToLiveStream(persist: false)
        }
        guard request == routeID, !Task.isCancelled else { return }
        if store.drivesSidebar || store.outline.tabs[key]?.contains(where: { $0.id == tabID }) != true {
          let valid = await validate { await store.loadProjectTabs(row.workspace, replacing: true) }
          guard request == routeID, !Task.isCancelled else { return }
          if !valid {
            error = "Session unavailable"
            return
          }
        }
        guard request == routeID, !Task.isCancelled else { return }
        guard let tab = store.outline.tabs[key]?.first(where: { $0.id == tabID }) else {
          error = "Session unavailable"
          return
        }
        if tab.isTerminal, store.wsClient == nil {
          error = "Live terminal connection unavailable"
          return
        }
        await directory.open(tab, in: row)
        if request == routeID { terminalSelection = tab.terminal }
      } else {
        await directory.showTabs(in: row)
      }
    case .terminal:
      guard let (item, tty) = instance(target) else {
        error = "Terminal unavailable"
        return
      }
      let store = item.session
      if case .liveUnix = store.connectionStatus {
        await store.upgradeLocalToLiveStream(persist: false)
      }
      guard request == routeID, !Task.isCancelled, directory.activate(item) else { return }
      guard store.wsClient != nil else {
        error = "Live terminal connection unavailable"
        return
      }
      store.prepareWorkspaceSelection()
      store.closeChatView()
      terminalSelection = tty
    case .host:
      session.suspendWorkspace()
      session.closeChatView()
    }
    guard request == routeID, !Task.isCancelled else { return }
    selection = actual
    previous[mode] = actual
    stickyMemory.recordVisibleSelection(actual)
    if let id = actual.session, let source {
      if visible, files.document == nil, session.activeSessionId == id, session.chatReady {
        let stamp = max(
          source.session.sessionStatuses[id]?.updatedAt ?? 0, snapshot.row(actual)?.updated ?? 0)
        reads.open(chatKey(source: source.id, chat: id), at: stamp)
      }
    }
    rebuild()
    observeProjectTabs()
    if drawerVisible, files.document == nil { await bindFiles() }
  }

  /// Only authoritative removal consumes a selection. An offline source, a partial
  /// tab answer, or an index in flight leaves the draft and return target alone.
  func reconcileRoute() {
    guard !busy, opening == nil, let target = selection, !files.dirty, !files.saving else { return }
    let retired: Bool
    switch target {
    case .bot(let id, let bot, let chat):
      if let host = source(id) {
        guard host.session.connectionStatus.isConnected else { return }
        if let chat, let rows = host.session.outline.chats[bot] {
          retired = !rows.contains { $0.sessionID == chat }
        } else {
          retired = !host.session.bots.contains { $0.id == bot }
        }
      } else {
        retired = true
      }
    case .worktree(let id, let key, let tab):
      if let host = source(id) {
        guard host.session.connectionStatus.isConnected, let catalog = host.session.navigation.catalog,
          !catalog.truncated
        else { return }
        if !catalog.workspaces.contains(where: { $0.id == key }) {
          retired = true
        } else if target.isTerminal, let chosen = terminalSelection,
          inventoryEpochs[id] == host.session.connectionID, let list = inventories[id]
        {
          retired = !list.contains(where: { $0.isSameProcess(as: chosen) })
        } else if let tab, let tabs = host.session.outline.tabs[key],
          host.session.outline.issues[.worktree(key)] == nil
        {
          retired = !tabs.contains { $0.id == tab && (!$0.isTerminal || $0.terminal?.connected == true) }
        } else {
          retired = false
        }
      } else {
        retired = true
      }
    case .terminal(let place, _):
      guard let item = server(at: place), inventoryEpochs[item.id] == item.session.connectionID,
        let chosen = terminalSelection
      else { return }
      retired = instance(target)?.1.isSameProcess(as: chosen) != true
    case .project, .host: retired = false
    }
    guard retired else { return }
    retireRoute()
  }

  func retireRoute() {
    routeID = UUID()
    opening = nil
    leaveWorker()
    previous[mode] = nil
    previewReturn = nil
    terminalSelection = nil
    selection = nil
    showingFiles = false
    files.unbind()
    session.closeChatView()
  }

  @discardableResult
  public func close(_ target: CompanionTarget) async -> Bool {
    guard !busy, canNavigate, canClose(target), !refuses(target) else { return false }
    let original = snapshot.parent(target)
    let before = selection
    let retained: CompanionTarget?
    switch target {
    case .terminal where target.page == .bots: retained = original.map { $0.main?.id ?? $0.id }
    // The sidebar has no row for a folder where nothing runs.
    case .terminal(let place, _): retained = target.isInFolder ? nil : .host(place)
    case .worktree(let id, let key, _): retained = .worktree(source: id, key: key, tab: nil)
    case .bot(let id, let bot, _):
      retained = .bot(source: id, bot: bot, chat: source(id)?.session.mainChat(of: bot))
    default: retained = nil
    }
    let generation = retention.sidebarAction()
    busy = true
    guard let canUndo = await shut(target) else {
      busy = false
      return false
    }
    if let key = target.groupKey {
      let remaining = original?.leaves.filter { $0.id != target && $0.id.groupKey == key }.count ?? 0
      retention.didClose(key, remaining: remaining, action: generation)
    }
    rebuild()
    let wasOpen = before == target && selection == target
    let notice = ClosedChat(target, canUndo: canUndo, wasOpen: wasOpen)
    announce(notice)
    // Undo need not wait until the next chat is open.
    busy = false
    if wasOpen {
      routeID = UUID()
      opening = nil
      leaveWorker()
      previewReturn = nil
      session.closeChatView()
      selection = nil
      previous[mode] = nil
      files.unbind()
      showingFiles = false
      if generation == retention.generation {
        let siblings = original?.leaves.filter { $0.id != target && $0.id.groupKey == target.groupKey } ?? []
        if target.page == .bots, let retained {
          await select(retained, sidebar: false)
        } else if let first = siblings.first {
          await select(first.id, sidebar: false)
        } else if let retained {
          selection = retained
        }
      }
      if closedChat?.id == notice.id { closedChat?.successor = selection }
    }
    return true
  }

  /// Orca already closed this terminal, individually or with its Bot's folder workspace.
  func forgetTerminal(_ terminal: OrcaTerminal, on item: WorkspaceSource) {
    inventoryTickets[item.id] = nil
    sshLinks.forget(terminal, runtime: item.session.localRuntimeID)
    inventories[item.id]?.removeAll { $0.isSameProcess(as: terminal) }
    let key = terminalKey(terminal, source: item.id)
    forgetSSH(key)
    commandInfo[key] = nil
    if let current = terminalSelection, current.isSameProcess(as: terminal), item.session === session {
      item.session.terminal.unbind()
      terminalSelection = nil
    }
    if let rows = item.session.outline.tabs[terminal.workspace] {
      item.session.outline.install(
        rows.filter { $0.terminal?.isSameProcess(as: terminal) != true }, tree: terminal.workspace)
    }
  }

  /// Closes it on its host.
  /// - Returns: Whether Orca can bring it back. Nil when it is still there.
  private func shut(_ target: CompanionTarget) async -> Bool? {
    error = nil
    var canUndo = false
    do {
      if let (item, terminal) = instance(target), let client = item.session.transport {
        let epoch = item.session.connectionID
        try await CompanionRPC(client).close(terminal)
        guard item.session.connectionID == epoch else { return nil }
        forgetTerminal(terminal, on: item)
      } else if let chat = target.session {
        switch target {
        case .bot(let sourceID, let id, _):
          guard let store = source(sourceID)?.session, let client = store.transport,
            let rows = store.outline.chats[id], rows.contains(where: { $0.sessionID == chat })
          else { return nil }
          let epoch = store.connectionID
          let folder = store.bots.first { $0.id == id }?.folderKey
          canUndo = try await CompanionRPC(client).closeBotChat(chat, in: folder)
          guard epoch == store.connectionID else { return nil }
          store.forgetBotChat(chat, bot: id)
        case .worktree(let id, let key, _):
          guard let row = tree(id, key), let client = row.source.session.transport else { return nil }
          let store = row.source.session
          let epoch = store.connectionID
          canUndo = try await CompanionRPC(client).closeChat(chat, in: row.workspace)
          guard epoch == store.connectionID else { return nil }
          store.forgetProjectChat(chat, in: key)
        default: return nil
        }
      } else {
        return nil
      }
    } catch CompanionRPC.TabError.unverified {
      error = "Couldn’t verify this chat tab"
      return nil
    } catch {
      self.error = target.isTerminal ? "Couldn’t close this terminal" : "Couldn’t close this chat"
      return nil
    }
    return canUndo
  }
}

extension ForcasStore {
  /// A tab close can finish after a switch. Only update the lists that owned it.
  func forgetBotChat(_ session: String, bot: String) {
    if sessionStatuses[session]?.keepRunningOnClose != true { sessionStatuses.removeValue(forKey: session) }
    outline.install((outline.chats[bot] ?? []).filter { $0.sessionID != session }, botID: bot)
    if selectedBotId == bot { activeBotChats.removeAll { $0.sessionID == session } }
  }

  func forgetProjectChat(_ session: String, in key: OrcaWorkspace.Key) {
    if sessionStatuses[session]?.workspaceId == key.worktree,
      sessionStatuses[session]?.keepRunningOnClose != true
    {
      sessionStatuses.removeValue(forKey: session)
    }
    outline.install((outline.tabs[key] ?? []).filter { $0.id != .chat(session) }, tree: key)
    if navigation.worktreeID == key { navigation.currentTabs.removeAll { $0.id == .chat(session) } }
  }
}
