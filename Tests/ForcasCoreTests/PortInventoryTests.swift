import Foundation
import OrcaProtocol
import SQLite3
import XCTest

@testable import ForcasCore

private actor CountingRegistry: PortInventoryReading {
  var reads = 0
  func read() async -> PortSnapshot {
    reads += 1
    let version = reads
    try? await Task.sleep(for: .milliseconds(80))
    return PortSnapshot(servers: [], issues: ["version-\(version)"])
  }
}

final class PortInventoryTests: XCTestCase {
  @MainActor
  func testPortPopoverTTLAndImmediateInvalidation() async {
    let reader = CountingRegistry()
    let overview = PortOverview(reader: reader)
    let center = PortForwardCenter(overview)
    await center.refresh()
    await center.refresh()
    let warm = await reader.reads
    XCTAssertEqual(warm, 1)
    overview.sourceChanged()
    await center.refresh()
    let changed = await reader.reads
    XCTAssertEqual(changed, 2)
  }

  @MainActor
  func testRefreshCoalescesBurstsAndDropsRetiredResult() async throws {
    let reader = CountingRegistry()
    let overview = PortOverview(reader: reader)
    let first = Task { await overview.observe() }
    while await reader.reads == 0 { await Task.yield() }
    first.cancel()
    await first.value
    XCTAssertNil(overview.snapshot)
    XCTAssertFalse(overview.isRefreshing)
    let next = Task { await overview.refresh() }
    while await reader.reads < 2 { await Task.yield() }
    for _ in 1...8 { await overview.refresh() }
    await next.value
    let total = await reader.reads
    XCTAssertEqual(total, 3)
    XCTAssertEqual(overview.snapshot?.issues, ["version-3"])
    XCTAssertFalse(overview.isRefreshing)
  }

  @MainActor
  func testHidingInspectorCancelsPendingAndRunningEventReads() async throws {
    let reader = CountingRegistry()
    let overview = PortOverview(reader: reader)
    overview.sourceChanged()
    try await Task.sleep(for: .milliseconds(100))
    let hidden = await reader.reads
    XCTAssertEqual(hidden, 0)
    let observer = Task { await overview.observe() }
    defer { observer.cancel() }
    for _ in 0..<100 where overview.snapshot == nil { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(overview.snapshot?.issues, ["version-1"])
    for _ in 0..<20 { overview.sourceChanged() }
    for _ in 0..<100 {
      if await reader.reads == 2 { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    observer.cancel()
    await observer.value
    try await Task.sleep(for: .milliseconds(120))
    let total = await reader.reads
    XCTAssertEqual(total, 2)
    XCTAssertFalse(overview.isRefreshing)
    XCTAssertEqual(overview.snapshot?.issues, ["version-1"])
    let next = Task { await overview.observe() }
    for _ in 0..<100 where overview.snapshot?.issues != ["version-3"] {
      try await Task.sleep(for: .milliseconds(10))
    }
    overview.sourceChanged()
    next.cancel()
    await next.value
    try await Task.sleep(for: .milliseconds(110))
    let final = await reader.reads
    XCTAssertEqual(final, 3)
    XCTAssertEqual(overview.snapshot?.issues, ["version-3"])
  }

  private func mapping(_ remote: Int, _ local: Int, host: String = "127.0.0.1") -> JSONValue {
    .object(["remoteHost": .string(host), "remotePort": .int(Int64(remote)), "localPort": .int(Int64(local))])
  }

  func testSamePortOnDifferentHostsRemainsDistinctAndDuplicatesCollapse() throws {
    let a = mapping(8080, 18080)
    let b = mapping(8080, 28080)
    let rows = PortSnapshot.merge(
      [
        .init(id: "ssh:a", name: "Host", kind: .ssh, connection: .online, entries: [a, a]),
        .init(id: "ssh:b", name: "Host", kind: .ssh, connection: .offline, entries: [b]),
        .init(id: "ssh:b", name: "Host", kind: .ssh, connection: .offline, entries: [b]),
        .init(id: "ssh:c", name: "Empty", kind: .ssh, connection: .online, entries: [])
      ], listeners: [18080, 28080, 9999], issues: [])
    XCTAssertEqual(rows.count, 2)
    XCTAssertEqual(rows.listening, 1)
    XCTAssertEqual(rows.servers.count, 3)
    XCTAssertEqual(rows.servers.first?.forwards.first?.localAddress, "127.0.0.1:18080")
    XCTAssertEqual(rows.servers[1].forwards.first?.state, .unverified)
    XCTAssertTrue(rows.servers[2].forwards.isEmpty)
  }

  func testVerifiedSSHLinksWinOverLabelsWithoutMergingRouteEvidence() throws {
    var peer = OrcaProfileReader.Environment(
      id: "p", name: "Other",
      endpoints: [
        .init(id: "active", publicKeyB64: "test", endpoint: "ws://127.0.0.1:12222")
      ], preferredEndpointId: "active", createdAt: 10, pairingRevision: 20,
      connectionDependency: "ssh-tunnel")
    let binding: JSONValue = .object([
      "binding": .object(["createdAt": 10, "pairingRevision": 20, "preferredEndpointId": "active"]),
      "orcadDeployment": .object([
        "sshTargetId": "s", "sshTargetGeneration": 2, "localPort": 12222, "remotePort": 22
      ])
    ])
    peer.bind(binding)
    let ssh: [JSONValue] = [
      .object([
        "id": "s", "generation": 2, "label": "Server", "connected": true,
        "portForwards": .array([mapping(5173, 5173), mapping(8000, 8000)])
      ]),
      .object(["id": "other", "generation": 2, "label": "Other"])
    ]
    let saved: JSONValue = .object([
      "hostKeyFingerprint": .string(try XCTUnwrap(peer.fingerprint)),
      "forwards": .array([mapping(5173, 17173), mapping(8000, 8000)])
    ])
    func snapshot() -> PortSnapshot {
      LocalPortInventory.combine(
        running: true, summaries: ssh, routes: .init(ssh: ssh, paired: ["p": saved]),
        environments: [peer], listeners: [5173, 8000], pairedHealth: ["p": .offline])
    }
    let result = snapshot()
    let row = try XCTUnwrap(result.displayRows.first)
    XCTAssertEqual(result.servers.count, 4)
    XCTAssertEqual(result.displayRows.count, 3)
    XCTAssertFalse(row.matchedByName)
    XCTAssertEqual(row.title, "Server")
    XCTAssertEqual(row.sources.map(\.id), ["ssh:s", "environment:p"])
    XCTAssertEqual(row.sources.map(\.connection), [.online, .offline])
    XCTAssertEqual(
      row.sources.flatMap(\.forwards).map(\.state), [.listening, .conflict, .inactive, .conflict])
    peer.tunnel = .init(target: "s", generation: 1)
    XCTAssertEqual(snapshot().displayRows.count, 4)
    peer.pairingRevision = 21
    peer.bind(binding)
    XCTAssertEqual(snapshot().displayRows.count, 4)
    peer.pairingRevision = 20
    peer = .init(
      id: "p", name: "Other", endpoints: nil, preferredEndpointId: "active",
      createdAt: 10, pairingRevision: 20, connectionDependency: "ssh-tunnel")
    peer.bind(binding)
    XCTAssertNil(peer.tunnel)
  }

  func testUniqueLabelIsOnlyAHintAndAmbiguousNamesStaySeparate() throws {
    let ssh = PortSnapshot.Source(
      id: "ssh:s", name: "Box", kind: .ssh, connection: .online,
      entries: [mapping(80, 8080)])
    let paired = PortSnapshot.Source(
      id: "environment:p", name: "box", kind: .environment,
      connection: .unknown, entries: [], issue: "Saved mappings unavailable")
    let snapshot = PortSnapshot.merge([ssh, paired], listeners: nil, issues: [])
    XCTAssertEqual(snapshot.displayRows.count, 1)
    let row = try XCTUnwrap(snapshot.displayRows.first)
    XCTAssertTrue(row.matchedByName)
    XCTAssertFalse(row.allEmpty)
    XCTAssertEqual(row.sources.map(\.mappingCoverage), [.complete, .unavailable])
    XCTAssertFalse(snapshot.hasCompleteMappingCount)
    let another = PortSnapshot.Source(id: "ssh:t", name: "Box", kind: .ssh, connection: .offline, entries: [])
    let ambiguous = PortSnapshot.merge([ssh, paired, another], listeners: nil, issues: [])
    XCTAssertEqual(ambiguous.displayRows.count, 3)
    XCTAssertTrue(ambiguous.displayRows.allSatisfy { $0.sources.count == 1 })
    XCTAssertEqual(Set(ambiguous.displayRows.map { $0.title.lowercased() }).count, 3)
  }

  func testConflictInvalidAndNoListenerAccess() {
    let routes = [mapping(4000, 5000), mapping(0, 6000), mapping(7000, 65536)]
    let sources: [PortSnapshot.Source] = [
      .init(id: "ssh:a", name: "A", kind: .ssh, connection: .online, entries: routes),
      .init(id: "ssh:b", name: "B", kind: .ssh, connection: .online, entries: [mapping(4100, 5000)]),
      .init(id: "ssh:c", name: "C", kind: .ssh, connection: .unknown, entries: [mapping(5800, 5900)])
    ]
    let result = PortSnapshot.merge(sources, listeners: nil, issues: [])
    XCTAssertEqual(result.count, 3)
    XCTAssertEqual(result.servers.flatMap(\.forwards).map(\.state), [.conflict, .conflict, .unverified])
    XCTAssertNotNil(result.servers.first?.issue)
  }

  func testLiveListSupersedesSavedTargetsAndPartialFailureKeepsOtherSources() {
    let stale: JSONValue = .object(["id": .string("old"), "portForwards": .array([mapping(40, 41)])])
    let now: JSONValue = .object(["id": .string("new"), "connected": .bool(false)])
    let result = LocalPortInventory.combine(
      running: true, summaries: [now], routes: .init(ssh: [stale]),
      environments: nil, listeners: [41]
    )
    XCTAssertEqual(result.count, 0)
    XCTAssertEqual(Set(result.servers.map(\.id)), ["local", "ssh:new"])
    XCTAssertNotNil(result.servers.first(where: { $0.kind == .ssh })?.issue)
    XCTAssertFalse(result.issues.isEmpty)
    let offline = LocalPortInventory.combine(
      running: false, summaries: nil, routes: .init(ssh: [stale]), environments: [], listeners: nil
    )
    XCTAssertEqual(offline.count, 1)
    XCTAssertEqual(offline.listening, 0)
  }

  func testUnknownConnectionEmptyUnavailableAndIdentityChangeAreDistinct() throws {
    let target: JSONValue = ["id": "kept", "connected": true, "generation": 2]
    let stale: JSONValue = .object([
      "id": "kept", "generation": 1, "portForwards": .array([mapping(9000, 19000)])
    ])
    let empty: JSONValue = ["id": "empty", "portForwards": []]
    let malformed: JSONValue = ["id": "broken", "portForwards": "unreadable"]
    let source = LocalPortInventory.combine(
      running: true, summaries: [target, empty, malformed, ["id": "new", "connected": false]],
      routes: .init(ssh: [stale, empty, malformed], paired: [:]), environments: [], listeners: [19000])
    func host(_ id: String) throws -> PortServer {
      try XCTUnwrap(source.servers.first { $0.id == "ssh:" + id })
    }
    XCTAssertTrue(source.isPartial)
    XCTAssertEqual(source.count, 0)
    XCTAssertFalse(source.hasCompleteMappingCount)
    XCTAssertEqual(try host("kept").connection, .online)
    XCTAssertEqual(try host("kept").mappingCoverage, .unavailable)
    XCTAssertEqual(try host("new").connection, .offline)
    XCTAssertEqual(try host("new").mappingCoverage, .unavailable)
    XCTAssertEqual(try host("broken").mappingCoverage, .unavailable)
    XCTAssertEqual(try host("empty").connection, .unknown)
    XCTAssertEqual(try host("empty").mappingCoverage, .empty)
    let mixed = PortSnapshot.merge(
      [
        .init(
          id: "ssh:mixed", name: "Mixed", kind: .ssh, connection: .online,
          entries: [mapping(1, 2), mapping(0, 7)])
      ], listeners: [], issues: [])
    XCTAssertEqual(mixed.servers.first?.mappingCoverage, .partial)
    XCTAssertEqual(mixed.servers.first?.forwards.first?.state, .inactive)
  }

  func testLifecycleOverridesConnectedAndMissingHealthDiffersFromRpcFailure() {
    let lifecycle: [String: PortServer.Connection] = [
      "connected": .online, "disconnected": .offline, "connecting": .connecting,
      "deploying-relay": .deploying, "reconnecting": .reconnecting, "auth-failed": .authFailed,
      "reconnection-failed": .reconnectFailed, "error": .connectionError
    ]
    for (value, expected) in lifecycle {
      XCTAssertEqual(
        PortServer.Connection.ssh(["connectionStatus": .string(value), "connected": false]), expected)
    }
    let host = OrcaProfileReader.Environment(id: "p", name: "P", endpoints: nil, preferredEndpointId: nil)
    func paired(_ states: [String: PortServer.Connection]?) -> PortServer? {
      LocalPortInventory.combine(
        running: true, summaries: [], routes: .init(ssh: [], paired: [:]),
        environments: [host], listeners: [], pairedHealth: states
      ).servers.first { $0.kind == .environment }
    }
    XCTAssertEqual(paired([:])?.connection, .unknown)
    XCTAssertEqual(paired(nil)?.connection, .failed)
    XCTAssertEqual(paired(nil)?.mappingCoverage, .empty)
    let statusOnlyFailure = LocalPortInventory.combine(
      running: true, summaries: nil, routes: .init(ssh: [], paired: [:]),
      environments: [host], listeners: nil, pairedHealth: nil)
    XCTAssertTrue(statusOnlyFailure.isPartial)
    XCTAssertTrue(statusOnlyFailure.hasCompleteMappingCount)
    XCTAssertEqual(statusOnlyFailure.count, 0)
    let lostSource = LocalPortInventory.combine(
      running: true, summaries: [], routes: .init(ssh: [], paired: nil),
      environments: [], listeners: [], pairedHealth: [:])
    XCTAssertFalse(lostSource.hasCompleteMappingCount)
    XCTAssertEqual(lostSource.count, 0)
    XCTAssertEqual(paired(["p": .waking])?.connection, .waking)
    XCTAssertEqual(PortServer.Connection.paired(["health": "future"]), .unknown)
    XCTAssertEqual(PortServer.Connection.ssh([:]), .unknown)
  }

  func testMalformedLegacyDomainPreservesOtherSource() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ForcasRegistry-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("orca-data.json")
    let reader = OrcaProfileReader(root: root)
    try Data(#"{"sshTargets":false,"pairedPortForwards":{"p":{"forwards":[]}}}"#.utf8).write(to: url)
    let first = try reader.routes()
    XCTAssertNil(first.ssh)
    XCTAssertNotNil(first.paired?["p"])
    try Data(#"{"sshTargets":[{"id":"s"}],"pairedPortForwards":null}"#.utf8).write(to: url)
    let second = try reader.routes()
    XCTAssertNil(second.paired)
    XCTAssertEqual(second.ssh?.first?["id"]?.stringValue, "s")
  }

  func testPairedHostKeyAndLoopbackConstraints() throws {
    let host = OrcaProfileReader.Environment(
      id: "a", name: "A", endpoints: [.init(id: "active", publicKeyB64: "test-key")],
      preferredEndpointId: "active"
    )
    func snapshot(_ fingerprint: String) -> PortSnapshot {
      let record: JSONValue = .object([
        "hostKeyFingerprint": .string(fingerprint),
        "forwards": .array([mapping(42, 43, host: "[::1]"), mapping(44, 45, host: "remote.example")])
      ])
      return LocalPortInventory.combine(
        running: true, summaries: [], routes: .init(ssh: [], paired: ["a": record]),
        environments: [host], listeners: [43, 45]
      )
    }
    let active = snapshot(try XCTUnwrap(host.fingerprint))
    XCTAssertEqual(active.listening, 1)
    XCTAssertEqual(active.servers.first?.forwards.first?.remoteAddress, "[::1]:42")
    XCTAssertEqual(snapshot("replaced").count, 0)
  }

  func testMalformedPairedRecordKeepsOtherServersAndFailedSshIsNotReportedActive() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ForcasRegistry-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let registry: JSONValue = [
      "environments": [
        ["id": "a", "name": "First"],
        ["id": "b", "name": false],
        .null, ["id": "", "name": "invalid"], ["id": "c", "name": "Second"]
      ]
    ]
    try registry.encodeToData().write(to: root.appendingPathComponent("orca-environments.json"))
    let parsed = try OrcaProfileReader(root: root).environments()
    XCTAssertTrue(parsed.partial)
    XCTAssertEqual(parsed.environments.map(\.name), ["First", "Second"])
    let saved: JSONValue = .object(["id": "saved", "portForwards": .array([mapping(7070, 7071)])])
    let combined = LocalPortInventory.combine(
      running: true, summaries: nil, routes: .init(ssh: [saved], paired: [:]),
      environments: parsed.environments, listeners: [7071], partialRegistry: parsed.partial
    )
    XCTAssertEqual(combined.servers.count, 4)
    XCTAssertEqual(combined.issues.count, 2)
    XCTAssertEqual(combined.servers.first?.connection, .failed)
    XCTAssertEqual(combined.servers.first?.forwards.first?.state, .unverified)
  }

  func testSQLiteWithAndWithoutWALDoesNotFallBackToStaleJSON() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Forcas-\(UUID())")
    let profile = directory.appendingPathComponent("profiles/test")
    try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data(#"{"activeProfileId":"test"}"#.utf8).write(
      to: directory.appendingPathComponent("orca-profile-index.json"))
    try Data(#"{"sshTargets":[{"id":"legacy"}]}"#.utf8).write(
      to: profile.appendingPathComponent("orca-data.json"))
    let reader = OrcaProfileReader(root: directory)
    XCTAssertEqual(try reader.routes().ssh?.first?["id"]?.stringValue, "legacy")
    let db = profile.appendingPathComponent("profile-state.db")
    try Data("sqlite\n".utf8).write(to: db.appendingPathExtension("authority"))
    XCTAssertThrowsError(try reader.routes())
    var handle: OpaquePointer?
    XCTAssertEqual(sqlite3_open(db.path, &handle), SQLITE_OK)
    let sql = """
      PRAGMA journal_mode=WAL;
      CREATE TABLE profile_state_documents (domain TEXT, payload TEXT);
      INSERT INTO profile_state_documents VALUES ('sshTargets','[{"id":"active"}]');
      """
    XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK)
    XCTAssertEqual(try reader.routes().ssh?.first?["id"]?.stringValue, "active")
    XCTAssertEqual(
      sqlite3_exec(
        handle, "INSERT INTO profile_state_documents VALUES ('pairedPortForwards',NULL)", nil, nil, nil),
      SQLITE_OK)
    let partial = try reader.routes()
    XCTAssertNil(partial.paired)
    XCTAssertEqual(partial.ssh?.first?["id"]?.stringValue, "active")
    XCTAssertEqual(sqlite3_exec(handle, "DELETE FROM profile_state_documents", nil, nil, nil), SQLITE_OK)
    XCTAssertEqual(try reader.routes().ssh, [])
    XCTAssertEqual(sqlite3_close(handle), SQLITE_OK)
    XCTAssertEqual(try reader.routes().ssh, [])
  }
}
