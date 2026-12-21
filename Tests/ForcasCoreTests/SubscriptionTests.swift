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
      .init(id: "peer", label: "rzbox", accounts: [peer]),
      .init(id: "gpu", label: "gpu-01", accounts: [stale, separate])
    ]
    let merged = Subscription.merge(hosts)
    XCTAssertEqual(merged.count, 2)
    XCTAssertEqual(merged.first?.title, "Claude Pro")
    XCTAssertEqual(merged.first?.percent, 84)
    XCTAssertEqual(merged.first?.hosts, ["Local", "rzbox", "gpu-01"])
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

  @MainActor
  func testPreferencesRetainPinOrderAcrossOfflineHostsWithoutSavingEmails() async throws {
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
    XCTAssertEqual(reloaded.pinned.map(\.percent), [20, 50])
    reloaded.togglePin(ids[1])
    XCTAssertEqual(reloaded.pinned.map(\.percent), [50])
    reloaded.stop()
    XCTAssertTrue(reloaded.entries.isEmpty)
    XCTAssertFalse(reloaded.refreshing)
    XCTAssertEqual(preferences.lists["subscriptions.pinned"], [ids[0]])
  }
}
