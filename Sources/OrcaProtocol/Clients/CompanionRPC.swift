import Darwin
import Foundation

/// The only extra argument allowed in a direct SSH launch is a socket name we construct.
/// Neither a remote title nor a saved path can supply shell syntax.
public struct TerminalSSHControl: Equatable, Sendable {
  public static var directory: String { "/tmp/forcas-ssh-\(getuid())" }
  public let id: UUID
  public var path: String { Self.directory + "/tty-" + id.uuidString }

  public init(id: UUID = UUID()) { self.id = id }
}

public extension OrcaWorkspace.Key {
  static let floating = Self(host: "local", worktree: "global-floating-terminal")
  var selector: String { worktree.hasPrefix("folder:") ? worktree : "id:" + worktree }
}

public struct OrcaHostSummary: Equatable, Sendable, Identifiable {
  public let id: String
  public let title: String
  public let connected: Bool
  public init?(_ value: JSONValue) {
    guard let id = value["id"]?.stringValue?.nonEmpty,
      let title = value["label"]?.stringValue?.nonEmpty
    else { return nil }
    self.id = id
    self.title = title
    connected = value["connected"] == true
  }
}

/// A local target can explicitly bind a configured OpenSSH alias. Ignore executable options,
/// identity paths and display labels. Compare only these fields with local configuration.
public struct OrcaSSHConfigLink: Sendable, Equatable {
  public let alias: String
  public let hostname: String
  public let user: String
  public let port: UInt16

  public init?(_ row: JSONValue) {
    guard let alias = row["configHost"]?.stringValue, CompanionRPC.validSSHDestination(alias),
      let hostname = row["host"]?.stringValue?.nonEmpty,
      let user = row["username"]?.stringValue?.nonEmpty,
      let value = row["port"]?.intValue, let port = UInt16(exactly: value), port > 0
    else { return nil }
    self.alias = alias
    self.hostname = hostname
    self.user = user
    self.port = port
  }
}

public struct TerminalForeground: Equatable, Sendable {
  public enum Work: String, Sendable { case running, idle, unverifiable }
  public let command: String?
  public let work: Work
  public var idle: Bool { work == .idle }
  public init?(_ raw: JSONValue, terminal: OrcaTerminal) {
    guard let value = raw["process"], value.objectValue != nil,
      value["verdict"] != "unverifiable"
    else { return nil }
    let observation = value["foregroundObservation"]
    let evidence = value["foregroundProcessEvidence"]
    // Orca rewrites the evidence PTY to the public handle. A nested SSH observation can
    // use the relay's own id. The incarnation is always owned by the execution host.
    for field in [value, observation, evidence].compactMap({ $0 }) {
      if let id = field["ptyIncarnationId"]?.stringValue, id != terminal.incarnation { return nil }
    }
    for id in [value["ptyId"]?.stringValue, evidence?["ptyId"]?.stringValue].compactMap({ $0 }) {
      guard id == terminal.ptyID || id == terminal.id else { return nil }
    }
    let observed = observation?["verdict"] == "observed"
    let name = observed ? observation?["processName"]?.stringValue : nil
    let fallback = evidence?["verdict"] == "live" ? evidence?["processName"]?.stringValue : nil
    command = name?.nonEmpty ?? value["foregroundProcess"]?.stringValue?.nonEmpty ?? fallback?.nonEmpty
    if value["idleShellProven"] == true {
      work = .idle
    } else if let state = value["runningWork"]?.stringValue.flatMap(Work.init(rawValue:)) {
      work = state
    } else if observed && observation?["foregroundKind"] == "non-shell"
      || value["childProcessEvidence"] == "children"
      // Serve and older SSH providers can return only the compatibility pair. A positive
      // child observation is useful for display, false alone never proves an idle shell.
      || (value["childProcessEvidence"] == nil && value["hasChildProcesses"] == true)
    {
      work = .running
    } else {
      work = .unverifiable
    }
  }
}

/// A Bot to create on the host this connection reaches.
public struct NewOrcaBot: Equatable, Sendable {
  public static let longestName = 64
  public var name: String
  /// Name it even for the default: without one Orca makes a Claude Bot, whatever the host prefers.
  public var agent: String?
  public var launch: OrcaChatSelection?
  public var permission: OrcaPermissionMode?
  public var mascot: OrcaBotMascot?

  public init(
    name: String, agent: String? = nil, launch: OrcaChatSelection? = nil,
    permission: OrcaPermissionMode? = nil, mascot: OrcaBotMascot? = nil
  ) {
    self.name = name
    self.agent = agent
    self.launch = launch
    self.permission = permission
    self.mascot = mascot
  }

  var fields: [String: JSONValue] {
    var params: [String: JSONValue] = ["name": .string(String(name.prefix(Self.longestName)))]
    if let agent = agent?.nonEmpty { params["agent"] = .string(agent) }
    if let launch {
      params["launch"] = [
        "model": .string(launch.model), "options": launch.effort.map { ["effort": .string($0)] } ?? [:]
      ]
    }
    if let permission, permission != .own { params["permissionMode"] = .string(permission.rawValue) }
    if let mascot { params["avatar"] = .string(mascot.avatar) }
    return params
  }
}

/// The peer owns workspaces and PTYs. No local client may close an ID that changed underneath a stale row.
public struct CompanionRPC: Sendable {
  let client: any OrcaUnaryRpcTransport
  public init(_ transport: any OrcaUnaryRpcTransport) { client = transport }

  public func hosts() async throws -> [OrcaHostSummary] {
    let value: JSONValue
    do { value = try await client.call(method: "ssh.listTargetSummaries", timeoutSeconds: 5) } catch {
      try Task.checkCancellation()
      value = try await client.call(method: "ssh.listTargets", timeoutSeconds: 5)
    }
    return (value["targets"]?.arrayValue ?? []).compactMap(OrcaHostSummary.init)
  }

  public func sshConfiguration(for target: String) async throws -> OrcaSSHConfigLink? {
    guard !target.isEmpty else { return nil }
    let result = try await client.call(method: "ssh.listEditableTargets", timeoutSeconds: 5)
    let matches = result["targets"]?.arrayValue?.filter { $0["id"]?.stringValue == target } ?? []
    guard matches.count == 1 else { return nil }
    return OrcaSSHConfigLink(matches[0])
  }

  public func terminals(workspace: OrcaWorkspace.Key? = nil, handle: String? = nil) async throws
    -> [OrcaTerminal]
  {
    var params: [String: JSONValue] = [
      "limit": 10_000, "includeVisualLayouts": false, "includePreview": false
    ]
    if let handle {
      params["handles"] = [.string(handle)]
      params["requireFreshPtyLiveness"] = true
    } else if let workspace {
      params["worktree"] = .string(workspace.selector)
    }
    let list = try await client.call(method: "terminal.list", params: params, timeoutSeconds: 6)
    guard let raw = list["terminals"]?.arrayValue, list["truncated"] != true else {
      throw OrcaRpcError.invalidResponse
    }
    var seen = Set<String>()
    return raw.compactMap(OrcaTerminal.init).filter {
      ($0.connected || (handle != nil && $0.unverifiable)) && (workspace == nil || $0.workspace == workspace)
        && (handle == nil || $0.id == handle)
        && seen.insert($0.id).inserted
    }
  }

  public func inspect(_ terminal: OrcaTerminal) async throws -> TerminalForeground? {
    guard let incarnation = terminal.incarnation, terminal.connected else { return nil }
    let result = try await client.call(
      method: "terminal.inspectProcess",
      params: [
        "terminal": .string(terminal.id), "expectedIncarnationId": .string(incarnation),
        "scanChildProcesses": true
      ], timeoutSeconds: 4)
    return TerminalForeground(result, terminal: terminal)
  }

  /// - Parameter palette: What the terminal is drawn with. A program that asks for colours at once gets these.
  public func createTerminal(
    workspace: OrcaWorkspace.Key = .floating, sshAlias: String? = nil,
    sshControl: TerminalSSHControl? = nil,
    mutationID: String = UUID().uuidString, palette: TerminalPalette = .dark
  ) async throws -> OrcaTerminal {
    var fields: [String: JSONValue] = [
      "worktree": .string(workspace.selector), "focus": false, "activate": false,
      "presentation": "background", "terminalKittyKeyboardProtocol": true,
      "terminalColorQueryReplies": [
        "foreground": .string(palette.foreground.hex), "background": .string(palette.background.hex)
      ],
      "keepOpen": true, "clientMutationId": .string(mutationID)
    ]
    if let alias = sshAlias {
      guard workspace == .floating, Self.validSSHDestination(alias) else {
        throw OrcaRpcError.invalidResponse
      }
      // Keep the normal interactive login and the user's authentication / jump configuration.
      // A title here pins the pane name even when the remote shell sends fresh OSC titles.
      let options = sshControl.map { " -o ControlMaster=yes -o ControlPersist=no -S " + $0.path } ?? ""
      fields["command"] = .string("exec /usr/bin/ssh" + options + " -- " + alias)
      fields["startupCommandDelivery"] = "shell-ready"
    }
    let value = try await client.call(method: "terminal.create", params: fields, timeoutSeconds: 30)
    guard let created = value["terminal"], let handle = created["handle"]?.stringValue?.nonEmpty,
      created["worktreeId"]?.stringValue == workspace.worktree,
      (created["executionHostId"]?.stringValue ?? "local") == workspace.host
    else { throw OrcaRpcError.invalidResponse }
    // A create returns launch metadata, not proof that the process is connected and writable.
    for retry in 0...5 {
      try Task.checkCancellation()
      if retry > 0 { try await Task.sleep(for: .milliseconds(100 * retry)) }
      if let tty = try await terminals(workspace: workspace, handle: handle).first, tty.connected {
        guard (created["incarnationId"]?.stringValue ?? tty.incarnation) == tty.incarnation,
          (created["ptyId"]?.stringValue ?? tty.ptyID) == tty.ptyID
        else { throw OrcaRpcError.invalidResponse }
        return tty
      }
    }
    throw OrcaRpcError.timeout
  }

  public static func validSSHDestination(_ value: String) -> Bool {
    guard !value.isEmpty, value.utf8.count <= 255 else { return false }
    let parts = value.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count <= 2, parts.allSatisfy({ !$0.isEmpty && $0.first != "-" }) else { return false }
    return parts.allSatisfy {
      $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_:".contains($0)) }
    }
  }

  public func clearBuffer(_ terminal: OrcaTerminal) async throws {
    guard terminal.writable else { throw OrcaRpcError.invalidResponse }
    let matches = try await terminals(workspace: terminal.workspace, handle: terminal.id)
    guard let current = matches.first, current.writable, current.isSameProcess(as: terminal) else {
      throw OrcaRpcError.invalidResponse
    }
    try Task.checkCancellation()
    // Unlike terminal.close, this method accepts only TerminalHandle.
    let result = try await client.call(
      method: "terminal.clearBuffer", params: ["terminal": .string(current.id)], timeoutSeconds: 5)
    guard result["clear"]?["cleared"] == true, result["clear"]?["handle"]?.stringValue == current.id
    else { throw OrcaRpcError.invalidResponse }
  }

  public func close(_ terminal: OrcaTerminal) async throws {
    let matches = try await terminals(workspace: terminal.workspace, handle: terminal.id)
    guard matches.count == 1, let current = matches.first, current.connected,
      current.isSameProcess(as: terminal),
      let incarnation = current.incarnation
    else { throw OrcaRpcError.invalidResponse }
    try Task.checkCancellation()
    let result = try await client.call(
      method: "terminal.close",
      params: [
        "terminal": .string(current.id), "expectedIncarnationId": .string(incarnation)
      ])
    guard let closed = result["close"], closed != false, closed["refused"] != true,
      closed["closed"] != false
    else { throw OrcaRpcError.invalidResponse }
  }

  /// A particular open tab. Reopening the same conversation can give it a different tab.
  public struct ChatTab: Equatable, Sendable {
    fileprivate let workspace: OrcaWorkspace.Key
    fileprivate let id: String
  }

  /// Index only unambiguous chat tabs on the requested host, keyed by session.
  public func chatTabs(in workspace: OrcaWorkspace) async throws -> [String: ChatTab] {
    let list = try await tabs(in: workspace.id)
    guard workspace.acceptsTabSnapshot(list), list["agentSessionsUnverifiable"] != true else {
      throw OrcaRpcError.invalidResponse
    }
    var result: [String: ChatTab] = [:]
    var ids = Set<String>()
    for row in list["tabs"]?.arrayValue ?? [] where OrcaSidebarIndex.isOpen(row) {
      guard let id = row.nonemptyString("id"), ids.insert(id).inserted else {
        throw OrcaRpcError.invalidResponse
      }
      guard row["type"] == "agent-session" else { continue }
      guard (row["hostId"]?.stringValue ?? workspace.id.host) == workspace.id.host,
        let session = row.nonemptyString("sessionId"), result[session] == nil
      else { throw OrcaRpcError.invalidResponse }
      result[session] = ChatTab(workspace: workspace.id, id: id)
    }
    return result
  }

  /// A replacement may close only its captured tab. Never fall back to ending a session.
  public func close(_ tab: ChatTab) async throws {
    try Task.checkCancellation()
    try await closeTab(tab.id, in: tab.workspace)
  }

  /// - Returns: Whether `reopenClosedTab` can bring the chat back.
  @discardableResult
  public func closeChat(_ id: String, in workspace: OrcaWorkspace? = nil) async throws -> Bool {
    guard !id.isEmpty else { throw OrcaRpcError.invalidResponse }
    if let workspace {
      let list = try await tabs(in: workspace.id)
      guard workspace.acceptsTabSnapshot(list) else { throw OrcaRpcError.invalidResponse }
      let rows = Self.tabs(of: id, in: list)
      if rows.count == 1, let tab = rows[0].nonemptyString("id") {
        try await closeTab(tab, in: workspace.id)
        return true
      }
      guard rows.isEmpty, workspace.sessions.contains(where: { $0.id == id }) else {
        throw OrcaRpcError.invalidResponse
      }
    }
    let value = try await client.call(method: "agentSession.close", params: ["sessionId": .string(id)])
    guard value["ok"] == true else { throw OrcaRpcError.invalidResponse }
    return false
  }

  /// A Bot's chat leaves its list. What it works on goes on.
  /// - Returns: Whether `reopenClosedTab` can bring the chat back.
  public func closeBotChat(_ id: String, in folder: OrcaWorkspace.Key?) async throws -> Bool {
    if let folder, let list = try? await tabs(in: folder), list["worktree"]?.stringValue == folder.worktree,
      (list["hostId"]?.stringValue ?? "local") == folder.host
    {
      let rows = Self.tabs(of: id, in: list)
      if rows.count == 1, let tab = rows[0].nonemptyString("id") {
        try await closeTab(tab, in: folder)
        return true
      }
    }
    try Task.checkCancellation()
    return try await closeChat(id)
  }

  /// Opens the tab again that was closed last in this workspace, whichever client closed it.
  public func reopenClosedTab(in workspace: OrcaWorkspace.Key) async throws {
    let result = try await client.call(
      method: "session.tabs.reopenClosed", params: ["worktree": .string(workspace.worktree)])
    guard result["reopened"] == true else { throw OrcaRpcError.invalidResponse }
  }

  private func tabs(in workspace: OrcaWorkspace.Key) async throws -> JSONValue {
    try await client.call(method: "session.tabs.list", params: ["worktree": .string(workspace.worktree)])
  }

  private static func tabs(of session: String, in list: JSONValue) -> [JSONValue] {
    list["tabs"]?.arrayValue?.filter {
      $0["type"] == "agent-session" && $0["sessionId"]?.stringValue == session
    } ?? []
  }

  private func closeTab(_ tab: String, in workspace: OrcaWorkspace.Key) async throws {
    let result = try await client.call(
      method: "session.tabs.close",
      params: ["worktree": .string(workspace.worktree), "tabId": .string(tab), "reason": "user"])
    guard result["refused"] != true, result["closed"] == true else { throw OrcaRpcError.invalidResponse }
  }

  public func createBot(name: String, agent: String? = nil) async throws -> String {
    try await createBot(NewOrcaBot(name: name, agent: agent)).id
  }

  /// The Bot starts its first turn by itself. Don't send it a message.
  /// - Returns: The Bot as the host made it. A taken name gets another one.
  public func createBot(_ draft: NewOrcaBot) async throws -> OrcaBot {
    let result = try await client.call(method: "bots.create", params: draft.fields, timeoutSeconds: 30)
    guard
      let bot = result["bot"].flatMap({ row in
        row["id"]?.stringValue?.nonEmpty.map { id in
          OrcaBot.parse(row)
            ?? OrcaBot(id: id, name: draft.name, agent: draft.agent ?? "claude", folderWorkspaceId: "")
        }
      })
    else { throw OrcaRpcError.invalidResponse }
    return bot
  }

  /// Agents a Bot can use on this host, in the host's order, with its default.
  public func agentChoices() async throws -> OrcaAgentChoices {
    OrcaAgentChoices(try await client.call(method: "bots.agentChoices", timeoutSeconds: 10))
  }
}
