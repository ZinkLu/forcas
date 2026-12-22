import Foundation
import OrcaProtocol

public struct WorkspaceNavigation: Sendable, Equatable {
  public enum Sidebar: String, CaseIterable, Sendable {
    case bots = "Bots"
    case projects = "Projects"
  }
  public enum Surface: Sendable { case gui, terminal }

  public internal(set) var sidebar: Sidebar = .bots
  public var surface: Surface { terminalTab == nil ? .gui : .terminal }
  public internal(set) var terminalTab: OrcaWorkspaceTab?
  public internal(set) var terminalIssue: String?
  public internal(set) var terminalVisit: UInt64 = 0
  public internal(set) var currentTabs: [OrcaWorkspaceTab] = []
  public internal(set) var catalog: WorkspaceCatalog?
  public internal(set) var projectID: String?
  public internal(set) var worktreeID: OrcaWorkspace.Key?
  public internal(set) var error: String?
  public internal(set) var sessionIssue: String?
  public internal(set) var loading = false
  var lastTab: [OrcaWorkspace.Key: OrcaWorkspaceTab] = [:]
  // Each paired runtime reports its own worktrees as "local". A nested execution
  // host is a different namespace. Its bare worktree/session IDs are unsafe here.
  var routeIssue: String? {
    routeRestriction?.message
  }

  var routeRestriction: ChatRestriction? {
    guard sidebar == .projects, let id = worktreeID else { return nil }
    return routeRestriction(for: id)
  }

  func routeIssue(for id: OrcaWorkspace.Key) -> String? {
    routeRestriction(for: id)?.message
  }

  private func routeRestriction(for id: OrcaWorkspace.Key) -> ChatRestriction? {
    guard id.host == "local" else { return .foreignWorktree }
    if catalog?.workspaces.contains(where: { $0.id.worktree == id.worktree && $0.id.host != id.host }) == true
    {
      return .ambiguousWorktree
    }
    return nil
  }

  public var projectChats: [OrcaBotChatRow] {
    guard routeIssue == nil else { return [] }
    return currentTabs.compactMap(\.chat)
  }
  var lastBot: String?
  var botSession: [String: String] = [:]

  public var project: OrcaProject? { catalog?.projects.first { $0.id == projectID } }
  public var worktree: OrcaWorkspace? { project?.workspaces.first { $0.id == worktreeID } }

  public init() {}
}

extension ForcasStore {
  public var focusedWorkspace: OrcaWorkspace? {
    if let guest { return navigation.catalog?.workspaces.first { $0.id == guest.workspace } }
    if navigation.sidebar == .projects { return navigation.worktree }
    guard let bot = selectedBot else { return nil }
    return navigation.catalog?.workspace(for: bot)
  }

  public var fileScope: FileScope? {
    guard connectionStatus.isConnected, let workspace = focusedWorkspace else { return nil }
    return FileScope(workspace: workspace, runtimeIsLocal: runtimeIsLocal)
  }

  func scheduleCatalogRefresh(metadata: Bool) {
    if catalogRefresh != nil && !metadata { return }
    catalogRefresh?.cancel()
    catalogRefresh = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
      guard let self else { return }
      catalogRefresh = nil
      await reloadWorkspaces(metadata: metadata)
    }
  }

  private nonisolated static func readCatalog(
    _ client: any OrcaUnaryRpcTransport, index: WorktreeIndex,
    projects: JSONValue?, repos: JSONValue?, metadata: Bool, previous: WorkspaceCatalog?
  ) async throws -> (WorktreeIndex, JSONValue?, JSONValue?, WorkspaceCatalog) {
    let params: [String: JSONValue] = repos?["snapshotId"].map { ["afterSnapshotId": $0] } ?? [:]
    async let names = metadata ? try? client.call(method: "project.list", timeoutSeconds: 6) : nil
    async let icons =
      metadata ? try? client.call(method: "repo.list", params: params, timeoutSeconds: 6) : nil
    var base = index
    let next = try await client.call(method: "worktree.ps", params: base.parameters, timeoutSeconds: 8)
    do { try base.apply(next) } catch {
      guard index.result != nil else { throw error }
      try Task.checkCancellation()
      base = WorktreeIndex()
      try base.apply(await client.call(method: "worktree.ps", params: base.parameters, timeoutSeconds: 8))
    }
    let (nameData, iconData) = await (names, icons)
    try Task.checkCancellation()
    let p = nameData?["projects"]?.arrayValue == nil ? projects : nameData
    let r = iconData?["repos"]?.arrayValue == nil ? repos : iconData
    if let previous, !previous.truncated, next["unchanged"] == true, p == projects, r == repos,
      index.result?["truncated"] != true
    {
      return (base, p, r, previous)
    }
    guard let rows = base.result else { throw OrcaRpcError.invalidResponse }
    return (base, p, r, WorkspaceCatalog(projects: p, processes: rows, repositories: r))
  }

  public func reloadWorkspaces(metadata: Bool = true) async {
    guard let client = transport, connectionStatus.isConnected, !Task.isCancelled else { return }
    guard metadata || !navigation.loading else { return }
    let request = UUID()
    catalogRequest = request
    if navigation.catalog == nil { navigation.loading = true }
    defer { if request == catalogRequest && navigation.loading { navigation.loading = false } }
    do {
      let (index, names, repos, catalog) = try await Self.readCatalog(
        client, index: catalogIndex, projects: projectMetadata, repos: repoMetadata, metadata: metadata,
        previous: navigation.catalog)
      guard request == catalogRequest, !Task.isCancelled else { return }
      let named = names != nil
      catalogIndex = index
      projectMetadata = names
      repoMetadata = repos
      if catalog.truncated, navigation.catalog != nil {
        navigation.error = "Some worktrees were omitted by Orca."
        return
      }
      outline.expireKeptTabs()
      if navigation.catalog != catalog {
        if drivesSidebar {
          let active = !workspaceSuspended && navigation.sidebar == .projects ? navigation.worktreeID : nil
          outline.expireTabs(previous: navigation.catalog, next: catalog, active: active)
        }
        navigation.catalog = catalog
        outline.reconcile(trees: catalog.workspaces)
        let keys = Set(catalog.workspaces.map(\.id))
        navigation.lastTab = navigation.lastTab.filter { keys.contains($0.key) }
      }
      resolveProjectArtwork(catalog)
      let problem: String? =
        catalog.truncated
        ? "Some worktrees were omitted by Orca."
        : (!named ? "Project names unavailable" : nil)
      if navigation.error != problem { navigation.error = problem }
      if navigation.sidebar == .projects, navigation.worktreeID != nil, navigation.worktree == nil {
        closeChatView()
        navigation.worktreeID = nil
      } else if navigation.routeIssue != nil {
        closeChatView()
      }
    } catch {
      guard request == catalogRequest, !Task.isCancelled else { return }
      if navigation.error != "Couldn’t load workspaces" { navigation.error = "Couldn’t load workspaces" }
    }
  }

  public func showSidebar(_ sidebar: WorkspaceNavigation.Sidebar) async {
    guard sidebar != navigation.sidebar else { return }
    closeChatView()
    navigation.sidebar = sidebar
    if sidebar == .bots {
      if let bot = bots.first(where: { $0.id == navigation.lastBot }),
        let remembered = navigation.botSession[bot.id]
      {
        await openBotChat(bot, selecting: remembered, reveal: false)
      }
    } else if let project = navigation.project, let tree = navigation.worktree {
      let remembered = navigation.lastTab[tree.id]
      guard focusProject(project, worktree: tree), navigation.routeIssue == nil else { return }
      let selection = selectionID
      guard await loadProjectTabs(tree, replacing: true), selection == selectionID, !workspaceSuspended,
        let remembered, navigation.sidebar == .projects, navigation.worktreeID == tree.id,
        activeSessionId == nil, navigation.terminalTab == nil, creation == nil,
        let current = navigation.currentTabs.first(where: { $0.id == remembered.id })
      else { return }
      let sameProcess = remembered.terminal.map { old in current.terminal?.isSameProcess(as: old) == true }
      if remembered.isTerminal && sameProcess != true {
        navigation.terminalTab = remembered
        navigation.terminalIssue = "Terminal changed. Select its tab again."
        return
      }
      guard current.isTerminal == remembered.isTerminal, current.chat?.id == remembered.chat?.id else {
        return
      }
      await selectTab(current, in: tree, project: project)
    } else if navigation.catalog == nil {
      await reloadWorkspaces()
    }
  }

  /// Select a worktree context (files or chat creation), never an arbitrary child.
  @discardableResult
  func focusProject(_ project: OrcaProject, worktree tree: OrcaWorkspace) -> Bool {
    guard connectionStatus.isConnected,
      let project = navigation.catalog?.projects.first(where: { $0.id == project.id }),
      let current = project.workspaces.first(where: { $0.id == tree.id && $0.repoId == tree.repoId })
    else { return false }
    prepareWorkspaceSelection()
    closeChatView()
    navigation.sidebar = .projects
    navigation.projectID = project.id
    navigation.worktreeID = current.id
    navigation.currentTabs = outline.tabs[current.id] ?? []
    navigation.sessionIssue = outline.issues[.worktree(current.id)]
    return true
  }

  public func openProject(_ project: OrcaProject, worktree tree: OrcaWorkspace) async {
    guard focusProject(project, worktree: tree), navigation.routeIssue == nil else { return }
    await loadProjectTabs(tree, replacing: true)
  }

  /// A button captured by a previous render must still refer to this exact
  /// worktree and PTY incarnation. An unrelated replacement is never selected.
  public func selectTab(_ tab: OrcaWorkspaceTab, in tree: OrcaWorkspace, project: OrcaProject) async {
    guard navigation.routeIssue(for: tree.id) == nil,
      let current = outline.tabs[tree.id]?.first(where: { $0.id == tab.id }),
      current.terminal == tab.terminal, current.chat?.id == tab.chat?.id, current.isTerminal == tab.isTerminal
    else { return }
    let same =
      !workspaceSuspended && navigation.sidebar == .projects && navigation.worktreeID == tree.id
      && navigation.projectID == project.id && creation == nil
    if same, let sid = current.chat?.id, sid == activeSessionId { return }
    if same, current.isTerminal, navigation.terminalTab == current,
      navigation.terminalIssue == nil, terminal.issue == nil
    {
      return
    }
    guard focusProject(project, worktree: tree) else { return }
    navigation.lastTab[tree.id] = current
    switch current.content {
    case .chat(let row): await selectChat(sessionId: row.id)
    case .terminal(let tty):
      navigation.terminalVisit &+= 1
      navigation.terminalTab = current
      if tty == nil {
        navigation.terminalIssue = "Terminal unavailable. Refresh to retry."
      } else if tty?.connected == false {
        navigation.terminalIssue = "Terminal disconnected"
      }
    }
  }

  func reconcileSelection(in rows: [OrcaWorkspaceTab], complete: Bool) {
    guard creation == nil, guest == nil else { return }
    if let selected = navigation.terminalTab {
      let current = rows.first { $0.id == selected.id }
      if current == selected { return }
      if let current, let tty = current.terminal, let old = selected.terminal,
        tty.isSameProcess(as: old), tty.connected
      {
        navigation.terminalTab = current
        return
      }
      terminal.unbind()
      navigation.terminalIssue =
        current == nil
        ? "Terminal unavailable" : "Terminal changed. Select its tab again."
    } else if complete, let activeSessionId,
      !rows.contains(where: { $0.chat?.id == activeSessionId })
    {
      closeChatView()
      navigation.currentTabs = rows
      lastErrorMessage = "Chat no longer available"
    }
  }

  func rememberSession(_ session: String) {
    if navigation.sidebar == .bots, let bot = selectedBotId {
      navigation.botSession[bot] = session
    } else if navigation.sidebar == .projects, let tree = navigation.worktreeID,
      let tab = navigation.currentTabs.first(where: { $0.chat?.id == session })
    {
      navigation.lastTab[tree] = tab
    }
  }
}
