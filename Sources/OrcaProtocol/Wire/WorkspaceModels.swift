import Foundation

/// Retain the host's exact Git spelling for operations. Only labels lose the ref namespace.
public struct OrcaBranch: Hashable, Sendable {
  public let ref: String
  public init(_ ref: String) { self.ref = ref }

  public var label: String {
    for prefix in ["refs/heads/", "refs/remotes/"] where ref.hasPrefix(prefix) {
      return String(ref.dropFirst(prefix.count))
    }
    return ref
  }

  /// Git's rules for the name of a new branch.
  public static func isName(_ text: String) -> Bool {
    let parts = text.split(separator: "/", omittingEmptySubsequences: false)
    guard !["@", "HEAD"].contains(text), !text.hasPrefix("-"), !text.hasSuffix("."),
      !text.contains(".."), !text.contains("@{"),
      parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.hasSuffix(".lock") })
    else { return false }
    return !text.unicodeScalars.contains {
      $0.value <= 32 || $0.value == 127 || "~^:?*[\\".unicodeScalars.contains($0)
    }
  }
}

public struct OrcaWorkspace: Identifiable, Equatable, Sendable {
  public struct Key: Hashable, Sendable {
    public let host: String
    public let worktree: String
    /// A folder without Git, such as a Bot's.
    public var isFolder: Bool { worktree.hasPrefix("folder:") }
    public init(host: String, worktree: String) {
      self.host = host
      self.worktree = worktree
    }
  }

  public let id: Key
  public let name: String
  public let repoId: String?
  public let projectId: String?
  public let repoName: String?
  public let path: String?
  public let branch: String?
  public let isFolder: Bool
  public fileprivate(set) var sessions: [OrcaBotChatRow]

  /// Freshly created or sleeping native chats may have a tab without a worktree.ps agent row.
  /// Ignore terminal tabs and reject replies for another worktree or execution host.
  public func structuredChats(in snapshot: JSONValue) -> [OrcaBotChatRow] {
    Self.structuredChats(in: snapshot, for: id)
  }

  static func structuredChats(in snapshot: JSONValue, for id: Key) -> [OrcaBotChatRow] {
    guard snapshot["worktree"]?.stringValue == id.worktree,
      snapshot["hostId"]?.stringValue ?? "local" == id.host
    else { return [] }
    var seen = Set<String>()
    return (snapshot["tabs"]?.arrayValue ?? []).compactMap { tab in
      guard OrcaSidebarIndex.isOpen(tab), tab["type"]?.stringValue == "agent-session",
        (tab["hostId"]?.stringValue ?? id.host) == id.host,
        let session = tab["sessionId"]?.stringValue, !session.isEmpty, seen.insert(session).inserted
      else { return nil }
      let tabAgent = tab.agentIdentifier()
      return OrcaBotChatRow(
        id: session, title: tab.nonemptyString("conversationName") ?? tab.nonemptyString("title") ?? tabAgent,
        lastActivityAt: tab["unreadAt"]?.doubleValue ?? tab["chatStatus"]?["updatedAt"]?.doubleValue ?? 0,
        lastAsked: nil, lastSaid: nil, home: false, closed: false,
        agent: tabAgent, unread: tab["unread"] == true,
        activity: tab["chatStatus"]?["status"]?.stringValue.map(OrcaSidebarIndex.activity),
        completedAt: tab["unreadAt"]?.doubleValue
      )
    }
  }

  /// The mail id is a lineage root. After /clear the pane's address carries the
  /// live replacement. The selected workspace still verifies it against tabs.
  private static func activeSession(_ row: JSONValue) -> String? {
    let prefix = "orca_session_id:"
    guard let root = row["orcaSessionId"]?.stringValue?.nonEmpty,
      let address = row["address"]?.stringValue, address.hasPrefix(prefix)
    else { return nil }
    let session = String(address.dropFirst(prefix.count))
    guard !session.hasPrefix("term_"), !session.hasPrefix("structworker_") else { return nil }
    if session == root { return session }
    guard (8...128).contains(session.utf8.count),
      session.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    else { return nil }
    return session
  }

  public init?(_ row: JSONValue) {
    guard OrcaSidebarIndex.isOpen(row), let key = row["worktreeId"]?.stringValue, !key.isEmpty else {
      return nil
    }
    id = Key(host: row["hostId"]?.stringValue ?? "unknown", worktree: key)
    repoId = row["repoId"]?.stringValue
    projectId = row["projectId"]?.stringValue
    repoName = row["repo"]?.stringValue
    path = row["path"]?.stringValue
    branch = row["branch"]?.stringValue?.nonEmpty
    let display = row["displayName"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
    name =
      display.flatMap { OrcaBranch($0).label.nonEmpty }
      ?? branch.flatMap { OrcaBranch($0).label.nonEmpty }
      ?? path?.nonEmpty.map { URL(fileURLWithPath: $0).lastPathComponent } ?? OrcaBranch(key).label
    isFolder = row["workspaceKind"]?.stringValue == "folder-workspace"
    var seen = Set<String>()
    sessions = (row["agents"]?.arrayValue ?? []).compactMap { agent in
      guard OrcaSidebarIndex.isOpen(agent), agent["activity"]?["listed"] != false,
        let session = Self.activeSession(agent),
        agent["hasLivePty"]?.boolValue != true, agent["kind"]?.stringValue != "terminal",
        seen.insert(session).inserted
      else { return nil }
      let rowAgent = agent.agentIdentifier(
        preferring: ["agentType", "agent", "agentKind", "provider", "harness", "backend"])
      return OrcaBotChatRow(
        id: session,
        title: agent["conversationName"]?.stringValue?.nonEmpty ?? agent["displayName"]?.stringValue
          ?? rowAgent,
        lastActivityAt: agent["updatedAt"]?.doubleValue ?? 0, lastAsked: nil,
        lastSaid: nil, home: false, closed: false, agent: rowAgent,
        unread: agent["activity"]?["unread"] == true, activity: OrcaSidebarIndex.agentActivity(agent),
        completedAt: agent["state"] == "done" ? agent["stateStartedAt"]?.doubleValue : nil
      )
    }
  }
}

public enum OrcaProjectIcon: Equatable, Sendable {
  case lucide(String)
  case emoji(String)
  case letters(String)
  case image(String)

  public init?(_ raw: JSONValue?) {
    guard let raw else { return nil }
    switch raw["type"]?.stringValue {
    case "lucide":
      guard let name = raw["name"]?.stringValue?.nonEmpty,
        name.count <= 80, name.allSatisfy({ $0.isLetter || $0.isNumber })
      else { return nil }
      self = .lucide(name)
    case "emoji":
      guard let emoji = raw["emoji"]?.stringValue?.first else { return nil }
      self = .emoji(String(emoji))
    case "letters":
      guard let letters = raw["text"]?.stringValue?.nonEmpty else { return nil }
      self = .letters(String(letters.prefix(2)))
    default:
      guard let src = raw["src"]?.stringValue ?? raw.stringValue, src.utf8.count <= 409_600,
        src.hasPrefix("https://") || src.hasPrefix("data:image/")
      else { return nil }
      self = .image(src)
    }
  }
}

public struct OrcaProject: Identifiable, Equatable, Sendable {
  public let id: String
  public let name: String
  public fileprivate(set) var workspaces: [OrcaWorkspace]
  public let icon: OrcaProjectIcon?
  public let badgeColor: String?
  public let iconID: String?
  /// Repositories of this project on the host it was read from, without those that host only reaches over
  /// SSH. A new worktree starts from one, so a project without any worktree can still get its first.
  public let repositories: [String]
}

public struct WorkspaceCatalog: Equatable, Sendable {
  public private(set) var projects: [OrcaProject]
  public private(set) var workspaces: [OrcaWorkspace]
  public let truncated: Bool

  public init(projects result: JSONValue?, processes: JSONValue, repositories: JSONValue? = nil) {
    let repos = RepoIndex(repositories)
    let entries = result?["projects"]?.arrayValue ?? []
    let hiddenProjects = Set(
      entries.filter { row in
        let sources = row["sourceRepoIds"]?.stringArrayValue ?? []
        return !OrcaSidebarIndex.isOpen(row) || (!sources.isEmpty && sources.allSatisfy(repos.hidden))
      }.compactMap { $0["id"]?.stringValue })
    let excludedSources = Set(
      entries.filter { !OrcaSidebarIndex.isOpen($0) }
        .flatMap { $0["sourceRepoIds"]?.stringArrayValue ?? [] })
    var seen = Set<OrcaWorkspace.Key>()
    let all = (processes["worktrees"]?.arrayValue ?? []).compactMap(OrcaWorkspace.init)
      .filter { tree in
        !repos.hidden(tree) && !hiddenProjects.contains(tree.projectId ?? "")
          && (tree.projectId != nil || !excludedSources.contains(tree.repoId ?? ""))
          && seen.insert(tree.id).inserted
      }
    workspaces = all
    truncated = processes["truncated"]?.boolValue == true
    var byRepo: [String: String] = [:]
    var names: [String: String] = [:]
    var metadata: [String: JSONValue] = [:]
    var order: [String] = []
    for row in entries {
      guard let id = row["id"]?.stringValue, !hiddenProjects.contains(id), names[id] == nil else { continue }
      names[id] = row["displayName"]?.stringValue?.nonEmpty ?? id
      metadata[id] = row
      order.append(id)
      for repo in row["sourceRepoIds"]?.stringArrayValue ?? [] { byRepo[repo] = id }
    }
    var groups: [String: [OrcaWorkspace]] = [:]
    for workspace in all where !workspace.isFolder {
      let key =
        workspace.projectId ?? workspace.repoId.flatMap { byRepo[$0] }
        ?? "repo:\(workspace.repoId ?? workspace.id.worktree)"
      if names[key] == nil {
        names[key] = workspace.repoName ?? workspace.name
        order.append(key)
      }
      groups[key, default: []].append(workspace)
    }
    projects = order.map { key in
      let row = metadata[key]
      let icon = repos.appearance(for: row, trees: groups[key] ?? [])
      return OrcaProject(
        id: key, name: names[key] ?? key, workspaces: groups[key] ?? [],
        icon: icon.icon,
        badgeColor: row?["badgeColor"]?.stringValue ?? row?["color"]?.stringValue ?? icon.color,
        iconID: icon.id, repositories: Self.repositories(row, trees: groups[key] ?? [], repos: repos))
    }
  }

  private static func repositories(_ row: JSONValue?, trees: [OrcaWorkspace], repos: RepoIndex) -> [String] {
    let named = row?["sourceRepoIds"]?.stringArrayValue ?? []
    var seen = Set<String>()
    return (named + trees.compactMap(\.repoId)).filter {
      !$0.isEmpty && repos.isHere($0) && seen.insert($0).inserted
    }
  }

  public func workspace(for bot: OrcaBot) -> OrcaWorkspace? {
    let id = bot.folderWorkspaceId
    guard !id.isEmpty else { return nil }
    return workspaces.first {
      $0.isFolder && $0.id.host == bot.hostId && ($0.id.worktree == id || $0.id.worktree == "folder:\(id)")
    }
  }

  /// The flat index and the grouped project index must agree even before the next worktree.ps.
  public mutating func applyConversationNames(_ names: [String: String]) {
    guard !names.isEmpty else { return }
    var changed: [OrcaWorkspace.Key: OrcaWorkspace] = [:]
    for (index, tree) in workspaces.enumerated() where tree.id.host == "local" {
      var updated = tree
      for (offset, row) in tree.sessions.enumerated() {
        guard let name = names[row.sessionID], name != row.title else { continue }
        updated.sessions[offset].title = name
      }
      if updated != tree {
        workspaces[index] = updated
        changed[tree.id] = updated
      }
    }
    guard !changed.isEmpty else { return }
    for (index, project) in projects.enumerated() {
      for (offset, tree) in project.workspaces.enumerated() {
        if let updated = changed[tree.id] { projects[index].workspaces[offset] = updated }
      }
    }
  }
}

public struct OrcaTerminal: Identifiable, Equatable, Sendable {
  public let id: String
  public let incarnation: String?
  public let ptyID: String?
  /// The tab and the pane it is in, or was in before Orca let go of them.
  public let tabID: String?
  public let leafID: String?
  public var paneKey: String? {
    guard let tabID, let leafID else { return nil }
    return tabID + ":" + leafID
  }
  public let workspace: OrcaWorkspace.Key
  public private(set) var title: String
  /// Only an explicit tab label is allowed to override live OSC or foreground command titles.
  public var customTitle: String? {
    didSet { knowsCustomTitle = true }
  }
  /// An explicit reset and a handle-only listing that omits this field are different.
  public private(set) var knowsCustomTitle: Bool
  /// A change to this label in terminal.list can signal a rename, but it can also be an OSC title.
  public let tabTitle: String?
  public let agentIdentity: String?
  public private(set) var currentDirectory: String?
  public let worktreePath: String?
  public var workingDirectory: String? { currentDirectory ?? worktreePath }
  public private(set) var command: String?
  public let unverifiable: Bool
  public let connected: Bool
  public let writable: Bool
  /// No tab of Orca holds it. It runs all the same, and takes input.
  public let orphaned: Bool

  public init?(_ raw: JSONValue) {
    guard let handle = raw["handle"]?.stringValue, !handle.isEmpty,
      let worktree = raw["worktreeId"]?.stringValue
    else { return nil }
    id = handle
    workspace = .init(host: raw["executionHostId"]?.stringValue ?? "unknown", worktree: worktree)
    orphaned = raw["orphaned"] == true
    // The tab of an orphan is called `pty:…`, which says nothing. The pane it started in comes separately.
    let origin = raw["recordedPaneKey"]?.stringValue?.split(separator: ":") ?? []
    func place(_ field: String, _ index: Int) -> String? {
      if let id = raw[field]?.stringValue?.nonEmpty, !id.hasPrefix("pty:") { return id }
      return origin.count == 2 ? String(origin[index]) : nil
    }
    tabID = place("tabId", 0)
    leafID = place("leafId", 1)
    ptyID = raw["ptyId"]?.stringValue?.nonEmpty
    incarnation = raw["incarnationId"]?.stringValue?.nonEmpty ?? ptyID
    tabTitle = raw.nonemptyString("title")
    title = raw.nonemptyString("paneTitle") ?? tabTitle ?? "Terminal"
    customTitle = raw["customTitle"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
    knowsCustomTitle = raw["customTitle"] != nil
    agentIdentity = raw["agentIdentity"]?.stringValue ?? raw["agentIdentity"]?["agent"]?.stringValue
    worktreePath = raw["worktreePath"]?.stringValue?.nonEmpty
    unverifiable = raw["verdict"] == "unverifiable"
    connected =
      raw["connected"]?.boolValue == true && ptyID != nil && OrcaSidebarIndex.isOpen(raw)
      && raw["verdict"] != "exited"
      && raw["exited"] != true && raw["exitedAt"]?.doubleValue == nil && raw["exitCode"]?.intValue == nil
      && raw["status"] != "exited" && raw["status"] != "closed" && raw["hasLivePty"] != false
    writable = raw["writable"]?.boolValue == true && connected && !unverifiable
    guard connected || !orphaned else { return nil }
  }

  /// terminal.list only carries the worktree root. Enrich a copy for display, preserving PTY identity.
  public func withMetadata(title: String?, directory: String?, command: String?) -> Self {
    var copy = self
    copy.title = title ?? self.title
    copy.currentDirectory = directory
    copy.command = command
    return copy
  }

  /// The pane counts only while both sides know it. A terminal can lose its tab and run on.
  public func isSameProcess(as other: Self) -> Bool {
    id == other.id && workspace == other.workspace && ptyID != nil && ptyID == other.ptyID
      && incarnation != nil && incarnation == other.incarnation
      && (paneKey == nil || other.paneKey == nil || paneKey == other.paneKey)
  }

  /// A manual title belongs to the tab, including its other panes, but never to an
  /// orphan that happens to have started in that pane.
  public func sharesTab(with other: Self) -> Bool {
    if id == other.id { return isSameProcess(as: other) }
    return !orphaned && !other.orphaned && workspace == other.workspace && tabID != nil
      && tabID == other.tabID
  }
}

extension String {
  var nonEmpty: String? { isEmpty ? nil : self }
}
