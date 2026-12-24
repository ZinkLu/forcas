import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// Opt-in on a Mac with existing pairings. Compares the sidebar with what every server lists itself,
/// then loses Forcas's own connections in each way that once lost the servers. It prints counts only
/// and sends only read requests.
@MainActor
final class PairedCompanionProbe: XCTestCase {
  private struct Listing: Equatable, CustomStringConvertible {
    var bots = 0
    var projects = 0
    var terminals = 0
    var description: String { "bots=\(bots) projects=\(projects) terminals=\(terminals)" }
  }

  func testPairedServersStayListedThroughEveryLoss() async throws {
    guard ProcessInfo.processInfo.environment["FORCAS_PAIRED_PROBE"] == "read-only" else {
      throw XCTSkip("Run make probe-paired with existing pairings.")
    }
    let app = CompanionStore(
      primary: ForcasStore(credentialStore: SessionCredentials()), preferences: TestPreferences())
    defer { app.stop() }
    app.start()
    let found = await reached { !app.directory.additional.isEmpty }
    guard found else { throw XCTSkip("No paired hosts are registered.") }
    await expectListed("cold start", app)
    let known = listings(app)

    for session in sessions(app) { await session.wsClient?.disconnect(failureReason: "probe") }
    let lost = await reached { !self.reachable(app) }
    XCTAssertTrue(lost)
    XCTAssertEqual(listings(app), known, "Rows must survive the loss of their connection")
    await expectListed("after a drop", app)

    for session in sessions(app) {
      let epoch = session.connectionID
      let early = Task { await session.connectBestAvailable() }
      early.cancel()
      await early.value
      XCTAssertEqual(session.connectionID, epoch, "A cancelled attempt must not touch a live host")
      let running = Task { await session.connectBestAvailable() }
      _ = await reached { session.connection.candidate != nil || session.connectionID != epoch }
      running.cancel()
      await running.value
      XCTAssertFalse(session.connection.isStranded, "A cancelled attempt must leave a retry")
    }
    await expectListed("after cancelled attempts", app)

    strand(app, as: .connecting("Connecting…"))
    await app.directory.discover()
    await expectListed("after rediscovery", app)

    app.setVisible(false)
    strand(app, as: .offline("Paired host unavailable"))
    app.setVisible(true)
    await expectListed("after showing the window", app)

    app.setVisible(false)
    strand(app, as: .offline("Paired host unavailable"))
    app.systemDidWake()
    await expectListed("after wake while folded", app)
  }

  private func sessions(_ app: CompanionStore) -> [ForcasStore] {
    app.directory.additional.filter { $0.available }.map { $0.session }
  }

  /// Whether the sidebar offers new work on any paired server.
  private func reachable(_ app: CompanionStore) -> Bool {
    let paired = Set(app.directory.additional.map { $0.id })
    return app.hosts.contains { paired.contains($0.source) }
  }

  /// The state the bug left behind: not connected, nothing running, and no retry on its timer.
  private func strand(_ app: CompanionStore, as status: OrcaConnectionStatus) {
    for session in sessions(app) {
      session.connection.abandonAttempt()
      session.connection.invalidateTransports()
      session.connection.status = status
    }
  }

  private func listings(_ app: CompanionStore) -> [Listing] {
    app.directory.additional.map { host in
      Listing(
        bots: app.snapshot.bots.filter { $0.id.owner == host.id }.count,
        projects: app.directory.projects.filter { $0.labels.contains(host.label) }.count,
        terminals: app.snapshot.terminals.flatMap(\.rows).filter { $0.id.owner == host.id }.count)
    }
  }

  /// What the server answers right now, asked directly and not through the sidebar's caches.
  private func served(by host: WorkspaceSource) async throws -> Listing {
    guard let client = host.session.transport else { throw OrcaRpcError.closed }
    let bots = OrcaBotListSnapshot.parse(try await client.call(method: "bots.list")).bots
    let projects = try await client.call(method: "project.list")
    let repositories = try? await client.call(method: "repo.list")
    let trees = try await client.call(method: "worktree.ps", params: WorktreeIndex().parameters)
    let catalog = WorkspaceCatalog(projects: projects, processes: trees, repositories: repositories)
    return Listing(
      bots: bots.filter { $0.hostId == "local" }.count, projects: catalog.projects.count,
      terminals: try await CompanionRPC(client).terminals().filter { $0.workspace == .floating }.count)
  }

  /// Sessions start and end while this runs, so compare until both sides agree. The sidebar reads its
  /// lists again every 12 seconds.
  private func expectListed(_ stage: String, _ app: CompanionStore) async {
    let began = ContinuousClock.now
    var expected: [Listing?] = []
    let agreed = await reached(within: .seconds(40), every: .seconds(1)) {
      expected = []
      for host in app.directory.additional { expected.append(try? await self.served(by: host)) }
      return expected == self.listings(app).map(Optional.some)
    }
    for (index, shown) in listings(app).enumerated() {
      print("Paired companion \(stage): host \(index + 1) \(shown)")
    }
    print("Paired companion \(stage): took \(began.duration(to: .now))")
    XCTAssertTrue(agreed, "\(stage): the servers list \(expected)")
    // A folder with terminals stands among them, but is none.
    let projects = app.snapshot.projects.filter { $0.id.mode == .projects }
    XCTAssertEqual(projects.count, app.directory.projects.count)
  }

  private func reached(
    within limit: Duration = .seconds(10), every pause: Duration = .milliseconds(2),
    _ condition: () async -> Bool
  ) async -> Bool {
    let end = ContinuousClock.now + limit
    while !(await condition()) {
      guard ContinuousClock.now < end else { return false }
      try? await Task.sleep(for: pause)
    }
    return true
  }
}
