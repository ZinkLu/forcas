import Foundation

/// A tab has one presentation. A PTY agent may have a session ID for its
/// transcript, but that ID is never a structured-chat send target.
public struct OrcaWorkspaceTab: Identifiable, Equatable, Sendable {
  public enum Key: Hashable, Sendable {
    case chat(String)
    case pane(String)
    case handle(String)
    case surface(String)
    case unavailableAgent(String)
  }

  public enum Content: Equatable, Sendable {
    case chat(OrcaBotChatRow)
    case terminal(OrcaTerminal?)
  }

  public let id: Key
  public private(set) var content: Content
  private let label: String
  public var title: String { terminal?.customTitle ?? label }
  public let agent: String?
  public let isActive: Bool
  /// The colours Orca draws this terminal with, in the mode Orca uses now.
  public let palette: TerminalPalette?

  public init(chat: OrcaBotChatRow, active: Bool = false) {
    id = .chat(chat.id)
    content = .chat(chat)
    label = Self.title(chat.displayTitle, fallback: chat.agent ?? "Chat", excluding: [chat.id])
    agent = chat.agent
    isActive = active
    palette = nil
  }

  fileprivate init(
    key: Key, terminal: OrcaTerminal?, label: String?, agent: String?, active: Bool,
    palette: TerminalPalette?, identifiers: [String?]
  ) {
    id = key
    content = .terminal(terminal)
    self.label = Self.title(
      label ?? terminal?.title ?? "", fallback: agent?.capitalized ?? "Terminal",
      excluding: identifiers)
    self.agent = agent
    isActive = active
    self.palette = palette
  }

  private static func title(_ name: String, fallback: String, excluding ids: [String?]) -> String {
    let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !ids.contains(text), UUID(uuidString: text) == nil,
      !text.hasPrefix("orca_session_id:")
    else { return fallback }
    return text
  }

  public var chat: OrcaBotChatRow? {
    guard case .chat(let value) = content else { return nil }
    return value
  }
  public var terminal: OrcaTerminal? {
    guard case .terminal(let value) = content else { return nil }
    return value
  }
  public var isTerminal: Bool {
    if case .terminal = content { return true }
    return false
  }

  public mutating func setCustomTitle(_ title: String?, for process: OrcaTerminal) {
    guard var tty = terminal, tty.sharesTab(with: process) else { return }
    tty.customTitle = title
    content = .terminal(tty)
  }
}

/// A partial inventory can still describe terminals, but cannot establish chat identity.
public struct OrcaTabSnapshot: Sendable {
  public let tabs: [JSONValue]
  public let agentSessionsUnverifiable: Bool

  public init?(_ raw: JSONValue, in workspace: OrcaWorkspace.Key) {
    guard raw["worktree"]?.stringValue == workspace.worktree,
      (raw["hostId"] ?? "local") == .string(workspace.host),
      let tabs = raw["tabs"]?.arrayValue,
      raw["agentSessionsUnverifiable"] == nil || raw["agentSessionsUnverifiable"]?.boolValue != nil
    else { return nil }
    self.tabs = tabs
    agentSessionsUnverifiable = raw["agentSessionsUnverifiable"] == true
  }

  /// Match a terminal even when its workspace is not open, as in a Bot folder.
  public func surface(for tty: OrcaTerminal) -> JSONValue? {
    tabs.first { tab in
      guard tab["type"] == "terminal", tab["status"] != "pending-handle", OrcaSidebarIndex.isOpen(tab),
        (tab["ptyId"]?.stringValue ?? tty.ptyID) == tty.ptyID,
        (tab["incarnationId"]?.stringValue ?? tty.incarnation) == tty.incarnation
      else { return false }
      if let handle = tab.nonemptyString("terminal") { return handle == tty.id }
      return !tty.orphaned && tty.paneKey != nil && tab.nonemptyString("parentTabId") == tty.tabID
        && tab.nonemptyString("leafId") == tty.leafID
    }
  }
}

extension OrcaWorkspace {
  public func acceptsTabSnapshot(_ result: JSONValue) -> Bool {
    OrcaTabSnapshot(result, in: id)?.agentSessionsUnverifiable == false
  }

  /// Desktop's ordered session surfaces come first. Older/headless runtimes can
  /// expose agents and PTYs without publishing window tabs. Append each missing
  /// identity once, never pairing two rows by title, workspace name or position.
  /// - Parameter known: The tabs that are listed already. None of them comes back.
  public func tabs(
    snapshot: JSONValue?, agents: JSONValue?, terminals: [OrcaTerminal],
    besides known: Set<OrcaWorkspaceTab.Key> = []
  ) -> [OrcaWorkspaceTab] {
    let inventory = snapshot.flatMap { OrcaTabSnapshot($0, in: id) }
    let snapshot = inventory?.agentSessionsUnverifiable == false ? snapshot : nil
    let surfaces =
      inventory?.tabs.filter {
        OrcaSidebarIndex.isOpen($0) && (snapshot != nil || $0["type"] != "agent-session")
      } ?? []
    let listing = agents?["agents"]?.arrayValue?.filter {
      $0["worktreeId"]?.stringValue == id.worktree
        && ($0["hostId"]?.stringValue ?? "local") == id.host
    }
    let ttys = terminals.filter { $0.workspace == id }
    let processes = Dictionary(grouping: ttys, by: \.id)
    var claims: [String: [OrcaTerminal]] = [:]
    for tty in ttys {
      if let pane = tty.paneKey { claims[pane, default: []].append(tty) }
    }
    // What a pane shows now comes before an orphan that only started there.
    let panes: [String: OrcaTerminal] = claims.compactMapValues { rows in
      let shown = rows.filter { !$0.orphaned }
      let owners = shown.isEmpty ? rows : shown
      return owners.count == 1 ? owners.first : nil
    }
    var ttyAgents: [String: JSONValue] = [:]
    var terminalSessions = Set<String>()
    var structuredPanes = Set<String>()
    let listed = agents.map(listedChats) ?? []
    let structured = snapshot.map(structuredChats) ?? []
    var chatRows: [String: OrcaBotChatRow] = [:]
    for chat in listed + structured { chatRows[chat.id] = chat }
    for row in listing ?? [] {
      let session = row["orcaSessionId"]?.stringValue?.nonEmpty
      let pane = row["paneKey"]?.stringValue?.nonEmpty
      switch row["kind"]?.stringValue {
      case "terminal":
        if let session { terminalSessions.insert(session) }
        if let pane { ttyAgents[pane] = row }
      case "chat":
        if let pane, session != nil { structuredPanes.insert(pane) }
      default: break
      }
    }
    var used = known
    var handles = Set<String>()
    var result: [OrcaWorkspaceTab] = []
    func appendChat(_ chat: OrcaBotChatRow, active: Bool = false) {
      guard !terminalSessions.contains(chat.id), used.insert(.chat(chat.id)).inserted else { return }
      result.append(.init(chat: chat, active: active))
    }
    func appendTerminal(
      pane: String?, handle: String?, surface: JSONValue?, agent: JSONValue?, active: Bool
    ) {
      let rawID = surface?["id"]?.stringValue?.nonEmpty
      let sid = agent?["orcaSessionId"]?.stringValue?.nonEmpty
      let key: OrcaWorkspaceTab.Key
      if let pane {
        guard !structuredPanes.contains(pane) || ttyAgents[pane] != nil else { return }
        key = .pane(pane)
      } else if let handle {
        key = .handle(handle)
      } else if let rawID {
        key = .surface(rawID)
      } else if let sid {
        key = .unavailableAgent(sid)
      } else {
        return
      }
      guard used.insert(key).inserted else { return }
      if let handle, !handles.insert(handle).inserted { return }
      let row =
        handle.flatMap { processes[$0]?.count == 1 ? processes[$0]?.first : nil }
        ?? pane.flatMap { panes[$0] }
      var process: OrcaTerminal?
      if let row, handle == nil || handle == row.id,
        pane == nil || row.paneKey == nil || pane == row.paneKey,
        (surface?["ptyId"]?.stringValue ?? row.ptyID) == row.ptyID,
        (surface?["incarnationId"]?.stringValue ?? row.incarnation) == row.incarnation,
        surface?["status"]?.stringValue != "pending-handle"
      {
        process = row
        if let surface {
          process?.customTitle =
            surface["customTitle"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        }
        handles.insert(row.id)
      } else {
        process = nil
      }
      let title =
        (process == nil ? surface?["customTitle"]?.stringValue?.nonEmpty : nil)
        ?? surface?["title"]?.stringValue?.nonEmpty
        ?? agent?["title"]?.stringValue?.nonEmpty
      // `launchAgent` is historical tab-creation metadata that stays set after a TUI agent exits.
      // Only treat it as live when attested or backed by active `agentStatus`/explicit agent fields.
      let liveSurfaceAgent =
        surface?["agentStatus"]?.agentIdentifier()
        ?? surface?.agentIdentifier(preferring: ["agent", "agentType"])
        ?? (surface?["launchAttested"] == true ? surface?.agentIdentifier(preferring: ["launchAgent"]) : nil)
      result.append(
        .init(
          key: key, terminal: process, label: title,
          agent: agent?.agentIdentifier() ?? liveSurfaceAgent,
          active: active, palette: TerminalPalette(surface?["terminalTheme"]),
          identifiers: [rawID, sid, handle, pane, process?.ptyID]))
    }
    for tab in surfaces {
      let active =
        tab["isActive"]?.boolValue
        ?? (tab["id"]?.stringValue != nil
          && tab["id"]?.stringValue == snapshot?["activeTabId"]?.stringValue)
      switch tab["type"]?.stringValue {
      case "agent-session":
        if let sid = tab["sessionId"]?.stringValue, let chat = chatRows[sid] {
          appendChat(chat, active: active)
        }
      case "terminal":
        var pane: String?
        if let parent = tab["parentTabId"]?.stringValue?.nonEmpty,
          let leaf = tab["leafId"]?.stringValue?.nonEmpty
        {
          pane = parent + ":" + leaf
        }
        let handle = tab["terminal"]?.stringValue?.nonEmpty
        if pane == nil, let handle, processes[handle]?.count == 1 { pane = processes[handle]?.first?.paneKey }
        appendTerminal(
          pane: pane, handle: handle, surface: tab,
          agent: pane.flatMap { ttyAgents[$0] }, active: active)
      default: continue
      }
    }
    for row in listing ?? [] {
      if row["kind"]?.stringValue == "terminal" {
        let pane = row["paneKey"]?.stringValue?.nonEmpty
        appendTerminal(pane: pane, handle: nil, surface: nil, agent: row, active: false)
      } else if let sid = row["orcaSessionId"]?.stringValue, let chat = chatRows[sid] {
        appendChat(chat)
      }
    }
    for tty in ttys where !tty.orphaned {
      appendTerminal(
        pane: tty.paneKey, handle: tty.id, surface: nil,
        agent: tty.paneKey.flatMap { ttyAgents[$0] }, active: false)
    }
    for tty in ttys where tty.orphaned {
      // The pane it started in can show another terminal by now. This one then goes by its handle.
      let pane = tty.paneKey.flatMap { used.contains(.pane($0)) ? nil : $0 }
      appendTerminal(
        pane: pane, handle: tty.id, surface: nil, agent: pane.flatMap { ttyAgents[$0] }, active: false)
    }
    return result
  }
}
