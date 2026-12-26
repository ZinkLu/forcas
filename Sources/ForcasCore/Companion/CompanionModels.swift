import Foundation
import OrcaProtocol

public enum CompanionActivity: Int, Comparable, Sendable {
  case idle, unread, working, needsYou
  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
  public init(status: OrcaSessionActivityState?, unread: Bool) {
    switch status {
    case .attention: self = .needsYou
    case .working: self = .working
    default: self = unread ? .unread : .idle
    }
  }
}

public enum CompanionIcon: Sendable, Equatable {
  case asset(String)
  case registryAgent(String)

  public static func harness(_ id: String?) -> Self {
    if let name = CommandIcons.agent(id) { return .asset(name) }
    if let id, let key = CommandIcons.registryID(id) { return .registryAgent(key) }
    return .asset("chat-bubble")
  }

  case symbol(String)
  case bot(data: Data?, avatar: String?, color: String)
  case project(icon: OrcaProjectIcon?, color: String?)
  case host(local: Bool)
}

public enum CompanionTarget: Hashable, Sendable {
  case bot(source: String, bot: String, chat: String?)
  case project(source: String, id: String)
  case worktree(source: String, key: OrcaWorkspace.Key, tab: OrcaWorkspaceTab.Key?)
  /// Also a folder that has nothing but terminals.
  case host(String)
  /// `host` is the place that lists it: a host, a Bot or a folder.
  case terminal(host: String, handle: String)

  /// How it works. `page` says where it stands.
  public var mode: CompanionMode {
    switch self {
    case .bot: .bots
    case .project, .worktree: .projects
    case .host, .terminal: .term
    }
  }

  public var groupKey: GroupRetention.Key? {
    switch self {
    case .worktree(let source, let key, _): .worktree(source: source, host: key.host, id: key.worktree)
    case .host(let id), .terminal(let id, _): isInFolder ? nil : .host(id)
    default: nil
    }
  }

  public var session: String? {
    switch self {
    case .bot(_, _, let chat): chat
    case .worktree(_, _, .chat(let id)): id
    default: nil
    }
  }

  /// The Bot group header target (`.bot(source:bot:chat: nil)`) for any Bot target.
  public var botHeader: CompanionTarget? {
    if case .bot(let source, let bot, _) = self { return .bot(source: source, bot: bot, chat: nil) }
    return nil
  }

  public var isLeaf: Bool {
    switch self {
    case .bot(_, _, .some), .worktree(_, _, .some), .terminal: true
    default: false
    }
  }
  public var isTerminal: Bool {
    switch self {
    case .terminal: true
    case .worktree(_, _, let tab): if case .chat = tab { false } else { tab != nil }
    default: false
    }
  }

  /// The workspace source that issued this ID. Host IDs append their execution host after a bar,
  /// and SSH aliases match no source.
  var owner: String {
    switch self {
    case .bot(let id, _, _), .project(let id, _), .worktree(let id, _, _): id
    case .host(let id), .terminal(let id, _): String(id.prefix { $0 != "|" })
    }
  }
}

/// A Bot's folder is no worktree, and neither is one that was opened without Git. The ID of such a place is
/// built like the one of a host behind a source: `source|bot:id` or `source|folder:id`.
extension CompanionTarget {
  static func place(bot: String, on source: String) -> String { source + "|bot:" + bot }

  static func place(folder key: OrcaWorkspace.Key, on source: String) -> String {
    source + "|" + key.worktree + (key.host == "local" ? "" : "|" + key.host)
  }

  /// The page that lists it. A folder with terminals works like a host, but stands with the projects, and
  /// the terminals of a Bot stand below the Bot.
  var page: CompanionMode {
    switch self {
    case .host(let place), .terminal(let place, _):
      let rest = place.drop { $0 != "|" }.dropFirst()
      return rest.hasPrefix("bot:") ? .bots : rest.hasPrefix("folder:") ? .projects : .term
    default: return mode
    }
  }

  /// Whether it is such a folder, or a terminal in one or in a Bot's.
  var isInFolder: Bool { page != mode }
}

public struct CompanionRow: Identifiable, Equatable, Sendable {
  public let id: CompanionTarget
  public let title: String
  public let icon: CompanionIcon
  public let activity: CompanionActivity
  public let updated: Double
  public let agent: String?
  public init(
    _ id: CompanionTarget, title: String, icon: CompanionIcon, activity: CompanionActivity = .idle,
    updated: Double = 0, agent: String? = nil
  ) {
    self.id = id
    self.title = title
    self.icon = icon
    self.activity = activity
    self.updated = updated
    self.agent = agent
  }
}

public struct CompanionBranch: Identifiable, Equatable, Sendable {
  public let id: CompanionTarget
  public let title: String
  public let baseBranch: OrcaBranch?
  public let host: String
  /// True when the host badge should display (remote host, or local disambiguating a same-named remote sibling).
  public let showsHost: Bool
  public let rail: Int
  public let isMain: Bool
  public let isPinned: Bool
  /// True when `title` is a Git branch / slug (SF Mono); false for human display names (SF Pro).
  public let isBranchTitle: Bool
  public let pullRequest: OrcaLinkedPR?
  /// Nesting depth within the project's worktree hierarchy (0 = root, 1+ = child worktree).
  public let depth: Int
  /// Parent worktree target when nested beneath a sibling worktree in the same project.
  public let parentID: CompanionTarget?
  /// Nested child worktrees belonging to this worktree.
  public let children: [CompanionBranch]
  public let updated: Double
  public let rows: [CompanionRow]

  /// All direct and descendant session/terminal rows in preorder.
  public var allRows: [CompanionRow] { rows + children.flatMap(\.allRows) }

  /// This worktree followed by all nested descendant worktrees in preorder.
  public var allBranches: [CompanionBranch] { [self] + children.flatMap(\.allBranches) }

  public var hasSessions: Bool { !rows.isEmpty || children.contains(where: \.hasSessions) }
  public var isEmpty: Bool { rows.isEmpty && children.isEmpty }
  public var sessionCount: Int { allRows.count }

  /// Highest non-terminal activity rolled up across direct sessions and nested children.
  public var activity: CompanionActivity {
    allRows.lazy.filter { !$0.id.isTerminal }.map(\.activity).max() ?? .idle
  }

  /// Whether this worktree or any of its rows/children carries `selection`.
  public func carries(_ selection: CompanionTarget?) -> Bool {
    guard let selection else { return false }
    if selection == id { return true }
    if rows.contains(where: { $0.id == selection }) { return true }
    return children.contains(where: { $0.carries(selection) })
  }

  public init(
    _ id: CompanionTarget, title: String, baseBranch: OrcaBranch? = nil, host: String,
    showsHost: Bool? = nil, rail: Int, isMain: Bool = false, isPinned: Bool = false,
    isBranchTitle: Bool = true, pullRequest: OrcaLinkedPR? = nil, depth: Int = 0,
    parentID: CompanionTarget? = nil, children: [CompanionBranch] = [], updated: Double = 0,
    rows: [CompanionRow]
  ) {
    self.id = id
    self.title = title
    self.baseBranch = baseBranch
    self.host = host
    self.showsHost = showsHost ?? (host != "Local")
    self.rail = rail
    self.isMain = isMain
    self.isPinned = isPinned
    self.isBranchTitle = isBranchTitle
    self.pullRequest = pullRequest
    self.depth = depth
    self.parentID = parentID
    self.children = children
    self.updated = updated
    self.rows = rows
  }
}

public struct CompanionGroup: Identifiable, Equatable, Sendable {
  public var id: CompanionTarget { header.id }
  public let header: CompanionRow
  /// A Bot's Main Chat.
  public let main: CompanionRow?
  public let rows: [CompanionRow]
  /// Active (or retained) worktree trees shown directly below the project header.
  public let branches: [CompanionBranch]
  /// Idle/empty worktrees tucked into the project's collapsible idle section.
  public let idleBranches: [CompanionBranch]
  public let count: Int
  /// The rows below the header (excluding Main Chat), including nested child worktrees.
  public var leaves: [CompanionRow] { rows + branches.flatMap(\.allRows) }
  /// Every worktree of this project in preorder (active and idle).
  public var allWorktrees: [CompanionBranch] {
    branches.flatMap(\.allBranches) + idleBranches.flatMap(\.allBranches)
  }
  public var hasWorktrees: Bool { !branches.isEmpty || !idleBranches.isEmpty }
  /// Every chat and terminal of the group, the Main Chat first.
  public var entries: [CompanionRow] { (main.map { [$0] } ?? []) + leaves }
  /// Whether this Bot expands to show a pinned non-closable Main Chat row above its side chats/terminals.
  public var showsMainRow: Bool { id.mode == .bots && !rows.isEmpty }
  /// The pinned Main Chat row when `showsMainRow` is true, synthesized before `main` loads.
  public var mainRow: CompanionRow? {
    guard showsMainRow else { return nil }
    if let main { return main }
    return CompanionRow(id, title: "Main Chat", icon: .asset("bot-message-square"), agent: header.agent)
  }
  /// The subrows shown beneath the top-level header in the expanded sidebar.
  public var sidebarRows: [CompanionRow] { (mainRow.map { [$0] } ?? []) + rows }
  /// Whether `selection` refers to this group's Main Chat (whether or not it has a dedicated subrow).
  public func isMain(_ selection: CompanionTarget?) -> Bool {
    selection == id || (main != nil && selection == main?.id)
  }
  /// Whether the group's own top-level header row carries the selection in the expanded sidebar.
  /// Collapsible Bots highlight their pinned Main Chat subrow instead.
  public func carries(_ selection: CompanionTarget?) -> Bool {
    !showsMainRow && isMain(selection)
  }
  public init(
    header: CompanionRow, main: CompanionRow? = nil, rows: [CompanionRow] = [],
    branches: [CompanionBranch] = [], idleBranches: [CompanionBranch] = [], count: Int? = nil
  ) {
    self.header = header
    self.main = main
    self.rows = rows
    self.branches = branches
    self.idleBranches = idleBranches
    self.count =
      count
      ?? (branches.reduce(0) { $0 + $1.allBranches.count }
        + idleBranches.reduce(0) { $0 + $1.allBranches.count })
  }
}

public struct CompanionHost: Identifiable, Equatable, Sendable {
  public let id: String
  public let source: String
  public let title: String
  public let connected: Bool
  public let sshAlias: String?
  public let hostname: String?
  public let executionHost: String
  public var isSSH: Bool { sshAlias != nil || executionHost.hasPrefix("ssh:") }
  public let local: Bool

  public init(
    id: String, source: String, title: String, connected: Bool, sshAlias: String? = nil,
    executionHost: String = "local",
    hostname: String? = nil, local: Bool = false
  ) {
    self.id = id
    self.source = source
    self.title = title
    self.connected = connected
    self.sshAlias = sshAlias
    self.hostname = hostname
    self.executionHost = executionHost
    self.local = local && sshAlias == nil && executionHost == "local"
  }
}

public struct IndicatorSnapshot: Equatable, Sendable {
  public let bot: CompanionRow?
  public let agent: CompanionRow?
  /// Up to three Bots, and projects with a chat that waits for the person. Each opens what it stands for.
  public let avatars: [CompanionRow]
  public let needs: [CompanionTarget]
  public let finished: [CompanionTarget]
  public let waitingCount: Int
  public let isIdle: Bool
  public init(
    bots: [CompanionGroup], projects: [CompanionGroup], waiting: [CompanionTarget: Int] = [:],
    promotedBots: [CompanionTarget] = []
  ) {
    var botEntries: [CompanionRow] = []
    var faces: [CompanionRow] = []
    var targets: [CompanionTarget] = []
    var extra = 0
    var done: [CompanionTarget] = []
    for group in bots {
      let header = group.header
      let rows = group.entries.filter { !$0.id.isTerminal }
      let latest = rows.max(by: { $0.updated < $1.updated })
      let newest = latest.map { $0.updated >= header.updated ? $0 : header } ?? header
      let key = newest.id
      botEntries.append(
        .init(
          key, title: header.title, icon: header.icon, activity: header.activity,
          updated: max(newest.updated, header.updated), agent: header.agent))
      let asking = rows.filter { $0.activity == .needsYou }
      faces.append(
        .init(
          asking.max(by: { $0.updated < $1.updated })?.id ?? header.id, title: header.title,
          icon: header.icon, activity: header.activity, updated: max(newest.updated, header.updated),
          agent: header.agent))
      let needs = asking.map(\.id)
      targets.append(contentsOf: needs)
      if header.activity == .needsYou, needs.isEmpty { targets.append(header.id) }
      extra += max(0, (waiting[header.id] ?? 0) - max(needs.count, header.activity == .needsYou ? 1 : 0))
      done += rows.filter { $0.activity == .unread }.map(\.id)
    }
    func chats(_ project: CompanionGroup) -> [CompanionRow] {
      project.leaves.filter { !$0.id.isTerminal && $0.id.session != nil }
    }
    let agents = projects.flatMap(chats)
    let waitingProjects = projects.compactMap { project -> CompanionRow? in
      let asking = chats(project).filter { $0.activity == .needsYou }
      guard let latest = asking.max(by: { $0.updated < $1.updated }) else { return nil }
      return .init(
        latest.id, title: project.header.title, icon: project.header.icon, activity: .needsYou,
        updated: latest.updated, agent: latest.agent)
    }
    avatars = NotchContent.avatars(bots: faces, waiting: waitingProjects, promotedBots: promotedBots)
    targets += agents.filter { $0.activity == .needsYou }.map(\.id)
    done += agents.filter { $0.activity == .unread }.map(\.id)
    bot = botEntries.max(by: { $0.updated < $1.updated })
    agent = agents.max(by: { $0.updated < $1.updated })
    needs = targets
    finished = done
    waitingCount = targets.count + extra
    isIdle =
      waitingCount == 0 && finished.isEmpty && !botEntries.contains { $0.activity != .idle }
      && !agents.contains { $0.activity != .idle }
  }
  public func next(after selection: CompanionTarget?) -> CompanionTarget? {
    let items = needs.isEmpty ? finished : needs
    if let selection, let current = items.firstIndex(of: selection) {
      return items[(current + 1) % items.count]
    }
    return items.first
  }
}

public struct CompanionSnapshot: Equatable, Sendable {
  public let bots: [CompanionGroup]
  public let projects: [CompanionGroup]
  public let terminals: [CompanionGroup]
  public let hosts: [CompanionHost]
  public let indicator: IndicatorSnapshot

  public init(
    bots: [CompanionGroup] = [], projects: [CompanionGroup] = [], terminals: [CompanionGroup] = [],
    hosts: [CompanionHost] = [], waiting: [CompanionTarget: Int] = [:],
    promotedBots: [CompanionTarget] = []
  ) {
    self.bots = bots
    self.projects = projects
    self.terminals = terminals
    self.hosts = hosts
    indicator = .init(bots: bots, projects: projects, waiting: waiting, promotedBots: promotedBots)
  }
  /// The sticky chat can be summoned with a terminal or an empty group selected.
  public var recentChat: CompanionTarget? {
    (bots + projects).flatMap(\.entries)
      .filter { $0.id.session != nil }.max { $0.updated < $1.updated }?.id
  }

  public func groups(_ mode: CompanionMode) -> [CompanionGroup] {
    switch mode {
    case .bots: bots
    case .projects: projects
    case .term: terminals
    }
  }
  public func parent(_ item: CompanionTarget) -> CompanionGroup? {
    groups(item.page).first { group in
      group.id == item || group.entries.contains(where: { $0.id == item })
        || group.allWorktrees.contains(where: { $0.id == item })
    }
  }
  public func row(_ id: CompanionTarget?) -> CompanionRow? {
    guard let id, let group = parent(id) else { return nil }
    if group.id == id { return group.header }
    if let entry = group.entries.first(where: { $0.id == id }) { return entry }
    guard let branch = group.allWorktrees.first(where: { $0.id == id }) else { return nil }
    return .init(
      id, title: branch.title, icon: .asset(branch.isMain ? "repo" : "branch"),
      activity: branch.activity, updated: branch.updated)
  }
}
