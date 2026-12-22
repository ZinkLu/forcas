import Foundation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

/// One server in Orca's registry, and the transport behind its forwarded port.
private struct PairedServer: Sendable {
  let name: String
  let port: Int
  let seed: UInt8
  let peer = MockWebSocketTransport()

  var id: String { "paired:" + name }
  var bot: CompanionTarget { .bot(source: id, bot: "bot", chat: nil) }
  var chat: CompanionTarget { .bot(source: id, bot: "bot", chat: "daily") }
  var tree: CompanionTarget { target(nil) }
  var session: CompanionTarget { target(.chat("review")) }
  var terminal: CompanionTarget { .terminal(host: id, handle: "tty") }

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

private struct PairedFactory: OrcaTransportCreating {
  let unix: MockUnixTransport
  let peers: [String: MockWebSocketTransport]

  func makeUnixClient(socketPath: String, authToken: String) -> any OrcaUnaryRpcTransport { unix }
  func makeWebSocketClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport {
    peers[offer.endpoint] ?? MockWebSocketTransport()
  }
}

/// A runtime with one waiting bot, one busy chat in a project, and one terminal. Every runtime here
/// issues the same IDs, as real ones may, so a row under the wrong owner shows up.
private func answers(_ name: String, project: String) -> [String: JSONValue] {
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
    "orcaSessionId": "review", "address": "orca_session_id:review", "agentType": "codex",
    "conversationName": "Review", "state": "working",
    "updatedAt": .double(Date().timeIntervalSince1970 * 1000)
  ]
  let tree: JSONValue = [
    "worktreeId": "main", "hostId": "local", "projectId": .string("github:team/" + project),
    "displayName": "main", "path": "/srv/app", "agents": [agent]
  ]
  let tab: JSONValue = [
    "id": "1", "type": "agent-session", "sessionId": "review", "title": "Review", "agent": "codex"
  ]
  let terminal: JSONValue = [
    "handle": "tty", "ptyId": "pty", "worktreeId": "main", "executionHostId": "local",
    "connected": true, "worktreePath": "/srv/app"
  ]
  return [
    "status.get": ["runtimeId": .string(name)],
    "bots.list": ["bots": [bot], "needsYou": ["bot": 1]],
    "bots.chatTree": ["botId": "bot", "chats": [chat]],
    "project.list": ["projects": projects],
    "worktree.ps": ["worktrees": [tree]],
    "terminal.list": ["terminals": [terminal]],
    "accounts.list": ["rateLimits": [:]],
    "session.tabs.list": ["worktree": "main", "hostId": "local", "tabs": [tab]],
    "agentSession.history": [
      "page": ["sessionId": "review", "items": [], "working": true, "fence": 1]
    ]
  ]
}

@MainActor
private func until(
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
private final class Rig {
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

  let east = PairedServer(name: "East", port: 7001, seed: 1)
  let west = PairedServer(name: "West", port: 7002, seed: 2)
  /// East again, behind the port that its tunnel gets when Orca reopens it.
  let moved = MockWebSocketTransport()
  let movedPort = 7003
  let root: URL
  let app: CompanionStore
  var directory: WorkspaceDirectory { app.directory }
  var registry: URL { root.appendingPathComponent("orca-environments.json") }

  init(retryAfter delay: TimeInterval = 60, attemptLimit: Duration = .seconds(25)) async throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("forcas-paired-" + UUID().uuidString, isDirectory: true)
    let unix = MockUnixTransport()
    let runtime = DiscoveredLocalRuntime(
      metadata: .init(
        runtimeId: "mac", pid: 1,
        transports: [.init(kind: "unix", endpoint: "/tmp/unused-forcas-mock.sock")],
        authToken: "fixture", startedAt: 0), userDataPath: folder)
    let peers = [
      PairedServer.address(east.port): east.peer, PairedServer.address(west.port): west.peer,
      PairedServer.address(movedPort): moved
    ]
    let primary = ForcasStore(
      credentialStore: SessionCredentials(), runtimeDiscoverer: StubRuntimeDiscoverer(runtime: runtime),
      transportFactory: PairedFactory(unix: unix, peers: peers), serveManager: MockServeProcessManager(),
      reconnectBackoff: ReconnectBackoff(
        baseDelaySeconds: delay, maxDelaySeconds: delay, jitterFraction: 0))
    primary.connection.attemptLimit = attemptLimit
    root = folder
    app = CompanionStore(primary: primary, preferences: TestPreferences())
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (method, answer) in answers("Mac", project: "Site") { await unix.on(method) { _ in answer } }
    for (method, answer) in answers("West", project: "App") { await west.peer.on(method) { _ in answer } }
    for (method, answer) in answers("East", project: "App") {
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
      chats: shown.bots.flatMap(\.rows).filter { $0.id.owner == owner }.count,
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

/// Follows paired servers from Orca's registry to the rows in the sidebar, through every way their
/// connections can be lost.
@MainActor
final class PairedHostTests: XCTestCase {
  func testEveryRemoteEntityIsListedUnderItsOwnServer() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let shown = rig.app.snapshot
    XCTAssertEqual(Set(shown.bots.map(\.header.title)), ["East bot", "Mac bot", "West bot"])
    XCTAssertEqual(rig.app.destinations(for: rig.shared).map(\.host), ["East", "West"])
    XCTAssertEqual(shown.terminals.map(\.header.title), ["Local", "East", "West"])
    XCTAssertEqual(shown.hosts.filter { !$0.isSSH }.map(\.title), ["Local", "East", "West"])
    XCTAssertEqual(shown.indicator.waitingCount, 3)
    let found = Set(rig.app.quickJump("").map(\.id))
    for server in [rig.east, rig.west] {
      XCTAssertEqual(shown.row(server.chat)?.activity, .needsYou)
      XCTAssertEqual(shown.row(server.session)?.activity, .working)
      XCTAssertEqual(shown.row(server.terminal)?.activity, .idle)
      let targets = [server.bot, server.chat, server.tree, server.session, server.terminal]
      XCTAssertTrue(found.isSuperset(of: targets.map(QuickDestination.ID.show) + [.start(server.id)]))
    }
    try await until { rig.app.subscriptions.hostCount == 3 }
  }

  func testOfflineServerKeepsItsRowsButSaysNothingAboutThem() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    try await rig.drop(rig.east)
    let shown = app.snapshot
    XCTAssertEqual(rig.rows(rig.east.id), .all)
    XCTAssertEqual(rig.rows(rig.west.id), .all)
    XCTAssertEqual(rig.rows("primary"), .all)
    for target in [rig.east.bot, rig.east.chat, rig.east.session, rig.east.terminal] {
      XCTAssertEqual(shown.row(target)?.activity, .idle)
    }
    XCTAssertEqual(shown.row(rig.west.chat)?.activity, .needsYou)
    XCTAssertEqual(shown.row(rig.west.session)?.activity, .working)
    XCTAssertEqual(shown.indicator.waitingCount, 2)
    XCTAssertNotEqual(shown.indicator.agent?.id, rig.east.session)
    XCTAssertEqual(shown.terminals.map(\.header.title), ["Local", "East", "West"])
    XCTAssertEqual(shown.hosts.filter { !$0.isSSH }.map(\.title), ["Local", "West"])
    XCTAssertEqual(app.worktrees(for: rig.shared).map(\.host), ["East", "West"])
    XCTAssertEqual(app.destinations(for: rig.shared).map(\.host), ["West"])
  }

  func testOfflineServerRefusesNewWorkAndIsAskedAgain() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    try await rig.drop(rig.east)
    let calls = await rig.east.peer.calls.count
    let attempts = await rig.east.peer.connects
    let actions: [@MainActor () async -> Void] = [
      { await app.select(rig.east.chat) },
      { await app.select(rig.east.terminal) },
      { await app.createTerminal(in: .host(rig.east.id)) },
      { _ = await app.newChat(in: rig.east.tree) },
      { _ = await app.newWorktree(from: rig.east.tree, name: "next", base: "main") },
      { _ = await app.close(rig.east.terminal) }
    ]
    for action in actions {
      app.error = nil
      await action()
      XCTAssertEqual(app.error, "Host unavailable")
      XCTAssertNil(app.selection)
    }
    try await until { await rig.east.peer.connects > attempts }
    let later = await rig.east.peer.calls.count
    XCTAssertEqual(later, calls)

    // A project opens while any one of its servers answers.
    app.error = nil
    await app.select(rig.shared)
    XCTAssertNil(app.error)
    XCTAssertEqual(app.selection, rig.west.session)

    let connection = try rig.store(rig.east).connection
    try await until { !connection.isAttempting }
    await rig.restore(rig.east)
    await app.select(rig.east.chat)
    XCTAssertEqual(app.selection, rig.west.session)
    try await until { rig.isLive(rig.east) }
  }

  func testTabsKeptWhileOfflineExpireOnceTheServerAnswersAgain() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    await rig.east.peer.on("session.tabs.list") { _ in
      [
        "worktree": "main", "hostId": "local",
        "tabs": [
          ["id": "1", "type": "agent-session", "sessionId": "review", "title": "Review", "agent": "codex"],
          ["id": "2", "type": "agent-session", "sessionId": "draft", "title": "Draft", "agent": "codex"]
        ]
      ]
    }
    let draft = rig.east.target(.chat("draft"))
    await rig.app.loadChildren(rig.east.tree)
    XCTAssertNotNil(rig.app.snapshot.row(draft))
    try await rig.drop(rig.east)
    XCTAssertNotNil(rig.app.snapshot.row(draft))
    await rig.restore(rig.east)
    rig.app.systemDidWake()
    // Its tab may have been closed meanwhile, so only the new index decides what is open.
    try await until { rig.isLive(rig.east) && rig.app.snapshot.row(draft) == nil }
    XCTAssertEqual(rig.rows(rig.east.id), .all)
  }

  func testDroppedServerKeepsRetryingByItself() async throws {
    let rig = try await Rig(retryAfter: 0.1)
    defer { rig.stop() }
    try await rig.start()
    try await rig.drop(rig.east)
    let attempts = await rig.east.peer.connects
    try await until { await rig.east.peer.connects >= attempts + 3 }
    await rig.restore(rig.east)
    try await until { rig.isLive(rig.east) && rig.app.snapshot.indicator.waitingCount == 3 }
    XCTAssertEqual(rig.rows(rig.east.id), .all)
  }

  func testUnchangedRegistryRecoversAServerNobodyRetries() async throws {
    for status in [OrcaConnectionStatus.connecting("Connecting…"), .offline("Paired host unavailable")] {
      let rig = try await Rig()
      defer { rig.stop() }
      try await rig.start()
      try await rig.drop(rig.east)
      try rig.strand(rig.east, as: status)
      await rig.restore(rig.east)
      await rig.directory.discover()
      try await until { rig.isLive(rig.east) && rig.app.snapshot.indicator.waitingCount == 3 }
      XCTAssertEqual(rig.rows(rig.east.id), .all)
      // Rediscovery must not disturb a server that is fine.
      let healthy = await rig.west.peer.connects
      XCTAssertEqual(healthy, 1)
    }
  }

  func testCancelledAttemptNeverLosesTheServer() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let store = try rig.store(rig.east)
    let epoch = store.connectionID
    let early = Task { await store.connectBestAvailable() }
    early.cancel()
    await early.value
    XCTAssertEqual(store.connectionID, epoch)
    XCTAssertTrue(store.connectionStatus.isConnected)

    await rig.east.peer.setHoldConnect(true)
    let running = Task { await store.connectBestAvailable() }
    try await until { await rig.east.peer.connects == 2 }
    running.cancel()
    await rig.east.peer.setHoldConnect(false)
    await rig.east.peer.releaseHeldConnects()
    await running.value
    XCTAssertEqual(store.connectionStatus, .offline("Paired host unavailable"))
    XCTAssertNotNil(store.connection.reconnectTask)
    XCTAssertFalse(store.connection.isStranded)
  }

  func testHungAttemptIsReplacedAndItsLateAnswerIsIgnored() async throws {
    let rig = try await Rig(attemptLimit: .milliseconds(50))
    defer { rig.stop() }
    await rig.east.peer.setHoldConnect(true)
    rig.app.start()
    try await until {
      let attempts = await rig.east.peer.connects
      return attempts == 1 && rig.rows(rig.west.id) == .all
    }
    XCTAssertEqual(rig.rows(rig.east.id), Rig.Rows())
    await rig.east.peer.setHoldConnect(false)
    try await Task.sleep(for: .milliseconds(80))
    await rig.directory.discover()
    try await until { rig.isLive(rig.east) && rig.rows(rig.east.id) == .all }
    let epoch = try rig.store(rig.east).connectionID
    await rig.east.peer.releaseHeldConnects()
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(try rig.store(rig.east).connectionID, epoch)
    XCTAssertTrue(rig.isLive(rig.east))
  }

  func testSocketLostBeforeItIsCurrentIsNotReportedLive() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.failAfterStatus()
    rig.app.start()
    try await until { rig.rows(rig.west.id) == .all }
    let store = try rig.store(rig.east)
    try await until { store.connectionStatus == .offline("Paired host unavailable") }
    XCTAssertNotNil(store.connection.reconnectTask)
    rig.app.systemDidWake()
    try await until { rig.isLive(rig.east) && rig.rows(rig.east.id) == .all }
  }

  func testShowingTheWindowAsksOfflineServersAtOnce() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    rig.app.setVisible(false)
    try await rig.drop(rig.east)
    await rig.restore(rig.east)
    rig.app.setVisible(true)
    try await until { rig.isLive(rig.east) && rig.app.snapshot.indicator.waitingCount == 3 }
    let healthy = await rig.west.peer.connects
    XCTAssertEqual(healthy, 1)
  }

  func testWakeAsksOfflineServersAndDropsASilentSocket() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    rig.app.setVisible(false)
    try await rig.drop(rig.east)
    await rig.restore(rig.east)
    let silent = OSAllocatedUnfairLock(initialState: true)
    await rig.west.peer.on("status.get") { _ in
      if silent.withLock({ $0 }) { throw OrcaRpcError.timeout }
      return ["runtimeId": "West"]
    }
    rig.app.systemDidWake()
    try await until { rig.isLive(rig.east) && !rig.isLive(rig.west) }
    XCTAssertNotNil(try rig.store(rig.west).connection.reconnectTask)
    XCTAssertEqual(rig.rows(rig.west.id), .all)
    silent.withLock { $0 = false }
    rig.app.systemDidWake()
    try await until { rig.isLive(rig.west) && rig.app.snapshot.indicator.waitingCount == 3 }

    // An error is still an answer. Only silence says that the socket is gone.
    let store = try rig.store(rig.east)
    let epoch = store.connectionID
    await rig.east.peer.on("status.get") { _ in throw OrcaRpcError.rpcError(code: "busy", message: "") }
    await store.verifyConnection()
    XCTAssertEqual(store.connectionID, epoch)
    XCTAssertTrue(rig.isLive(rig.east))
  }

  func testMovedTunnelReconnectsTheSameServer() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let store = try rig.store(rig.east)
    try await rig.drop(rig.east)
    try rig.register(rig.east.record(port: rig.movedPort), rig.west.record())
    await rig.directory.discover()
    try await until { rig.isLive(rig.east) && rig.app.snapshot.indicator.waitingCount == 3 }
    XCTAssertTrue(try rig.store(rig.east) === store)
    XCTAssertEqual(
      store.connectionStatus, .liveWebSocket(endpoint: PairedServer.address(rig.movedPort)))
    XCTAssertEqual(rig.rows(rig.east.id), .all)
    let healthy = await rig.west.peer.connects
    XCTAssertEqual(healthy, 1)
  }

  func testMissingOrUnreadableRegistryKeepsKnownServers() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let directory = rig.directory
    try FileManager.default.removeItem(at: rig.registry)
    await directory.discover()
    XCTAssertEqual(directory.additional.map(\.id), [rig.east.id, rig.west.id])
    XCTAssertNil(directory.registryIssue)
    try Data("{".utf8).write(to: rig.registry)
    await directory.discover()
    XCTAssertEqual(directory.additional.map(\.id), [rig.east.id, rig.west.id])
    XCTAssertNotNil(directory.registryIssue)
    try rig.register(rig.east.record(), rig.west.record())
    await directory.discover()
    XCTAssertNil(directory.registryIssue)
    for server in [rig.east, rig.west] {
      let attempts = await server.peer.connects
      XCTAssertEqual(attempts, 1)
      XCTAssertEqual(rig.rows(server.id), .all)
    }
  }

  func testUnpairedServerLeavesNoRowsBehind() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    try await rig.drop(rig.east)
    try rig.register(rig.west.record())
    await rig.directory.discover()
    try await until { rig.rows(rig.east.id) == Rig.Rows() }
    XCTAssertNil(rig.app.inventories[rig.east.id])
    XCTAssertEqual(rig.rows(rig.west.id), .all)
    XCTAssertEqual(rig.rows("primary"), .all)
  }

  func testCurrentSSHAccessReplacesTheRegisteredAddress() throws {
    let key = Data(repeating: 5, count: 32).base64EncodedString()
    let direct = "ws://server.invalid:6768"
    let tunnel = PairedServer.address(50123)
    func endpoint(_ id: String, _ address: String) -> JSONValue {
      [
        "id": .string(id), "kind": "websocket", "endpoint": .string(address), "deviceToken": "fixture",
        "publicKeyB64": .string(key)
      ]
    }
    let registry: JSONValue = [
      "version": 1,
      "environments": [
        [
          "id": "server", "name": "Server", "createdAt": 10, "pairingRevision": 12,
          "preferredEndpointId": "direct", "endpoints": [endpoint("direct", direct)]
        ]
      ]
    ]
    func address(_ link: [String: JSONValue], through forwarded: String? = nil) throws -> String? {
      var link = link
      link["sshAccess"] = [
        "endpointId": "tunnel", "endpoint": endpoint("tunnel", forwarded ?? tunnel)
      ]
      let links: JSONValue = ["version": 1, "entries": ["server": .object(link)]]
      return try RegisteredRuntimeList.parse(registry, links: links).records.first?.offer?.endpoint
    }
    let current: JSONValue = ["createdAt": 10, "pairingRevision": 12, "preferredEndpointId": "direct"]
    let stale: JSONValue = ["createdAt": 10, "pairingRevision": 11, "preferredEndpointId": "direct"]
    XCTAssertEqual(try address(["binding": current]), tunnel)
    XCTAssertEqual(try address(["binding": stale, "pendingBinding": current]), tunnel)
    XCTAssertEqual(try address(["binding": stale]), direct)
    XCTAssertEqual(
      try address(["binding": current, "pendingSshAccessOperation": ["operationId": "x"]]), direct)
    // A tunnel ends on this Mac. Anything else is not one, and must not hide the server either.
    XCTAssertEqual(try address(["binding": current], through: "ws://other.invalid:1"), direct)
  }

  func testFailedLaunchKeepsItsMessageAndARetry() async throws {
    let failure = OrcaRpcError.timeout
    let store = ForcasStore(
      credentialStore: SessionCredentials(), runtimeDiscoverer: StubRuntimeDiscoverer(runtime: nil),
      transportFactory: PairedFactory(unix: MockUnixTransport(), peers: [:]),
      serveManager: MockServeProcessManager(failure: failure),
      reconnectBackoff: ReconnectBackoff(baseDelaySeconds: 0.1, maxDelaySeconds: 0.1, jitterFraction: 0))
    defer { store.stop() }
    await store.launchLocalOrcaServe()
    XCTAssertEqual(store.connectionStatus, .offline(failure.localizedDescription))
    XCTAssertNotNil(store.connection.reconnectTask)
    try await until { store.connectionStatus == .offline("No running Orca or `orca serve` found") }
    XCTAssertEqual(store.lastErrorMessage, failure.localizedDescription)
    XCTAssertNotNil(store.connection.reconnectTask)
  }
}
