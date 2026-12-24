import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// One server in Orca's registry, and the transport behind its forwarded port.
struct PairedServer: Sendable {
  let name: String
  let port: Int
  let seed: UInt8
  let peer = MockWebSocketTransport()
  /// Its files. Only the connections that Forcas opens for uploads and downloads reach them.
  let disk = RemoteDisk()

  var id: String { "paired:" + name }
  var bot: CompanionTarget { .bot(source: id, bot: "bot", chat: nil) }
  var chat: CompanionTarget { .bot(source: id, bot: "bot", chat: "daily") }
  var tree: CompanionTarget { target(nil) }
  var session: CompanionTarget { target(.chat("review-chat")) }
  var terminal: CompanionTarget { .terminal(host: id, handle: "shell") }

  /// A terminal in the Bot's folder, which stands below the Bot.
  func botTerminal(_ handle: String) -> CompanionTarget { .terminal(host: id + "|bot:bot", handle: handle) }

  func target(_ tab: OrcaWorkspaceTab.Key?) -> CompanionTarget {
    .worktree(source: id, key: .init(host: "local", worktree: "main"), tab: tab)
  }

  /// The record as Orca stores it. A reopened tunnel changes nothing but the port.
  func record(port: Int? = nil) -> JSONValue {
    [
      "id": .string(name), "name": .string(name), "createdAt": 1, "updatedAt": 1,
      "connectionDependency": "ssh-tunnel", "preferredEndpointId": "ws",
      "endpoints": [
        [
          "id": "ws", "kind": "websocket", "label": "WebSocket",
          "endpoint": .string(Self.address(port ?? self.port)), "deviceToken": "fixture",
          "publicKeyB64": .string(Data(repeating: seed, count: 32).base64EncodedString())
        ]
      ]
    ]
  }

  static func address(_ port: Int) -> String { "ws://127.0.0.1:\(port)" }
}

struct PairedFactory: OrcaTransportCreating {
  let unix: MockUnixTransport
  let peers: [String: MockWebSocketTransport]
  var disks: [String: RemoteDisk] = [:]

  func makeUnixClient(socketPath: String, authToken: String) -> any OrcaUnaryRpcTransport { unix }
  func makeWebSocketClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport {
    peers[offer.endpoint] ?? MockWebSocketTransport()
  }
  func makeTransferClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport {
    RemoteLine(disks[offer.endpoint] ?? RemoteDisk(), address: offer.endpoint)
  }
}

/// A runtime with one waiting bot, one busy chat in a project, a terminal beside it, and another terminal
/// that belongs to no project. Every runtime here issues the same IDs, as real ones may, so a row under the
/// wrong owner shows up.
func pairedAnswers(_ name: String, project: String) -> [String: JSONValue] {
  let bot: JSONValue = [
    "id": "bot", "name": .string(name + " bot"), "agent": "claude", "folderWorkspaceId": "home"
  ]
  let chat: JSONValue = [
    "chatId": "daily", "origin": "home", "title": .string(name + " daily"), "live": "needs-you",
    "lastActiveAt": 9
  ]
  let projects: JSONValue = [
    ["id": .string("github:team/" + project), "displayName": .string(project)],
    ["id": "repo:notes", "displayName": .string(name + " notes")]
  ]
  let agent: JSONValue = [
    "orcaSessionId": "review-chat", "address": "orca_session_id:review-chat", "agentType": "codex",
    "conversationName": "Review", "state": "working",
    "updatedAt": .double(Date().timeIntervalSince1970 * 1000)
  ]
  let tree: JSONValue = [
    "worktreeId": "main", "hostId": "local", "projectId": .string("github:team/" + project),
    "displayName": "main", "path": "/srv/app", "agents": [agent]
  ]
  let tab: JSONValue = [
    "id": "1", "type": "agent-session", "sessionId": "review-chat", "title": "Review", "agent": "codex"
  ]
  let terminal: JSONValue = [
    "handle": "tty", "ptyId": "pty", "worktreeId": "main", "executionHostId": "local",
    "connected": true, "worktreePath": "/srv/app"
  ]
  let shell: JSONValue = [
    "handle": "shell", "ptyId": "pty-shell", "worktreeId": "global-floating-terminal",
    "executionHostId": "local", "connected": true, "worktreePath": "/srv"
  ]
  return [
    "status.get": ["runtimeId": .string(name)],
    "bots.list": ["bots": [bot], "needsYou": ["bot": 1]],
    "bots.chatTree": ["botId": "bot", "chats": [chat]],
    "project.list": ["projects": projects],
    "worktree.ps": ["worktrees": [tree]],
    "terminal.list": ["terminals": [terminal, shell]],
    "accounts.list": ["rateLimits": [:]],
    "session.tabs.list": ["worktree": "main", "hostId": "local", "tabs": [tab]],
    "agentSession.history": [
      "page": ["sessionId": "review-chat", "items": [], "working": true, "fence": 1]
    ]
  ]
}

@MainActor
func until(
  _ condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line
) async throws {
  let end = ContinuousClock.now + .seconds(5)
  while !(await condition()) {
    guard ContinuousClock.now < end else {
      XCTFail("Not reached in time", file: file, line: line)
      throw OrcaRpcError.timeout
    }
    try await Task.sleep(for: .milliseconds(10))
  }
}

/// This Mac's Orca and two paired servers that share a project, found through a registry on disk and
/// shown by the real companion store. The default retry delay outlasts every test, so a server that
/// comes back was asked again by the step under test and not by its timer.
@MainActor
final class Rig {
  struct Rows: Equatable {
    var bots = 0
    var chats = 0
    var projects = 0
    var worktrees = 0
    var sessions = 0
    var tabs = 0
    var terminals = 0

    static let all = Rows(
      bots: 1, chats: 1, projects: 2, worktrees: 1, sessions: 1, tabs: 1, terminals: 1)
  }

  let unix = MockUnixTransport()
  let east = PairedServer(name: "East", port: 7001, seed: 1)
  let west = PairedServer(name: "West", port: 7002, seed: 2)
  /// East again, behind the port that its tunnel gets when Orca reopens it.
  let moved = MockWebSocketTransport()
  let movedPort = 7003
  let root: URL
  let app: CompanionStore
  var directory: WorkspaceDirectory { app.directory }
  var registry: URL { root.appendingPathComponent("orca-environments.json") }

  init(
    retryAfter delay: TimeInterval = 60, attemptLimit: Duration = .seconds(25),
    preferences: TestPreferences = TestPreferences()
  ) async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("forcas-paired-" + UUID().uuidString, isDirectory: true)
    let runtime = DiscoveredLocalRuntime(
      metadata: .init(
        runtimeId: "mac", pid: 1,
        transports: [.init(kind: "unix", endpoint: "/tmp/unused-forcas-mock.sock")],
        authToken: "fixture", startedAt: 0), userDataPath: folder)
    let peers = [
      PairedServer.address(east.port): east.peer, PairedServer.address(west.port): west.peer,
      PairedServer.address(movedPort): moved
    ]
    let disks = [
      PairedServer.address(east.port): east.disk, PairedServer.address(west.port): west.disk,
      PairedServer.address(movedPort): east.disk
    ]
    let primary = ForcasStore(
      credentialStore: SessionCredentials(), runtimeDiscoverer: StubRuntimeDiscoverer(runtime: runtime),
      transportFactory: PairedFactory(unix: unix, peers: peers, disks: disks),
      serveManager: MockServeProcessManager(),
      reconnectBackoff: ReconnectBackoff(
        baseDelaySeconds: delay, maxDelaySeconds: delay, jitterFraction: 0))
    primary.connection.attemptLimit = attemptLimit
    root = folder
    app = CompanionStore(primary: primary, preferences: preferences)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (method, answer) in pairedAnswers("Mac", project: "Site") { await unix.on(method) { _ in answer } }
    for (method, answer) in pairedAnswers("West", project: "App") {
      await west.peer.on(method) { _ in answer }
    }
    for (method, answer) in pairedAnswers("East", project: "App") {
      await east.peer.on(method) { _ in answer }
      await moved.on(method) { _ in answer }
    }
    try register(east.record(), west.record())
  }

  func register(_ records: JSONValue...) throws {
    let list: JSONValue = ["version": 1, "environments": .array(records)]
    try list.encodeToData().write(to: registry, options: .atomic)
  }

  /// Returns once this Mac and both servers are connected and fully listed.
  func start() async throws {
    app.start()
    try await until { rows("primary") == .all && rows(east.id) == .all && rows(west.id) == .all }
  }

  func stop() {
    app.stop()
    try? FileManager.default.removeItem(at: root)
  }

  /// The project on both servers. East is listed first, so its header belongs to East.
  var shared: CompanionTarget { .project(source: east.id, id: "github:team/App") }

  func store(_ server: PairedServer) throws -> ForcasStore {
    try XCTUnwrap(directory.additional.first { $0.id == server.id }?.session)
  }

  func isLive(_ server: PairedServer) -> Bool {
    directory.additional.contains { $0.id == server.id && $0.session.connectionStatus.isConnected }
  }

  /// What the sidebar lists for one owner.
  func rows(_ owner: String) -> Rows {
    let shown = app.snapshot
    let leaves = shown.projects.flatMap(\.leaves).filter { $0.id.owner == owner }
    return Rows(
      bots: shown.bots.filter { $0.id.owner == owner }.count,
      chats: shown.bots.flatMap(\.entries).filter { $0.id.owner == owner }.count,
      projects: shown.projects.filter { group in
        group.id.owner == owner || group.branches.contains { $0.id.owner == owner }
      }.count,
      worktrees: shown.projects.flatMap(\.branches).filter { $0.id.owner == owner }.count,
      sessions: leaves.filter { !$0.id.isTerminal }.count,
      tabs: leaves.filter { $0.id.isTerminal }.count,
      terminals: shown.terminals.flatMap(\.rows).filter { $0.id.owner == owner }.count)
  }

  /// The server goes away and refuses new connections until `restore`.
  func drop(_ server: PairedServer) async throws {
    await server.peer.setFailConnect(true)
    await server.peer.disconnect(failureReason: "gone")
    try await until { !isLive(server) && !app.hosts.contains { $0.source == server.id } }
  }

  func restore(_ server: PairedServer) async { await server.peer.setFailConnect(false) }

  /// What the bug left behind: not connected, nothing running, and no retry on its timer.
  func strand(_ server: PairedServer, as status: OrcaConnectionStatus) throws {
    let connection = try store(server).connection
    connection.reconnectTask?.cancel()
    connection.reconnectTask = nil
    connection.status = status
  }
}
