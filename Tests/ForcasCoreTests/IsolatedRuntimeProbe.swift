import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// Only the dedicated harness creates a fresh, empty test runtime. Never mutate a discovered
/// desktop runtime, print credentials, use a saved pairing or type into a preexisting PTY.
final class IsolatedRuntimeProbe: XCTestCase {
  @MainActor private var scratch: URL?

  @MainActor
  func testTerminalAndWorkspaceRoundTrip() async throws {
    let environment = ProcessInfo.processInfo.environment
    guard let expected = environment["FORCAS_TEST_SERVER_PID"].flatMap(Int.init),
      let port = environment["FORCAS_TEST_SERVER_PORT"].flatMap(UInt16.init),
      let profile = environment["ORCA_USER_DATA_PATH"]
    else { throw XCTSkip("Run make probe-isolated for the private runtime round trip.") }
    let root = URL(fileURLWithPath: profile).resolvingSymlinksInPath()
    guard root.lastPathComponent == "profile",
      root.deletingLastPathComponent().lastPathComponent.hasPrefix("forcas-pty-"),
      root.deletingLastPathComponent().deletingLastPathComponent().path
        == URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath().path
    else { return XCTFail("Private profile path is not in the task temporary directory") }
    guard let server = OrcaRuntimeMetadata.discoverLocal(), server.metadata.pid == expected,
      server.userDataPath.resolvingSymlinksInPath().path == root.path
    else { return XCTFail("Private metadata did not match the verified runtime process") }
    guard let address = server.metadata.websocketEndpoint,
      URL(string: address)?.host == "127.0.0.1", URL(string: address)?.port == Int(port)
    else { return XCTFail("Private WebSocket address did not match the loopback port") }
    scratch = root.deletingLastPathComponent().appending(path: "tmp")
    let credentials = SessionCredentials()
    let store = ForcasStore(credentialStore: credentials)
    defer { store.stop() }
    await store.connectBestAvailable()
    guard case .liveUnix(let id) = store.connectionStatus, id == server.metadata.runtimeId,
      let client = store.transport
    else { return XCTFail("Private Unix discovery failed") }
    let inventory = try await CompanionRPC(client).terminals()
    guard inventory.isEmpty else { return XCTFail("Test profile already has terminals") }
    let app = CompanionStore(primary: store, preferences: TestPreferences())
    try await checkRegisteredHost(over: client, port: port, app: app)
    guard case .liveUnix = store.connectionStatus, store.terminal.selection == nil else {
      return XCTFail("The paired terminal must not attach through the primary connection")
    }
    try await checkTerminal(
      app: app, host: "primary", store: store, recovery: desktopOffer(over: client, port: port))
    XCTAssertTrue(store.runtimeIsLocal)
    XCTAssertTrue(credentials.loadPairingOffer() == nil)
    let home = root.deletingLastPathComponent().appending(path: "home")
    let fixture = try await checkFiles(in: home, store: store)
    app.rebuild()
    let project = CompanionTarget.worktree(source: "primary", key: fixture.id, tab: nil)
    await app.createTerminal(in: project)
    guard let tab = app.selection, tab.isTerminal, tab.mode == .projects,
      app.terminalSelection?.workspace == fixture.id, let branch = app.snapshot.parent(tab)
    else { return XCTFail("A project terminal must appear inside the selected worktree") }
    XCTAssertTrue(branch.leaves.contains(where: { $0.id == tab }))
    let closedTab = await app.close(tab)
    XCTAssertTrue(closedTab)
    XCTAssertEqual(app.retainedContext, project)
    XCTAssertNotNil(app.snapshot.parent(project))
    app.sidebarAction()
    XCTAssertNil(app.snapshot.parent(project))
    try await checkWorktree(in: home, fixture: fixture, parent: project, app: app)
  }

  @MainActor
  func verifyTerminalQueries(_ session: TerminalSession, path: String) async throws {
    // This command runs only on the newly created disposable PTY. Read in raw mode, and
    // verify the actual VT220 answer rather than a substring that could be command echo.
    let probe = #"""
      import os, re, select, termios, time, tty

      def read(timeout):
          return os.read(0, 32768) if select.select([0], [], [], timeout)[0] else b""

      def ask(request, timeout):
          start = time.monotonic()
          os.write(1, request)
          result = read(timeout)
          elapsed = int((time.monotonic() - start) * 1000)
          return result + read(0.1), elapsed

      saved = termios.tcgetattr(0)
      try:
          tty.setraw(0)
          data, ms = ask(b"\x1b[c", 2)
          batch = time.monotonic()
          os.write(1, b"\x1b[>c\x1b[6n\x1b]10;?\x07\x1b]11;?\x07")
          extra = b""
          counts = [0] * 4
          last = -1
          while len(extra) < 1024:
              block = read(0.1 if min(counts) else 1)
              if not block:
                  break
              extra += block
              last = int((time.monotonic() - batch) * 1000)
              counts = [
                  extra.count(b"\x1b[>1;0;0c"),
                  len(re.findall(rb"\x1b\[\d+;\d+R", extra)),
                  extra.count(b"\x1b]10;rgb:"),
                  extra.count(b"\x1b]11;rgb:")
              ]
          single, solo = ask(b"\x1b]11;?\x07", 1)
          os.write(1, b"\x1b]10;?\x07\x1b]11;?\x07")
          pair = read(1)
          if pair.count(b";rgb:") < 2:
              pair += read(1)
          pair += read(0.1)
          expected = b"\x1b[200~" + "好🌙q".encode() * 12000 + b"\x1b[201~"
          os.write(1, b"\x1b[?2004h\r\nPASTE_READY\r\n")
          body = bytearray()
          while len(body) < len(expected):
              block = read(3)
              if not block:
                  break
              body.extend(block)
          body.extend(read(0.1))
      finally:
          os.write(1, b"\x1b[?2004l")
          termios.tcsetattr(0, termios.TCSANOW, saved)
      print("PASTE_OK" if body == expected else "PASTE_FAIL", len(body))
      print("COLORS", pair.count(b"\x1b]10;rgb:"), pair.count(b"\x1b]11;rgb:"))
      print("DA1_OK" if data == b"\x1b[?62;22c" else "DA1_FAIL", ms,
            "QUERIES", *counts, "BATCH", last, "SOLO", single.count(b"\x1b]11;rgb:"), solo)
      """#
    // Keep the diagnostic itself out of the terminal input queue and its echo.
    let script = try XCTUnwrap(scratch).appending(path: UUID().uuidString + ".py")
    try probe.write(to: script, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: script) }
    let pathArgument = script.path.replacingOccurrences(of: "'", with: "'\\''")
    session.type("/usr/bin/python3 '\(pathArgument)'\r")
    for _ in 0..<160 where session.screen?.visibleText.contains("PASTE_READY") != true {
      try await Task.sleep(for: .milliseconds(40))
    }
    guard let screen = session.screen, screen.visibleText.contains("PASTE_READY"), screen.bracketedPaste,
      !screen.visibleText.contains("PASTE_FAIL")
    else { throw OrcaRpcError.timeout }
    session.input(.paste(String(repeating: "好🌙q", count: 12_000)))
    for _ in 0..<100 where session.screen?.visibleText.contains("DA1_OK ") != true {
      if session.screen?.visibleText.contains("DA1_FAIL ") == true { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    let match = session.screen?.visibleText.firstMatch(of: /DA1_OK (\d+)/)
    guard let match, let latency = Int(match.1) else {
      return XCTFail("Missing or duplicate DA1 reply")
    }
    print("Private PTY \(path) DA1 round trip \(latency) ms")
    XCTAssertLessThan(latency, 2000)
    guard session.screen?.visibleText.contains("PASTE_OK 96012") == true else {
      return XCTFail("The PTY did not receive the complete bracketed UTF-8 paste")
    }
    print("Private PTY \(path) verified 96012 paste bytes")
    XCTAssertTrue(session.screen?.visibleText.contains("COLORS 1 1") == true)
    let counts = session.screen?.visibleText.firstMatch(of: /QUERIES (\d+ \d+ \d+ \d+)/)
    XCTAssertEqual(counts.map { String($0.1) }, "1 1 1 1")
    if let counts { print("Private PTY \(path) DA2 CPR OSC10 OSC11 counts \(counts.1)") }
    let timings = try XCTUnwrap(session.screen?.visibleText.firstMatch(of: /BATCH (\d+) SOLO (\d+) (\d+)/))
    XCTAssertEqual(timings.2, "1")
    print("Private PTY \(path) batch \(timings.1) ms, standalone OSC 11 \(timings.3) ms")
  }

  @MainActor
  private func desktopOffer(
    over client: any OrcaUnaryRpcTransport, port: UInt16
  ) async throws -> OrcaPairingOffer {
    let response = try await client.call(
      method: "pairing.createOffer", params: ["scope": "runtime", "address": "127.0.0.1"])
    guard let raw = response["pairingUrl"]?.stringValue,
      let offer = try? OrcaPairingParser.parse(raw), let url = URL(string: offer.endpoint),
      url.scheme == "ws", url.host == "127.0.0.1", url.port == Int(port)
    else { throw OrcaRpcError.invalidResponse }
    return offer
  }

  @MainActor
  private func checkTerminal(
    app: CompanionStore, host: String, store: ForcasStore,
    recovery: OrcaPairingOffer
  ) async throws {
    app.rebuild()
    await app.createTerminal(in: .host(host))
    guard store.wsClient != nil else { return XCTFail("Loopback stream upgrade failed") }
    guard let target = app.selection, let tty = app.terminalSelection, tty.workspace == .floating,
      tty.connected, tty.writable, app.error == nil
    else { return XCTFail("Could not create and select a live floating terminal") }
    XCTAssertTrue(app.session === store)
    let session = store.terminal
    var task = Task { await app.observeSelection() }
    defer { task.cancel() }
    for _ in 0..<200 where !session.canControl && session.issue == nil {
      try await Task.sleep(for: .milliseconds(50))
    }
    guard session.canControl, session.selection?.isSameProcess(as: tty) == true else {
      return XCTFail("Could not attach to the created terminal")
    }
    let viewport = TerminalViewport(columns: 84, rows: 24)
    session.updateViewport(viewport)
    session.setControl(true)
    for _ in 0..<100 where session.screen?.viewport != viewport {
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertEqual(session.screen?.viewport, viewport)
    // The expected string is absent from the input. Terminal echo alone cannot satisfy this check.
    session.type("printf 'FORCAS_%s_%s\\n' LIVE PTY\r")
    for _ in 0..<150 where session.screen?.visibleText.contains("FORCAS_LIVE_PTY") != true {
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertTrue(session.screen?.visibleText.contains("FORCAS_LIVE_PTY") == true)
    try await verifyTerminalQueries(session, path: "mux")
    let transport = try XCTUnwrap(store.transport as? any OrcaTerminalTransport)
    try await verifyTerminalInteraction(session, terminal: tty, transport: transport)
    // Login shells can reset HOME and the private profile may lack startup hooks.
    session.type("cd Fixture && printf '\\033]7;file://localhost%s\\007' \"$PWD\"\r")
    for _ in 0..<100 where session.liveState.directoryPath?.hasSuffix("/Fixture") != true {
      try await Task.sleep(for: .milliseconds(40))
    }
    XCTAssertTrue(session.liveState.directoryPath?.hasSuffix("/Fixture") == true)
    print("Private PTY directory update from \(String(describing: session.liveState.directorySource))")
    session.type(
      "printf '\\033]133;C;cmdline_url=swift%%20test\\007'; sleep 1; printf '\\033]133;D;42\\007'\r")
    for _ in 0..<70 where app.selected?.icon != .asset("swift") {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(app.selected?.title, "swift")
    XCTAssertEqual(app.selected?.activity, .working)
    for _ in 0..<100 where app.selected?.title != "Fixture" {
      try await Task.sleep(for: .milliseconds(30))
    }
    XCTAssertEqual(app.selected?.title, "Fixture")
    XCTAssertEqual(app.selected?.icon, .asset("terminal"))
    XCTAssertEqual(app.selected?.activity, .idle)
    // Let prompt and command-end frames drain before suspending a quiet viewer.
    try await Task.sleep(for: .milliseconds(150))
    let slot = try XCTUnwrap(session.activeMultiplexSlot)
    task.cancel()
    await task.value
    let switchStart = ContinuousClock.now
    task = Task { await app.observeSelection() }
    for _ in 0..<500 where !session.canControl { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertTrue(session.canControl)
    XCTAssertEqual(session.activeMultiplexSlot, slot)
    let elapsed = switchStart.duration(to: .now)
    print("Private PTY warm switch after liveness check \(elapsed)")
    session.setControl(true)
    session.type("printf 'WARM_%s\\n' READY; sleep 0.6; printf 'HIDDEN_%s\\n' OUTPUT\r")
    for _ in 0..<120 where session.screen?.visibleText.contains("WARM_READY") != true {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(session.screen?.visibleText.contains("WARM_READY") == true)
    task.cancel()
    await task.value
    try await Task.sleep(for: .milliseconds(850))
    task = Task { await app.observeSelection() }
    for _ in 0..<200 where !session.canControl { try await Task.sleep(for: .milliseconds(15)) }
    XCTAssertTrue(session.canControl)
    XCTAssertNotEqual(try XCTUnwrap(session.activeMultiplexSlot), slot)
    XCTAssertTrue(session.screen?.visibleText.contains("HIDDEN_OUTPUT") == true)
    session.setControl(true)
    let cleared = await session.clearScrollback()
    XCTAssertEqual(cleared, .synchronized)
    XCTAssertEqual(session.screen?.totalRows, session.screen?.viewport.rows)
    XCTAssertFalse(session.screen?.visibleText.contains("DA1_OK") == true)
    task.cancel()
    await task.value
    try await verifyRecovery(tty, over: recovery)
    let closed = await app.close(target)
    XCTAssertTrue(closed)
    XCTAssertNil(app.terminalSelection)
    XCTAssertEqual(app.retainedContext, .host(host))
    app.sidebarAction()
    XCTAssertTrue(app.snapshot.terminals.isEmpty)
    if let transport = store.transport {
      let active = try await CompanionRPC(transport).terminals()
      XCTAssertFalse(active.contains { $0.connected && $0.isSameProcess(as: tty) })
    } else {
      XCTFail("Test transport disconnected before close verification")
    }
  }

  @MainActor
  private func checkWorktree(
    in home: URL, fixture: OrcaWorkspace, parent: CompanionTarget, app: CompanionStore
  ) async throws {
    let repo = try XCTUnwrap(fixture.repoId)
    let client = try XCTUnwrap(app.primary.transport)
    let output = home.appending(path: "Worktrees")
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
    let result = try await client.call(
      method: "repo.update",
      params: ["repo": .string("id:" + repo), "updates": ["worktreeBasePath": .string(output.path)]])
    guard result["repo"]?["id"]?.stringValue == repo,
      result["repo"]?["worktreeBasePath"]?.stringValue == output.path
    else { return XCTFail("Private worktree output directory could not be verified") }
    let draft = NewOrcaWorktree(
      repository: repo, repositoryHost: "local", name: "fixture-probe", branch: "fixture-probe",
      base: "main")
    let launched = await app.start(NewTask(.terminal, in: .newWorktree(source: parent.owner, draft)))
    guard launched != nil, case .worktree(let source, let key, .some) = app.selection,
      source == "primary", key != fixture.id,
      let tree = app.tree(source, key)?.workspace, let path = tree.path, tree.repoId == repo,
      URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(output.path + "/")
    else { return XCTFail("The new worktree was missing from the private project catalog") }
    let url = URL(fileURLWithPath: path).appending(path: "Sources/Feature.swift")
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "let probe = 1\n")
    let rpc = CompanionRPC(client)
    let shells = try await rpc.terminals(workspace: key).filter(\.connected)
    XCTAssertEqual(shells.count, 1, "Opening a new worktree should not duplicate a host-provided shell")
    XCTAssertTrue(shells.first?.id == app.terminalSelection?.id)
    // An explicit request on an existing worktree must still create a distinct shell.
    let second = await app.start(
      NewTask(.terminal, in: .existing(.worktree(source: source, key: key, tab: nil))))
    let active = try await rpc.terminals(workspace: key).filter(\.connected)
    XCTAssertNotNil(second)
    XCTAssertEqual(active.count, 2)
    XCTAssertTrue(active.contains { $0.id == app.terminalSelection?.id && $0.id != shells.first?.id })
    for shell in active { try await rpc.close(shell) }
    let survivors = try await rpc.terminals().filter(\.connected)
    XCTAssertTrue(survivors.isEmpty)
  }

  @MainActor
  private func checkRegisteredHost(
    over client: any OrcaUnaryRpcTransport, port: UInt16, app: CompanionStore
  ) async throws {
    // Exercise the paired desktop protocol on this disposable server only.
    let offer = try await desktopOffer(over: client, port: port)
    let host = RegisteredRuntime(id: "private", name: "Fixture", offer: offer)
    app.directory.install(.init(records: [host], partial: false))
    defer { app.directory.install(.init(records: [], partial: false)) }
    let store = try XCTUnwrap(app.directory.additional.first(where: { $0.id == host.id })?.session)
    for _ in 0..<200 where !store.connectionStatus.isConnected || store.navigation.catalog == nil {
      try await Task.sleep(for: .milliseconds(50))
    }
    guard store.wsClient != nil, !store.runtimeIsLocal, store.navigation.catalog != nil,
      let paired = store.portTunnel(onFailure: { XCTFail("Private forward disconnected") })
    else { return XCTFail("The private paired route did not become available") }
    try await checkForward(paired)
    try await checkTerminal(
      app: app, host: host.id, store: store, recovery: desktopOffer(over: client, port: port))
  }

  @MainActor
  private func checkForward(_ paired: PairedPortTunnel) async throws {
    let server = try LoopbackEndpoint()
    let local = try LoopbackEndpoint.availablePort()
    let tunnel = LoopbackTunnel(local: local, remote: server.port, paired: paired)
    do {
      try await paired.start()
      try await tunnel.start()
      // Exceed the initial 256 KiB grant in each direction and half-close the last request.
      let rounds = 9
      let request = Data(repeating: 0x41, count: 48_123)
      let reply = Data(repeating: 0x42, count: 51_234)
      let result = try await Task.detached {
        try server.exchange(via: local, request: request, response: reply, rounds: rounds)
      }.value
      XCTAssertTrue(result.0 == Data(repeating: 0x41, count: request.count * rounds))
      XCTAssertTrue(result.1 == Data(repeating: 0x42, count: reply.count * rounds))
    } catch {
      await tunnel.stop()
      throw error
    }
    await tunnel.stop()
  }

  @MainActor
  private func checkFiles(in home: URL, store: ForcasStore) async throws -> OrcaWorkspace {
    let directory = home.appending(path: "Fixture")
    let relative = ["Sources", "Feature.swift"]
    let file = directory.appending(path: relative.joined(separator: "/"))
    guard file.resolvingSymlinksInPath().path == file.path,
      try String(contentsOf: file, encoding: .utf8) == "let probe = 2\n",
      let transport = store.transport
    else { throw OrcaFileProblem.invalidPath }
    let projects = ProjectClient(transport, capabilities: OrcaHostCapabilities(status: [:]), isPaired: false)
    let repo = try await projects.add(directory.path, isRepository: true).id
    await store.reloadWorkspaces()
    guard let workspace = store.navigation.catalog?.workspaces.first(where: { $0.repoId == repo }),
      let path = workspace.path,
      URL(fileURLWithPath: path).resolvingSymlinksInPath().path == directory.path
    else { throw OrcaFileProblem.invalidPath }
    let rpc = OrcaFileClient(transport, workspace: workspace.id)
    let service = WorkspaceExplorerService(
      transport: rpc, host: "private-host", root: path,
      cache: RemoteFileCache(directory: home.appending(path: "cache")))
    let entries = try await service.children(at: ["Sources"])
    XCTAssertEqual(entries.map(\.components), [["Sources", "Added.swift"], relative])
    let status = try await rpc.status()
    XCTAssertEqual(status["Sources/Feature.swift"], "M")
    XCTAssertEqual(status["Sources/Added.swift"], "A")
    let matches = try await rpc.search("Feature")
    XCTAssertTrue(matches.contains("Sources/Feature.swift"))
    let original = try await service.read(relative, status: "M")
    XCTAssertEqual(original.content, .text("let probe = 2\n", markers: [1: "M"]))
    XCTAssertFalse(original.cached)
    let cached = try await service.read(relative, status: "M")
    XCTAssertTrue(cached.cached)
    XCTAssertEqual(cached.content, original.content)
    let updated = try await service.save(cached, text: "let probe = 3\n", status: "M")
    XCTAssertEqual(updated.text, "let probe = 3\n")
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), updated.text)
    try "let probe = 4\n".write(to: file, atomically: true, encoding: .utf8)
    do {
      _ = try await service.save(updated, text: "let probe = 5\n", status: "M")
      XCTFail("The server accepted an obsolete disk precondition")
    } catch OrcaFileProblem.changed {}
    let latest = try await service.read(relative, status: "M")
    XCTAssertFalse(latest.cached)
    XCTAssertEqual(latest.content, .text("let probe = 4\n", markers: [1: "M"]))
    return workspace
  }
}
