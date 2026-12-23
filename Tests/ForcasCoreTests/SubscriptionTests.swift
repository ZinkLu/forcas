import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class TestPreferences: PreferencesStoring {
  var lists: [String: [String]] = [:]
  var flags: [String: Bool] = [:]
  func stringArray(forKey key: String) -> [String]? { lists[key] }
  func bool(forKey key: String) -> Bool { flags[key] ?? false }
  func save(_ values: [String], key: String) { lists[key] = values }
  func save(_ value: Bool, key: String) { flags[key] = value }
}

final class SubscriptionTests: XCTestCase {
  private func sample(
    _ name: String? = nil, provider: String = "claude", org: String? = nil,
    account: String? = nil, usage: Int64 = 50, updated: Int64 = 10, cached: Bool = false
  ) throws -> OrcaAccountUsage {
    let reading: JSONValue = [
      "status": "ok",
      "account": [
        "email": name.map(JSONValue.string) ?? .null, "organizationUuid": org.map(JSONValue.string) ?? .null,
        "providerAccountId": account.map(JSONValue.string) ?? .null
      ],
      "rateLimits": [
        "provider": .string(provider), "session": ["usedPercent": .int(usage)],
        "updatedAt": .int(updated), "status": cached ? "error" : "ok", "planType": "pro"
      ]
    ]
    return try XCTUnwrap(OrcaAccountUsage.parse(reading)?.first)
  }

  func testSharedAccountsUseFreshestReadingAndStableHostTags() throws {
    let local = try sample(" Dev@EXAMPLE.test ", org: "team", usage: 41, updated: 5)
    let peer = try sample("dev@example.test", org: "team", usage: 84)
    let stale = try sample("dev@example.test", org: "team", usage: 88, cached: true)
    let separate = try sample("dev@example.test", org: "other", usage: 25)
    let hosts: [HostQuotas] = [
      .init(id: "local", label: "Local", accounts: [local, local]),
      .init(id: "peer", label: "lab-1", accounts: [peer]),
      .init(id: "gpu", label: "gpu-01", accounts: [stale, separate])
    ]
    let merged = Subscription.merge(hosts)
    XCTAssertEqual(merged.count, 2)
    XCTAssertEqual(merged.first?.title, "Claude Pro")
    XCTAssertEqual(merged.first?.percent, 84)
    XCTAssertEqual(merged.first?.hosts, ["Local", "lab-1", "gpu-01"])
    XCTAssertEqual(merged.last?.hosts, ["gpu-01"])
    XCTAssertEqual(merged.first?.id, Subscription.merge(hosts.reversed()).first?.id)
    XCTAssertFalse(try XCTUnwrap(merged.first?.id).contains("dev"))
    XCTAssertEqual(Subscription.merge(hosts.reversed()).first?.percent, 84)
  }

  func testUnknownAndManagedAccountsRespectProviderAndOrganization() throws {
    let anonymous = try sample()
    let first = try sample("a@example.test", provider: "codex", account: "user-1", usage: 70)
    let renamed = try sample("b@example.test", provider: "codex", account: "user-1", usage: 70)
    let other = try sample("a@example.test", provider: "claude", account: "user-1")
    let workspace = try sample("a@example.test", provider: "codex", org: "org-2", account: "user-1")
    let accounts = Subscription.merge([
      .init(id: "one", label: "Local", accounts: [anonymous, first]),
      .init(id: "two", label: "Remote", accounts: [anonymous, renamed, other, workspace])
    ])
    XCTAssertEqual(accounts.count, 5)
    XCTAssertEqual(accounts.first?.hosts, ["Local", "Remote"])
    XCTAssertEqual(accounts.filter { $0.hosts.count == 2 }.count, 1)
    XCTAssertEqual(accounts.filter { $0.account.email == nil }.count, 2)
  }

  func testAMissingOrganizationJoinsTheOnlyOneWithThatEmail() throws {
    let named = try sample("dev@example.test", org: "team", usage: 40)
    let silent = try sample("dev@example.test", usage: 60, updated: 20)
    let joined = Subscription.merge([
      .init(id: "a", label: "Local", accounts: [silent]), .init(id: "b", label: "lab-1", accounts: [named])
    ])
    XCTAssertEqual(joined.map(\.hosts), [["Local", "lab-1"]])
    XCTAssertEqual(joined.first?.percent, 60)
    let alone = Subscription.merge([.init(id: "a", label: "Local", accounts: [silent])])
    XCTAssertTrue(try XCTUnwrap(joined.first).answers(to: try XCTUnwrap(alone.first).id))
    // With two organizations nobody can say which one it is.
    let other = try sample("dev@example.test", org: "other", usage: 10)
    let split = Subscription.merge([
      .init(id: "a", label: "Local", accounts: [silent]),
      .init(id: "b", label: "lab-1", accounts: [named, other])
    ])
    XCTAssertEqual(split.map(\.hosts), [["Local"], ["lab-1"], ["lab-1"]])
  }

  func testTheFullestWindowCountsAndAFailedReadNeverWins() throws {
    func account(_ session: Int64, _ weekly: Int64, updated: Int64, ok: Bool) throws -> OrcaAccountUsage {
      let raw: JSONValue = [
        "status": "ok", "account": ["email": "dev@example.test"],
        "rateLimits": [
          "provider": "claude", "status": ok ? "ok" : "error", "updatedAt": .int(updated),
          "session": ["usedPercent": .int(session)], "weekly": ["usedPercent": .int(weekly)],
          "extraUsage": ["enabled": true, "spentPercent": 99]
        ]
      ]
      return try XCTUnwrap(OrcaAccountUsage.parse(raw)?.first)
    }
    let merged = Subscription.merge([
      .init(id: "a", label: "A", accounts: [try account(12, 83, updated: 5, ok: true)]),
      .init(id: "b", label: "B", accounts: [try account(97, 98, updated: 9, ok: false)])
    ])
    XCTAssertEqual(merged.map(\.percent), [83])
  }

  func testAnOfflineReadingStaysUntilItsWindowsBeginAgain() throws {
    let raw: JSONValue = [
      "status": "ok", "account": ["email": "dev@example.test"],
      "rateLimits": [
        "provider": "claude", "status": "ok", "updatedAt": 1,
        "session": ["usedPercent": 90, "resetsAt": 1_000_000],
        "weekly": ["usedPercent": 30, "resetsAt": 5_000_000]
      ]
    ]
    let account = try XCTUnwrap(OrcaAccountUsage.parse(raw)?.first)
    func shown(_ second: Double, online: Bool = false) throws -> Subscription {
      try XCTUnwrap(
        Subscription.merge(
          [.init(id: "gpu", label: "gpu-01", accounts: [account], isOnline: online)],
          now: Date(timeIntervalSince1970: second)
        ).first)
    }
    XCTAssertEqual(try shown(900).percent, 90)
    XCTAssertTrue(try shown(900).isOffline)
    XCTAssertEqual(try shown(1_100).percent, 30)
    XCTAssertFalse(try shown(1_100).awaitsReset)
    XCTAssertEqual(try shown(5_100).percent, 0)
    XCTAssertTrue(try shown(5_100).awaitsReset)
    // An online host is about to say so itself.
    XCTAssertEqual(try shown(1_100, online: true).percent, 90)
  }

  @MainActor
  func testShownAccountsFollowTheCardOrderWithoutSavingEmails() async throws {
    let preferences = TestPreferences()
    let hosts = [
      HostQuotas(id: "peer", label: "B", accounts: [try sample("one"), try sample("two", usage: 20)])
    ]
    let center = SubscriptionCenter(preferences: preferences, initial: hosts)
    let ids = center.entries.map(\.id)
    XCTAssertEqual(ids.count, 2)
    center.showInPill = true
    for id in ids.reversed() { center.togglePin(id) }
    let offline = SubscriptionCenter(preferences: preferences)
    XCTAssertEqual(offline.pinned, [])
    XCTAssertEqual(offline.pinnedIDs, Array(ids.reversed()))
    XCTAssertTrue(offline.showInPill)
    let reloaded = SubscriptionCenter(preferences: preferences, initial: hosts)
    XCTAssertEqual(reloaded.pinned.map(\.percent), [50, 20])
    reloaded.move(ids[1], before: ids[0])
    XCTAssertEqual(reloaded.pinned.map(\.percent), [20, 50])
    reloaded.togglePin(ids[1])
    XCTAssertEqual(reloaded.pinned.map(\.percent), [50])
    XCTAssertEqual(reloaded.entries.map(\.percent), [20, 50], "a hidden account keeps its place")
    reloaded.stop()
    XCTAssertTrue(reloaded.entries.isEmpty)
    XCTAssertFalse(reloaded.refreshing)
    XCTAssertEqual(preferences.lists["subscriptions.pinned"], [ids[0]])
    XCTAssertEqual(preferences.lists["subscriptions.order"], [ids[1], ids[0]])
  }

  @MainActor
  func testAnAccountKeepsItsPlaceWhateverItsHostsSay() async throws {
    let preferences = TestPreferences()
    let named = try sample("dev@example.test", org: "team", usage: 40)
    let silent = try sample("dev@example.test", usage: 40)
    let other = try sample("ops@example.test", usage: 90)
    func center(_ accounts: [OrcaAccountUsage]) -> SubscriptionCenter {
      .init(preferences: preferences, initial: [.init(id: "a", label: "A", accounts: accounts)])
    }
    let first = center([silent])
    first.togglePin(try XCTUnwrap(first.entries.first).id)
    // Fuller, but it was seen later.
    XCTAssertEqual(center([silent, other]).entries.map(\.percent), [40, 90])
    let gained = center([named, other])
    XCTAssertEqual(gained.entries.map(\.percent), [40, 90])
    XCTAssertEqual(gained.pinned.map(\.percent), [40])
    XCTAssertEqual(gained.pinnedIDs.filter { $0 == gained.pinned.first?.id }.count, 1)
    XCTAssertEqual(center([silent, other]).pinned.map(\.percent), [40])
    gained.togglePin(try XCTUnwrap(gained.pinned.first).id)
    XCTAssertTrue(gained.pinnedIDs.isEmpty)
    let saved = (preferences.lists["subscriptions.order"] ?? []).joined()
    XCTAssertFalse(saved.contains("example"))
  }

  /// What version 3 wrote for a Codex account: no email, and the workspace's own id.
  @MainActor
  func testPinsOfEarlierVersionsAreFoundAgain() async throws {
    let old = "MkLgywnj7m2TS6Xz6SpZDfCGpbVI1VpAaO/OUKH1oA4="
    let preferences = TestPreferences()
    let raw: JSONValue = [
      "codex": [
        "accounts": [
          [
            "id": "c", "email": "me@example.test", "providerAccountId": "p", "workspaceAccountId": "w"
          ]
        ], "activeAccountId": "c"
      ],
      "rateLimits": ["codex": ["provider": "codex", "status": "ok", "session": ["usedPercent": 7]]]
    ]
    let accounts = try XCTUnwrap(OrcaAccountUsage.parse(raw))
    let entry = try XCTUnwrap(Subscription.merge([.init(id: "a", label: "A", accounts: accounts)]).first)
    XCTAssertNotEqual(entry.id, old)
    preferences.lists["subscriptions.pinned"] = ["gone", old]
    let center = SubscriptionCenter(
      preferences: preferences,
      initial: [.init(id: "a", label: "A", accounts: accounts + [try sample("new", usage: 99)])])
    XCTAssertEqual(center.pinned.map(\.percent), [7])
    XCTAssertEqual(center.entries.map(\.percent), [7, 99], "old pins come first, in their order")
    XCTAssertEqual(preferences.lists["subscriptions.pinned"]?.first, "gone")
  }
}

/// This Mac and two servers, each signed in to the same Claude account and one of its own.
@MainActor
final class HostUsageTests: XCTestCase {
  private nonisolated static func quota(_ percent: Int64, own: String) -> JSONValue {
    func reading(_ value: Int64) -> JSONValue {
      [
        "provider": "claude", "status": "ok", "updatedAt": .int(value),
        "session": ["usedPercent": .int(value)]
      ]
    }
    return [
      "claude": [
        "accounts": [["id": "own", "email": .string(own)]], "systemDefaultEmail": "all@example.test"
      ],
      "rateLimits": [
        "claude": reading(percent),
        "inactiveClaudeAccounts": [["accountId": "own", "rateLimits": reading(percent + 1)]]
      ]
    ]
  }

  func testAnOfflineServerKeepsItsReadingUntilItIsUnpaired() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.unix.on("accounts.list") { _ in Self.quota(10, own: "mac@example.test") }
    await rig.east.peer.on("accounts.list") { _ in Self.quota(20, own: "east@example.test") }
    await rig.west.peer.on("accounts.list") { _ in Self.quota(30, own: "west@example.test") }
    try await rig.start()
    let center = rig.app.subscriptions
    try await until { center.entries.count == 4 }
    let shared = try XCTUnwrap(center.entries.first { $0.account.email == "all@example.test" })
    XCTAssertEqual(Set(shared.hosts), ["Local", "East", "West"])
    XCTAssertEqual(shared.percent, 30)
    let places = center.entries.map(\.id)

    try await rig.drop(rig.east)
    try await until { center.hostCount == 2 }
    let east = try XCTUnwrap(center.entries.first { $0.account.email == "east@example.test" })
    XCTAssertEqual(east.percent, 21)
    XCTAssertTrue(east.isOffline)
    XCTAssertEqual(center.entries.first { $0.id == shared.id }?.offlineHosts, ["East"])
    XCTAssertEqual(center.entries.first { $0.id == shared.id }?.isOffline, false)
    XCTAssertEqual(center.silent, [.init(label: "East", isOffline: true, readAt: east.readAt)])
    XCTAssertEqual(
      shared.readAt, Date(timeIntervalSince1970: 0.03), "the host's own time, not that of asking")
    XCTAssertEqual(center.entries.map(\.id), places)

    try rig.register(rig.west.record())
    await rig.directory.discover()
    await center.refresh(rig.directory)
    XCTAssertEqual(center.entries.count, 3)
    XCTAssertTrue(center.silent.isEmpty)
  }

  func testAHostThatDoesNotAnswerIsNamedAndNothingAtAllIsAFailure() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let refuse: @Sendable ([String: JSONValue]?) throws -> JSONValue = { _ in
      throw OrcaRpcError.rpcError(code: "internal_error", message: "")
    }
    await rig.unix.on("accounts.list", handler: refuse)
    await rig.east.peer.on("accounts.list", handler: refuse)
    await rig.west.peer.on("accounts.list", handler: refuse)
    let center = rig.app.subscriptions
    XCTAssertFalse(center.hasFailed, "nobody has asked yet")
    try await rig.start()
    try await until { center.hostCount == 3 }
    await center.refresh(rig.directory, manual: true)
    XCTAssertTrue(center.hasFailed)
    XCTAssertEqual(center.silent.map(\.label), ["Local", "East", "West"])
    XCTAssertTrue(center.silent.allSatisfy { !$0.isOffline && $0.readAt == nil })
    XCTAssertEqual(center.freshness(of: []), "3 hosts unavailable")

    await rig.unix.on("accounts.list") { _ in Self.quota(10, own: "mac@example.test") }
    await rig.east.peer.on("accounts.list") { _ in Self.quota(20, own: "east@example.test") }
    await center.refresh(rig.directory, manual: true)
    XCTAssertFalse(center.hasFailed)
    XCTAssertEqual(center.entries.count, 3)
    XCTAssertEqual(center.freshness(of: center.entries), "West unavailable")
    await rig.unix.on("accounts.list", handler: refuse)
    await rig.east.peer.on("accounts.list", handler: refuse)
    await center.refresh(rig.directory, manual: true)
    XCTAssertEqual(center.entries.count, 3, "the last readings stay")
    XCTAssertFalse(center.hasFailed)
  }

  func testAStreamReplacesAskingAndEndsWhenNobodyLooks() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let center = rig.app.subscriptions
    let peer = rig.east.peer
    try await until { await peer.subscribedMethods.contains("accounts.subscribe") }
    await peer.emit(
      method: "accounts.subscribe",
      result: [
        "type": "ready", "subscriptionId": "s", "snapshot": Self.quota(55, own: "east@example.test")
      ])
    try await until { center.entries.contains { $0.percent == 56 } }
    // Each server that connects starts another round, so the first answers can be asked for twice.
    let asked = await peer.calls.filter { $0.method == "accounts.list" }
    XCTAssertEqual(asked.first?.params, ["refreshUsage": false])
    XCTAssertTrue(asked.allSatisfy { $0.params?["refreshUsage"] == false })
    await center.refresh(rig.directory)
    let others = await rig.unix.calls.filter { $0.method == "accounts.list" }.count
    await center.refresh(rig.directory)
    let again = await peer.calls.filter { $0.method == "accounts.list" }.count
    XCTAssertEqual(again, asked.count, "the stream replaces asking")
    let later = await rig.unix.calls.filter { $0.method == "accounts.list" }.count
    XCTAssertEqual(later, others, "it was asked a moment ago")
    await peer.on("accounts.list") { _ in Self.quota(55, own: "east@example.test") }
    await center.refresh(rig.directory, manual: true)
    let last = await peer.calls.last { $0.method == "accounts.list" }
    XCTAssertEqual(last?.params, ["refreshUsage": true])

    center.showInPill = true
    rig.app.setVisible(false)
    try await Task.sleep(for: .milliseconds(30))
    let ended = await peer.calls.contains { $0.method == "accounts.unsubscribe" }
    XCTAssertFalse(ended, "the notch still shows it")
    rig.app.setVisible(true)
    center.showInPill = false
    rig.app.setVisible(false)
    try await until { await peer.calls.contains { $0.method == "accounts.unsubscribe" } }
    XCTAssertTrue(center.entries.contains { $0.percent == 56 })
    rig.app.setVisible(true)
    try await until { await peer.subscribedMethods.filter { $0 == "accounts.subscribe" }.count == 2 }
  }

  func testAPickerTellsWhyAHostCannotBeUsed() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("status.get") { _ in
      ["runtimeId": "East", "capabilities": ["bots.create.v1"]]
    }
    try await rig.start()
    func state(_ server: PairedServer, _ features: OrcaHostCapabilities.Feature...) -> HostAvailability? {
      rig.directory.sources.first { $0.id == server.id }?.availability(for: features)
    }
    XCTAssertEqual(state(rig.west, .createBot), .online, "nothing is known to be missing yet")
    let first = try await rig.store(rig.east).connection.readCapabilities()
    XCTAssertTrue(first.has(.createBot))
    _ = try await rig.store(rig.west).connection.readCapabilities()
    XCTAssertEqual(state(rig.east, .createBot), .online)
    XCTAssertEqual(state(rig.west, .createBot), .needsUpdate)
    XCTAssertEqual(state(rig.west), .online)
    let before = await rig.east.peer.calls.filter { $0.method == "status.get" }.count
    _ = try await rig.store(rig.east).connection.readCapabilities()
    let after = await rig.east.peer.calls.filter { $0.method == "status.get" }.count
    XCTAssertEqual(before, after, "one answer serves the whole connection")

    try await rig.drop(rig.east)
    try await until { state(rig.east) == .offline }
    XCTAssertNil(try rig.store(rig.east).connection.capabilities)
    await rig.restore(rig.east)
    await rig.east.peer.on("status.get") { _ in
      throw OrcaRpcError.rpcError(code: "unauthorized", message: "")
    }
    rig.app.systemDidWake()
    try await until { state(rig.east) == .needsPairing }
    var broken = rig.west.record().objectValue ?? [:]
    broken["endpoints"] = []
    try rig.register(rig.east.record(), .object(broken))
    await rig.directory.discover()
    XCTAssertEqual(state(rig.west), .needsPairing)
  }
}
