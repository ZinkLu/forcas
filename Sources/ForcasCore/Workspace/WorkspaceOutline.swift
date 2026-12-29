import Combine
import Foundation
import OrcaProtocol

/// Per-runtime disclosure and child lists. Selection lives separately in
/// WorkspaceNavigation, so a late list or status feed cannot open a branch.
@MainActor
public final class WorkspaceOutline: ObservableObject {
  public enum Node: Sendable, Hashable {
    case bot(String)
    case worktree(OrcaWorkspace.Key)
  }

  @Published public private(set) var expanded = Set<Node>()
  @Published public private(set) var chats: [String: [OrcaBotChatRow]] = [:] {
    didSet { chatsRevision &+= 1 }
  }
  private(set) var chatsRevision: UInt64 = 0
  @Published public private(set) var tabs: [OrcaWorkspace.Key: [OrcaWorkspaceTab]] = [:]
  @Published public private(set) var issues: [Node: String] = [:]
  private var tickets: [Node: UUID] = [:]
  /// Trees whose tabs were listed before a paired host dropped.
  private var keptTabs = Set<OrcaWorkspace.Key>()
  private var listNames = PendingChatNames()
  private var summaryNames = PendingChatNames()

  @discardableResult
  public func toggle(_ node: Node) -> Bool {
    if expanded.contains(node) {
      expanded.remove(node)
      tickets[node] = nil
      return false
    }
    expanded.insert(node)
    return true
  }

  func reveal(_ node: Node) {
    if !expanded.contains(node) { expanded.insert(node) }
  }

  func begin(_ node: Node, replacing: Bool) -> UUID? {
    if tickets[node] != nil && !replacing { return nil }
    let id = UUID()
    tickets[node] = id
    return id
  }

  func complete(_ node: Node, ticket: UUID) -> Bool {
    guard tickets[node] == ticket else { return false }
    tickets[node] = nil
    return !Task.isCancelled
  }

  func install(_ rows: [OrcaBotChatRow], botID: String) {
    tickets[.bot(botID)] = nil
    if chats[botID] != rows { chats[botID] = rows }
    setIssue(nil, for: .bot(botID))
  }

  func install(_ rows: [OrcaWorkspaceTab], tree: OrcaWorkspace.Key, issue: String? = nil) {
    tickets[.worktree(tree)] = nil
    keptTabs.remove(tree)
    if tabs[tree] != rows { tabs[tree] = rows }
    setIssue(issue, for: .worktree(tree))
  }

  func setIssue(_ text: String?, for node: Node) {
    if issues[node] != text { issues[node] = text }
  }

  /// A name can arrive without a status or a tab. Never use it to establish membership.
  func applyConversationNames(_ names: [String: String]) {
    guard !names.isEmpty else { return }
    for (bot, rows) in chats {
      let updated = WorkspaceTitles.applying(names, to: rows)
      if updated != rows {
        listNames.remember(names, in: rows)
        chats[bot] = updated
      }
    }
    for (tree, rows) in tabs where tree.host == "local" {
      let updated = WorkspaceTitles.applying(names, to: rows)
      if updated != rows {
        listNames.remember(names, in: rows.compactMap(\.chat))
        tabs[tree] = updated
      }
    }
  }

  func rememberSummaryNames(_ names: [String: String], in catalog: WorkspaceCatalog) {
    for tree in catalog.workspaces where tree.id.host == "local" && !tree.isFolder {
      summaryNames.remember(names, in: tree.sessions)
      if tabs[tree.id] == nil { listNames.remember(names, in: tree.sessions) }
    }
  }

  func mergingNames(_ catalog: WorkspaceCatalog) -> WorkspaceCatalog {
    guard !summaryNames.isEmpty else { return catalog }
    var updated = catalog
    let summaries = catalog.workspaces.lazy.filter { $0.id.host == "local" && !$0.isFolder }
    updated.applyConversationNames(summaryNames.corrections(for: summaries.flatMap(\.sessions)))
    return updated
  }

  func mergingNames(_ tabs: [OrcaWorkspaceTab]) -> [OrcaWorkspaceTab] {
    guard !listNames.isEmpty else { return tabs }
    return WorkspaceTitles.applying(listNames.corrections(for: tabs.compactMap(\.chat)), to: tabs)
  }

  fileprivate func mergingNames(_ rows: [OrcaBotChatRow]) -> [OrcaBotChatRow] {
    guard !listNames.isEmpty else { return rows }
    return WorkspaceTitles.applying(listNames.corrections(for: rows), to: rows)
  }

  /// A newer worktree index supersedes inactive tab snapshots only when
  /// membership changes. Update names in place so a rename never reopens a closed tab.
  func expireTabs(previous: WorkspaceCatalog?, next: WorkspaceCatalog, active: OrcaWorkspace.Key?) {
    guard let previous, !tabs.isEmpty else { return }
    let prior = Dictionary(uniqueKeysWithValues: previous.workspaces.map { ($0.id, $0.sessions) })
    for tree in next.workspaces where tree.id != active && tabs[tree.id] != nil {
      guard let old = prior[tree.id], Set(old.map(\.id)) == Set(tree.sessions.map(\.id)) else {
        tabs[tree.id] = nil
        setIssue(nil, for: .worktree(tree.id))
        continue
      }
      let before = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0.title ?? "") })
      var changes: [String: String] = [:]
      for row in tree.sessions where row.title != before[row.id] { changes[row.id] = row.title }
      if !changes.isEmpty, let rows = tabs[tree.id] {
        let updated = WorkspaceTitles.applying(changes, to: rows)
        if rows != updated {
          listNames.remember(changes, in: rows.compactMap(\.chat))
          tabs[tree.id] = updated
        }
      }
    }
  }

  func reconcile(bots: [OrcaBot]? = nil, trees: [OrcaWorkspace]? = nil) {
    let validBots = bots.map { Set($0.map(\.id)) }
    let validTrees = trees.map { Set($0.map(\.id)) }
    func removed(_ node: Node) -> Bool {
      switch node {
      case .bot(let id): return validBots?.contains(id) == false
      case .worktree(let key): return validTrees?.contains(key) == false
      }
    }
    for node in expanded.union(tickets.keys).union(issues.keys) where removed(node) {
      expanded.remove(node)
      tickets[node] = nil
      issues[node] = nil
    }
    if let validBots {
      for id in chats.keys where !validBots.contains(id) { chats[id] = nil }
    }
    if let validTrees {
      for key in tabs.keys where !validTrees.contains(key) { tabs[key] = nil }
    }
  }

  /// A paired host that dropped keeps its last known rows until it answers again.
  func invalidate(reset: Bool = false, keepingRows: Bool = false) {
    tickets.removeAll()
    listNames = PendingChatNames()
    summaryNames = PendingChatNames()
    keptTabs = keepingRows ? Set(tabs.keys) : []
    if !keepingRows {
      if !tabs.isEmpty { tabs = [:] }
      if !chats.isEmpty { chats = [:] }
    }
    if !issues.isEmpty { issues = [:] }
    if reset && !expanded.isEmpty { expanded = [] }
  }

  /// The first worktree index of a new connection is newer than any tabs kept from the last one.
  func expireKeptTabs() {
    guard !keptTabs.isEmpty else { return }
    tabs = tabs.filter { !keptTabs.contains($0.key) }
    keptTabs = []
  }
}

extension ForcasStore {
  @discardableResult
  public func loadBotChats(_ bot: OrcaBot, replacing: Bool = false) async -> [OrcaBotChatRow]? {
    let node = WorkspaceOutline.Node.bot(bot.id)
    guard bot.hostId == "local", connectionStatus.isConnected,
      bots.contains(where: {
        $0.id == bot.id && $0.hostId == bot.hostId && $0.folderWorkspaceId == bot.folderWorkspaceId
      })
    else { return nil }
    guard let client = transport, let request = outline.begin(node, replacing: replacing) else { return nil }
    let reply = try? await OrcaSidebarIndex.readBotChats(bot, on: client)
    guard outline.complete(node, ticket: request),
      bots.contains(where: {
        $0.id == bot.id && $0.hostId == bot.hostId && $0.folderWorkspaceId == bot.folderWorkspaceId
      })
    else { return nil }
    guard let reply else {
      outline.setIssue("Couldn’t load chats", for: node)
      return nil
    }
    let rows = outline.mergingNames(reply)
    outline.install(rows, botID: bot.id)
    if selectedBotId == bot.id, navigation.sidebar == .bots, activeBotChats != rows {
      let current = activeBotChats.first { $0.sessionID == activeSessionId }
      activeBotChats = rows
      if let current, creation == nil, !rows.contains(where: { $0.sessionID == current.sessionID }) {
        if let successor = rows.first(where: { $0.id == current.id && !$0.closed }),
          !workspaceSuspended, !Task.isCancelled
        {
          chatRedirects.send((current.sessionID, successor.sessionID))
          await selectChat(sessionId: successor.sessionID)
        } else {
          closeChatView()
        }
      }
    }
    return rows
  }

  @discardableResult
  public func loadProjectTabs(_ tree: OrcaWorkspace, replacing: Bool = false) async -> Bool {
    let node = WorkspaceOutline.Node.worktree(tree.id)
    guard let client = transport, connectionStatus.isConnected,
      navigation.catalog?.workspaces.contains(where: { $0.id == tree.id && !$0.isFolder }) == true
    else { return false }
    if let issue = navigation.routeIssue(for: tree.id) {
      outline.install([], tree: tree.id, issue: issue)
      return false
    }
    guard let request = outline.begin(node, replacing: replacing) else { return false }
    let result = await Self.readProjectTabs(tree, client: client)
    guard outline.complete(node, ticket: request), navigation.routeIssue(for: tree.id) == nil else {
      return false
    }
    // A partial answer cannot retire an unrelated composer or discard the last known tab list.
    if result.issue != nil, outline.tabs[tree.id] != nil {
      outline.setIssue(result.issue, for: node)
      return false
    }
    let rows = outline.mergingNames(result.rows)
    outline.install(rows, tree: tree.id, issue: result.issue)
    if navigation.sidebar == .projects, navigation.worktreeID == tree.id {
      if navigation.currentTabs != rows { navigation.currentTabs = rows }
      if navigation.sessionIssue != result.issue { navigation.sessionIssue = result.issue }
      reconcileSelection(in: rows, complete: result.issue == nil)
    }
    return true
  }

  private nonisolated static func readProjectTabs(
    _ tree: OrcaWorkspace, client: any OrcaUnaryRpcTransport
  ) async -> (rows: [OrcaWorkspaceTab], issue: String?) {
    async let tabs = try? client.call(
      method: "session.tabs.list", params: ["worktree": .string(tree.id.worktree)], timeoutSeconds: 5)
    async let processes = try? TerminalSession.list(client, workspace: tree.id)
    let snapshot = await tabs
    let listing: JSONValue?
    if snapshot.map(tree.acceptsTabSnapshot) == true {
      listing = nil
    } else {
      listing = try? await client.call(
        method: "agent.list", params: ["worktreeId": .string(tree.id.worktree)], timeoutSeconds: 5)
    }
    let terminals = await processes
    let rows = tree.tabs(snapshot: snapshot, agents: listing, terminals: terminals ?? [])
    let issue: String?
    if snapshot.map(tree.acceptsTabSnapshot) != true && listing?["agents"]?.arrayValue == nil {
      issue = terminals == nil ? "Couldn’t load tabs" : "Chat list unavailable"
    } else if listing?["truncated"]?.boolValue == true
      || snapshot.flatMap({ OrcaTabSnapshot($0, in: tree.id) })?.agentSessionsUnverifiable == true
    {
      issue = "Some sessions couldn’t be verified"
    } else if terminals == nil {
      issue = "Terminal list unavailable"
    } else {
      issue = nil
    }
    return (rows, issue)
  }

  /// A tree is a bounded sidebar summary. Never request journals to fill in missing statuses.
  func refreshBotIndex(ids: Set<String>? = nil) async {
    let epoch = connectionID
    await withTaskGroup(of: Void.self) { group in
      var running = 0
      for bot in bots where bot.hostId == "local" && ids?.contains(bot.id) != false {
        if running == 3 { await group.next() } else { running += 1 }
        guard !Task.isCancelled, epoch == connectionID else {
          group.cancelAll()
          return
        }
        group.addTask { [weak self] in
          if !Task.isCancelled { await self?.loadBotChats(bot) }
        }
      }
    }
  }

  /// Limit fan-out per runtime. A slow peer never owns another host’s queue.
  public func refreshChildren(_ sidebar: WorkspaceNavigation.Sidebar) async {
    guard connectionStatus.isConnected else { return }
    let nodes = outline.expanded.filter { node in
      switch node {
      case .bot: return sidebar == .bots
      case .worktree: return sidebar == .projects
      }
    }
    await withTaskGroup(of: Void.self) { group in
      var pending = 0
      for node in nodes {
        if pending == 3 { await group.next() } else { pending += 1 }
        guard !Task.isCancelled else { break }
        group.addTask { [weak self] in await self?.refreshChild(node) }
      }
    }
  }

  public func refreshChild(_ node: WorkspaceOutline.Node) async {
    guard outline.expanded.contains(node), !Task.isCancelled else { return }
    switch node {
    case .bot(let id):
      if let bot = bots.first(where: { $0.id == id }) { await loadBotChats(bot) }
    case .worktree(let key):
      if let tree = navigation.catalog?.workspaces.first(where: { $0.id == key }) {
        await loadProjectTabs(tree)
      }
    }
  }
}
