import CoreGraphics
import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class UsageLineTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_790_000_000)

  /// Windows as `(field, percent, minutes until it begins again)`.
  private func reading(
    _ provider: String, _ name: String, _ windows: [(String, Double, Double?)], read minutes: Double = 1,
    more: [String: JSONValue] = [:]
  ) throws -> OrcaAccountUsage {
    var limits: [String: JSONValue] = more
    limits["provider"] = .string(provider)
    limits["status"] = "ok"
    limits["updatedAt"] = .double((now.timeIntervalSince1970 - minutes * 60) * 1000)
    var buckets: [JSONValue] = []
    for (field, percent, reset) in windows {
      let date = reset.map { JSONValue.double((now.timeIntervalSince1970 + $0 * 60) * 1000) } ?? .null
      if field == "session" || field == "weekly" {
        limits[field] = ["usedPercent": .double(percent), "resetsAt": date]
      } else {
        buckets.append(["name": .string(field), "usedPercent": .double(percent), "resetsAt": date])
      }
    }
    limits["buckets"] = .array(buckets)
    return try XCTUnwrap(
      OrcaAccountUsage.parse([
        "status": "ok", "rateLimits": .object(limits),
        "account": ["email": .string(name + "@example.test"), "providerAccountId": .string(name)]
      ])?.first)
  }

  /// The accounts of `subscriptionsPopover` in `design/elyx/blocks/subscriptions-popover.elyx`.
  private func sample(offline: Bool = false) throws -> [HostQuotas] {
    let codex = try reading("codex", "dev", [("session", 84, 32), ("weekly", 52, 2 * 1440)])
    let older = try reading("codex", "dev", [("session", 80, 36), ("weekly", 52, 2 * 1440)], read: 4)
    let claude = try reading("claude", "personal", [("session", 68, 102), ("weekly", 41, 2 * 1440)])
    func gemini(read minutes: Double = 1) throws -> OrcaAccountUsage {
      try reading(
        "antigravity", "dev", [("Pro quota", 46, nil), ("Flash quota", 9, nil), ("Requests", 31, nil)],
        read: minutes)
    }
    let team = try reading("claude", "ops", [("session", 19, 255)], read: 12)
    return [
      .init(id: "mac", label: "Local", accounts: [claude, try gemini()]),
      .init(id: "a", label: "lab-1", accounts: [codex, claude, try gemini()]),
      .init(id: "b", label: "gpu-01", accounts: [older, try gemini(read: 9), team], isOnline: !offline)
    ]
  }

  @MainActor
  func testTheWordsAreThoseOfTheDesign() throws {
    let center = SubscriptionCenter(preferences: TestPreferences(), initial: try sample())
    let codex = try XCTUnwrap(center.entries.first)
    let lines = codex.lines(at: now)
    XCTAssertEqual(lines.map(\.label), ["5h · resets 32m", "7d weekly"])
    XCTAssertEqual(lines.map(\.value), ["84%", "52%"])
    XCTAssertEqual(lines.map(\.percent), [84, 52])
    XCTAssertNil(lines[0].help)
    XCTAssertEqual(lines[1].help?.hasPrefix("7d · resets "), true)
    XCTAssertEqual(codex.mainLine(at: now)?.value, "84%")
    XCTAssertEqual(codex.logins.map(\.label), ["lab-1", "gpu-01"])
    XCTAssertEqual(codex.logins.map { Subscription.age($0.readAt, at: now) }, ["1m ago", "4m ago"])
    let gemini = try XCTUnwrap(center.entries.first { $0.account.provider == "antigravity" })
    XCTAssertEqual(gemini.lines(at: now).map(\.label), ["Pro quota", "Flash quota", "Requests"])

    XCTAssertEqual(SubscriptionCenter.scope(of: center.entries), "4 accounts on 3 hosts")
    XCTAssertEqual(SubscriptionCenter.scope(of: [codex]), "1 account on 2 hosts")
    XCTAssertEqual(SubscriptionCenter.scope(of: []), "0 accounts on 0 hosts")
    XCTAssertEqual(center.freshness(of: center.entries, at: now), "Updated 1m ago")
    XCTAssertEqual(center.freshness(of: []), "")
  }

  @MainActor
  func testAnOfflineHostIsNamedAndOnlyItsOwnAccountsAreOld() throws {
    let center = SubscriptionCenter(preferences: TestPreferences(), initial: try sample(offline: true))
    XCTAssertEqual(center.freshness(of: center.entries, at: now), "gpu-01 offline · 4m ago")
    let team = try XCTUnwrap(center.entries.first { $0.account.email == "ops@example.test" })
    XCTAssertEqual(team.lines(at: now).first?.label, "5h · 12m ago")
    XCTAssertEqual(team.lines(at: now).first?.help, "5h · resets 4h15m")
    XCTAssertEqual(team.lines(at: now).first?.value, "19%")
    // Nobody knows how full the next window is.
    let later = now.addingTimeInterval(5 * 3600)
    XCTAssertEqual(team.lines(at: later).first?.value, "—")
    XCTAssertEqual(team.lines(at: later).first?.percent, 0)
    let codex = try XCTUnwrap(center.entries.first)
    XCTAssertEqual(codex.lines(at: now).first?.label, "5h · resets 32m", "lab-1 still answers")
    XCTAssertEqual(codex.offlineHosts, ["gpu-01"])
  }

  func testTheNextWindowIsAsNearAsItsWords() throws {
    let zone = try XCTUnwrap(TimeZone(identifier: "UTC"))
    func words(_ minutes: Double) throws -> String? {
      try reading("codex", "dev", [("session", 1, minutes)]).windows.first?.reset(at: now, in: zone)
    }
    // `now` is 21 September 2026, a Monday, at 14:13.
    XCTAssertEqual(try words(-3), "now")
    XCTAssertEqual(try words(59.2), "1h")
    XCTAssertEqual(try words(102), "1h42m")
    XCTAssertEqual(try words(3 * 1440), "Thu")
    XCTAssertEqual(try words(7 * 1440), "Sep 28")
    func own(_ text: String) throws -> String? {
      let raw: JSONValue = [
        "status": "ok", "account": .object([:]),
        "rateLimits": [
          "provider": "kimi", "session": ["usedPercent": 1, "resetDescription": .string(text)]
        ]
      ]
      return try XCTUnwrap(OrcaAccountUsage.parse(raw)?.first?.windows.first).reset(at: now)
    }
    XCTAssertEqual(try own("Resets 3pm"), "3pm")
    XCTAssertEqual(try own(" 32m "), "32m")
    XCTAssertNil(try own("  "))
  }

  func testAnAccountWithoutWindowsShowsItsMoney() throws {
    let paid = try reading(
      "deepseek", "dev", [],
      more: [
        "prepaidBalance": ["entries": [["currencyCode": "USD", "total": 12.4]]],
        "apiSpend": ["day": "2026-09-21", "costUsd": 3.2, "partlyUnpriced": true, "tokens": 1_250_000]
      ])
    let entry = try XCTUnwrap(
      Subscription.merge([.init(id: "a", label: "A", accounts: [paid])], now: now).first)
    XCTAssertEqual(entry.lines(at: now).map(\.label), ["Balance", "Today"])
    XCTAssertEqual(entry.lines(at: now).map(\.value), ["$12.40", "$3.20+"])
    XCTAssertTrue(entry.lines(at: now).allSatisfy { $0.percent == nil })
    XCTAssertEqual(entry.mainLine(at: now)?.label, "Balance")
    XCTAssertNil(entry.fill)
    XCTAssertEqual(SubscriptionMetrics.height(of: entry), 72)
    let unpriced = try reading(
      "claude", "dev", [], more: ["apiSpend": ["day": "2026-09-21", "tokens": 1_250_000]])
    let tokens = Subscription.merge([.init(id: "a", label: "A", accounts: [unpriced])]).first
    XCTAssertEqual(tokens?.lines(at: now).map(\.value), ["1.2M tokens"])
  }

  /// The numbers are those of `subscriptionsPopover` and `subscriptionsReorder` in the design.
  @MainActor
  func testCardsAreAsTallAsInTheDesignAndLandInTheNearestPlace() throws {
    let center = SubscriptionCenter(preferences: TestPreferences(), initial: try sample())
    XCTAssertEqual(center.entries.map(\.percent), [84, 68, 46, 19])
    let cards = center.entries
    XCTAssertEqual(cards.map { SubscriptionMetrics.height(of: $0) }, [72, 72, 104, 72])
    XCTAssertTrue(cards.allSatisfy { $0.lines().count == $0.lineCount })
    XCTAssertEqual(SubscriptionMetrics.height(of: cards), 332)
    XCTAssertEqual(SubscriptionMetrics.height(of: cards, isHeld: true), 328)
    XCTAssertEqual(SubscriptionMetrics.height(of: Array(cards.prefix(1)), isHeld: true), 72)

    let plan = try XCTUnwrap(DragPlan(cards[0].id, in: cards))
    XCTAssertEqual((0..<4).map(plan.top(of:)), [0, 76, 184, 260])
    XCTAssertEqual([-20, 37, 39, 129, 131, 900].map { plan.place(at: $0) }, [0, 0, 1, 1, 2, 3])
    for slot in 0..<4 {
      let rules = (0..<4).filter { SubscriptionMetrics.hasRule(above: $0, of: 4, slot: slot) }
      XCTAssertEqual(rules, [[2, 3], [1, 3], [1, 2], [1, 2]][slot], "the list keeps its height")
    }
    XCTAssertEqual((0..<4).filter { SubscriptionMetrics.hasRule(above: $0, of: 4) }, [1, 2, 3])

    XCTAssertEqual((0..<4).map(plan.follower(at:)), [cards[1].id, cards[2].id, cards[3].id, nil])
    let follower = plan.arranged(cards, at: 2)[3].id
    XCTAssertEqual(plan.follower(at: 2), follower)
    center.move(cards[0].id, before: plan.follower(at: 2))
    XCTAssertEqual(center.entries.map(\.percent), [68, 46, 84, 19])
    XCTAssertNil(DragPlan("gone", in: cards))
  }
}
