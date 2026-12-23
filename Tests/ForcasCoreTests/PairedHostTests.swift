import Foundation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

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
      let targets = [server.bot, server.tree, server.session, server.terminal]
      XCTAssertTrue(found.isSuperset(of: targets.map(QuickDestination.ID.show) + [.start(server.id)]))
      // The Bot opens it, so it has no entry of its own.
      XCTAssertFalse(found.contains(.show(server.chat)))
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
          [
            "id": "1", "type": "agent-session", "sessionId": "review-chat", "title": "Review",
            "agent": "codex"
          ],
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

  func testEveryLevelKeepsItsDraggedOrder() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let mac = CompanionTarget.bot(source: "primary", bot: "bot", chat: nil)
    XCTAssertEqual(app.snapshot.bots.map(\.id), [rig.east.bot, mac, rig.west.bot])
    app.reorder(rig.west.bot, onto: rig.east.bot)
    XCTAssertEqual(app.snapshot.bots.map(\.id), [rig.west.bot, rig.east.bot, mac])
    app.reorder(.host(rig.west.id), onto: .host("primary"))
    XCTAssertEqual(
      app.snapshot.terminals.map(\.id), [.host(rig.west.id), .host("primary"), .host(rig.east.id)])
    app.reorder(rig.west.tree, onto: rig.east.tree)
    func branches() -> [CompanionTarget]? { app.snapshot.parent(rig.east.tree)?.branches.map(\.id) }
    XCTAssertEqual(branches(), [rig.west.tree, rig.east.tree])
    let projects = app.snapshot.projects.map(\.id)
    app.reorder(try XCTUnwrap(projects.last), onto: projects[0])
    XCTAssertEqual(app.snapshot.projects.map(\.id), [projects[projects.count - 1]] + projects.dropLast())
    let moved = app.snapshot.projects.map(\.header.title)

    // Rows never leave their level or their project.
    let before = app.snapshot
    let own = try XCTUnwrap(app.snapshot.projects.flatMap(\.branches).first { $0.id.owner == "primary" })
    app.reorder(rig.west.tree, onto: own.id)
    app.reorder(rig.west.bot, onto: rig.west.tree)
    XCTAssertEqual(app.snapshot, before)

    try await rig.drop(rig.west)
    XCTAssertEqual(branches(), [rig.west.tree, rig.east.tree])
    let next = CompanionStore(primary: app.primary, preferences: app.preferences)
    next.rebuild()
    XCTAssertEqual(next.snapshot.bots.map(\.id), [rig.west.bot, rig.east.bot, mac])
    XCTAssertEqual(next.snapshot.projects.map(\.header.title), moved)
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
