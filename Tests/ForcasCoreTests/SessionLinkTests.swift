import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class SessionLinkTests: XCTestCase {
  private func companion(local: Bool = false) -> CompanionStore {
    let session = ForcasStore()
    session.remoteIdentity = local ? nil : Data([1])
    session.runtimeIsLocal = local
    session.connectionStatus = .liveWebSocket(endpoint: "test")
    session.activeSessionId = "chat"
    session.selectedBotId = "bot"
    session.bots = [.init(id: "bot", name: "Bot", agent: "agent", folderWorkspaceId: "folder")]
    let store = CompanionStore(primary: session)
    store.selection = .bot(source: "primary", bot: "bot", chat: "chat")
    store.forwards.makePaired = { _, failure in
      PairedPortTunnel(onFailure: failure) { EchoPortRuntime(receive: $0) }
    }
    return store
  }

  private func terminal(_ host: String = "local") throws -> OrcaTerminal {
    try XCTUnwrap(
      OrcaTerminal([
        "handle": "tty", "ptyId": "pty", "incarnationId": "instance", "connected": true,
        "executionHostId": .string(host), "worktreeId": "global-floating-terminal"
      ]))
  }

  func testExplicitWebPortsPreserveEncodedPathQueryAndFragment() throws {
    let tail = "/a%2Fb/%E6%B5%8B?tab=api&x=a+b&x=%26%23#auth%2Fv1"
    for scheme in ["http", "https"] {
      for host in ["localhost", "LOCALHOST", "127.0.0.1", "[::1]"] {
        let original = try XCTUnwrap(URL(string: "\(scheme)://\(host):3000\(tail)"))
        let link = try XCTUnwrap(LoopbackLink(original))
        XCTAssertEqual(link.port, 3000)
        XCTAssertEqual(try link.mapped(to: 4500).absoluteString, "\(scheme)://127.0.0.1:4500\(tail)")
      }
    }
    for text in [
      "https://example.com:3000", "https://localhost.example.org:3000", "http://localhost/docs",
      "http://[::1]/", "http://127.0.0.1", "ftp://localhost:21", "http://0.0.0.0:80"
    ] {
      XCTAssertNil(LoopbackLink(try XCTUnwrap(URL(string: text))))
    }
  }

  func testLocalAndPublicClicksDoNotStartForwards() async throws {
    let app = companion(local: true)
    let origin = try XCTUnwrap(app.chatLinkOrigin(for: app.session))
    let local = try XCTUnwrap(URL(string: "http://localhost:3000/docs"))
    let noPort = try XCTUnwrap(URL(string: "https://localhost/docs"))
    let web = try XCTUnwrap(URL(string: "https://github.com:443/path"))
    var opened: [URL] = []
    await app.openSessionLink(local, from: origin) { opened.append($0) }
    await app.openSessionLink(web, from: nil) { opened.append($0) }
    await app.openSessionLink(noPort, from: nil) { opened.append($0) }
    XCTAssertEqual(opened, [local, web, noPort])
    XCTAssertTrue(app.forwards.active.isEmpty)
    XCTAssertNil(app.error)
  }

  func testChatWorktreeWorkerAndTerminalUseTheProducingSession() throws {
    let app = companion()
    let source = try XCTUnwrap(app.source)
    let origin = try XCTUnwrap(app.chatLinkOrigin(for: app.session))
    let tree = OrcaWorkspace.Key(host: "local", worktree: "tree")
    app.selection = .worktree(source: source.id, key: tree, tab: .chat("chat"))
    app.session.navigation.sidebar = .projects
    app.session.navigation.worktreeID = tree
    XCTAssertEqual(app.chatLinkOrigin(for: app.session), origin)
    app.session.activeSessionId = "worker"
    XCTAssertNil(app.chatLinkOrigin(for: app.session))
    app.selection = .bot(source: "other", bot: "bot", chat: "chat")
    app.workerView = .init(
      link: try XCTUnwrap(WorkerLink(dispatch: "dispatch")), content: .chat(session: "worker"),
      worker: nil, source: source.id, host: "Host", workspace: tree)
    XCTAssertEqual(app.chatLinkOrigin(for: app.session), origin)
    XCTAssertNil(app.chatLinkOrigin(for: ForcasStore()))
    XCTAssertEqual(app.terminalLinkOrigin(try terminal(), on: source, state: .init()), origin)
  }

  func testTrackedSSHAndRegisteredTargetsRequireReliableAttribution() async throws {
    let app = companion(local: true)
    let source = try XCTUnwrap(app.source)
    let tty = try terminal()
    var state = TerminalLiveState()
    XCTAssertEqual(
      app.terminalLinkOrigin(tty, on: source, state: state), app.chatLinkOrigin(for: app.session))
    state.startCommand("exec /usr/bin/ssh -- box")
    XCTAssertNil(app.terminalLinkOrigin(tty, on: source, state: state))
    app.sshSessions[app.terminalKey(tty, source: source.id)] = "box"
    let direct = try XCTUnwrap(app.terminalLinkOrigin(tty, on: source, state: state))
    let alias = try await app.sshAlias(for: direct, on: source)
    XCTAssertEqual(alias, "box")
    XCTAssertThrowsError(try PortDestination(source: source, alias: "-F", port: 3000))
    let registered = try XCTUnwrap(app.terminalLinkOrigin(try terminal("ssh:id"), on: source, state: .init()))
    let unix = MockUnixTransport()
    app.session.connection.unixClient = unix
    await unix.on("ssh.listEditableTargets") { _ in
      ["targets": [["id": "id", "configHost": "box", "host": "box.example", "port": 22, "username": "me"]]]
    }
    let url = try XCTUnwrap(URL(string: "http://localhost:3000/"))
    app.aliases = [.init(alias: "box", hostname: "other", user: "me")]
    await app.openSessionLink(url, from: registered) { _ in XCTFail("Unknown SSH target") }
    XCTAssertEqual(app.failedLink, url)
    app.aliases = [.init(alias: "box", hostname: "box.example", user: "me")]
    let matched = try await app.sshAlias(for: registered, on: source)
    XCTAssertEqual(matched, alias)
    app.targets[source.id] = [
      try XCTUnwrap(OrcaHostSummary(["id": "id", "label": "box", "connected": false]))
    ]
    await app.openSessionLink(url, from: registered) { _ in XCTFail("Disconnected SSH target") }
    XCTAssertEqual(app.error, PortIssue.unknownHost.localizedDescription)
    XCTAssertTrue(app.forwards.active.isEmpty)
  }

  func testConcurrentClicksWaitForReadyAndShareOneManagedListenerOnABusyPort() async throws {
    let app = companion()
    defer { app.forwards.stop() }
    let occupied = try LoopbackEndpoint()
    defer { withExtendedLifetime(occupied) {} }
    let url = try XCTUnwrap(URL(string: "https://[::1]:\(occupied.port)/docs?tab=api#auth"))
    let origin = try XCTUnwrap(app.chatLinkOrigin(for: app.session))
    let (gate, signal) = AsyncStream<Void>.makeStream()
    var launches = 0
    app.forwards.makePaired = { _, failure in
      launches += 1
      return PairedPortTunnel(onFailure: failure) { EchoPortRuntime(gate: gate, receive: $0) }
    }
    var opened: [URL] = []
    let clicks = (0..<6).map { _ in
      Task { await app.openSessionLink(url, from: origin) { opened.append($0) } }
    }
    for _ in 0..<100 where launches == 0 { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(launches, 1)
    XCTAssertTrue(app.forwards.active.isEmpty)
    XCTAssertTrue(opened.isEmpty)
    signal.finish()
    for click in clicks { await click.value }
    let rule = try XCTUnwrap(app.forwards.active.first)
    XCTAssertEqual(app.forwards.active.count, 1)
    XCTAssertEqual(launches, 1)
    XCTAssertTrue(rule.managed)
    XCTAssertNotEqual(rule.local, occupied.port)
    XCTAssertEqual(rule.remote, occupied.port)
    XCTAssertEqual(opened.count, clicks.count)
    XCTAssertEqual(Set(opened.map(\.absoluteString)), ["https://127.0.0.1:\(rule.local)/docs?tab=api#auth"])
    XCTAssertNoThrow(try LoopbackEndpoint(connectingTo: rule.local))
    await app.forwards.close(rule.id)
    let ready = await app.forwards.isReady(rule)
    XCTAssertFalse(ready)
    XCTAssertTrue(app.forwards.active.isEmpty)
  }

  func testPreferredPortTakenDuringHandshakeIsRetriedOnAnotherPort() async throws {
    let app = companion()
    defer { app.forwards.stop() }
    let port = try LoopbackEndpoint.availablePort()
    let url = try XCTUnwrap(URL(string: "http://localhost:\(port)/"))
    let origin = try XCTUnwrap(app.chatLinkOrigin(for: app.session))
    var occupant: LoopbackEndpoint?
    app.forwards.makePaired = { _, failure in
      if occupant == nil { occupant = try? LoopbackEndpoint(listeningOn: port) }
      return PairedPortTunnel(onFailure: failure) { EchoPortRuntime(receive: $0) }
    }
    var opened: URL?
    await app.openSessionLink(url, from: origin) { opened = $0 }
    XCTAssertEqual(occupant?.port, port)
    let local = try XCTUnwrap(opened?.port)
    XCTAssertNotEqual(local, Int(port))
    XCTAssertEqual(app.forwards.active.map(\.local), [UInt16(local)])
    XCTAssertNil(app.error)
  }

  func testDifferentHostsCanStartOnTheSameRemotePortTogether() async throws {
    let app = companion()
    let other = companion()
    other.session.remoteIdentity = Data([2])
    let center = app.forwards
    defer { center.stop() }
    let a = try XCTUnwrap(app.source)
    let b = try XCTUnwrap(other.source)
    let port = try LoopbackEndpoint.availablePort()
    let first = try PortDestination(source: a, alias: nil, port: port)
    let second = try PortDestination(source: b, alias: nil, port: port)
    async let one = center.forward(first, on: a, title: "Host")
    async let two = center.forward(second, on: b, title: "Host")
    let (left, right) = try await (one, two)
    XCTAssertNotEqual(left.local, right.local)
    XCTAssertTrue([left.local, right.local].contains(port))
    XCTAssertEqual(center.active.count, 2)
    let again = try await center.forward(first, on: a, title: "Renamed")
    XCTAssertEqual(again.id, left.id)
  }

  func testStopCancelsPendingForwardsAndLateReadinessCannotOpenALink() async throws {
    let app = companion()
    let (gate, signal) = AsyncStream<Void>.makeStream()
    var started = false
    app.forwards.makePaired = { _, failure in
      started = true
      return PairedPortTunnel(onFailure: failure) { EchoPortRuntime(gate: gate, receive: $0) }
    }
    let origin = try XCTUnwrap(app.chatLinkOrigin(for: app.session))
    let url = try XCTUnwrap(URL(string: "http://localhost:3000/"))
    let click = Task {
      await app.openSessionLink(url, from: origin) { _ in XCTFail("Cancelled forward") }
    }
    for _ in 0..<100 where !started { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertTrue(started)
    app.forwards.stop()
    signal.finish()
    await click.value
    XCTAssertTrue(app.forwards.active.isEmpty)
  }

  func testManualRuleReusedOnlyByItsAuthenticatedHost() async throws {
    let app = companion()
    defer { app.forwards.stop() }
    let first = try XCTUnwrap(app.chatLinkOrigin(for: app.session))
    let remote = try LoopbackEndpoint.availablePort()
    let local = try LoopbackEndpoint.availablePort()
    let url = try XCTUnwrap(URL(string: "http://localhost:\(remote)"))
    let host = CompanionHost(id: "primary", source: "primary", title: "Same", connected: true)
    await app.forwards.add(host: host, local: local, remote: remote, directory: app.directory)
    let manual = try XCTUnwrap(app.forwards.active.first)
    var opened: [URL] = []
    await app.openSessionLink(url, from: first) { opened.append($0) }
    XCTAssertEqual(app.forwards.active, [manual])
    app.session.remoteIdentity = Data([2])
    app.session.connectionID = UUID()
    let second = try XCTUnwrap(app.chatLinkOrigin(for: app.session))
    await app.openSessionLink(url, from: second) { opened.append($0) }
    await app.openSessionLink(url, from: second) { opened.append($0) }
    XCTAssertEqual(opened.map(\.port), [Int(local), Int(remote), Int(remote)])
    XCTAssertEqual(app.forwards.active.count, 2)
    await app.openSessionLink(url, from: first) { _ in XCTFail("Preview outlived the old connection") }
    XCTAssertEqual(app.failedLink, url)
  }

  func testUnknownDisconnectedFailedAndTimedOutNeverOpenTheOriginal() async throws {
    let app = companion()
    defer { app.forwards.stop() }
    let origin = try XCTUnwrap(app.chatLinkOrigin(for: app.session))
    let url = try XCTUnwrap(URL(string: "http://localhost:3000/docs?tab=api#auth"))
    func reject(_ source: SessionLinkOrigin?, _ expected: PortIssue) async {
      app.error = nil
      XCTAssertNil(app.failedLink)
      await app.openSessionLink(url, from: source) { _ in XCTFail("Never fall back to the Mac") }
      XCTAssertEqual(app.failedLink, url)
      XCTAssertEqual(app.error, expected.localizedDescription)
      XCTAssertTrue(app.forwards.active.isEmpty)
    }
    await reject(nil, .unknownHost)
    app.session.connectionStatus = .offline("Offline")
    await reject(origin, .disconnected)
    app.session.connectionStatus = .liveWebSocket(endpoint: "test")
    app.forwards.makePaired = { _, failure in
      PairedPortTunnel(onFailure: failure) { EchoPortRuntime(approved: false, receive: $0) }
    }
    await reject(origin, .unavailable)
    let (gate, signal) = AsyncStream<Void>.makeStream()
    app.forwards.makePaired = { _, failure in
      PairedPortTunnel(onFailure: failure) { EchoPortRuntime(gate: gate, receive: $0) }
    }
    app.forwards.startupTimeout = .milliseconds(50)
    await reject(origin, .timedOut)
    signal.finish()
    XCTAssertTrue(app.forwards.active.isEmpty)
  }
}
