import Foundation
import OrcaProtocol
import XCTest

final class AccountUsageTests: XCTestCase {
  private var snapshot: JSONValue {
    [
      "codex": [
        "activeAccountId": "a",
        "accounts": [
          ["id": "a", "email": "first@example.test", "workspaceAccountId": "org"],
          ["id": "b", "email": "second@example.test", "providerAccountId": "remote"]
        ]
      ],
      "claude": [
        "activeAccountId": .null, "systemDefaultEmail": "default@example.test",
        "systemDefaultOrganizationUuid": "acme"
      ],
      "rateLimits": [
        "claude": [
          "provider": "claude", "status": "error",
          "session": ["usedPercent": 84.2, "windowMinutes": 300, "resetsAt": 60_000],
          "weekly": ["usedPercent": 105, "windowMinutes": 10_080],
          "extraUsage": ["enabled": true, "spentPercent": -1]
        ],
        "codex": [
          "provider": "codex", "status": "ok", "session": ["usedPercent": 2],
          "usageMetadata": ["readingAccount": ["accountId": "b"]]
        ],
        "inactiveCodexAccounts": [
          [
            "accountId": "a",
            "rateLimits": [
              "provider": "codex", "status": "ok",
              "monthly": ["usedPercent": 18, "windowMinutes": 43_200]
            ]
          ],
          ["accountId": "old", "rateLimits": .null]
        ],
        "antigravity": [
          "provider": "antigravity", "status": "ok",
          "buckets": [["usedPercent": 6, "name": "Pro"], ["usedPercent": 7, "windowName": "Flash"]]
        ],
        "kimi": ["provider": "kimi", "status": "unavailable", "session": .null]
      ]
    ]
  }

  func testAccountSnapshotsUseActualReadingIdentitiesAndNamedWindows() throws {
    let items = try XCTUnwrap(OrcaAccountUsage.parse(["type": "snapshot", "snapshot": snapshot]))
    XCTAssertEqual(items.count, 4)
    let claude = try XCTUnwrap(items.first(where: { $0.provider == "claude" }))
    XCTAssertEqual(claude.windows.map(\.label), ["5h", "7d", "Extra"])
    XCTAssertEqual(claude.windows.map(\.percent), [84.2, 100, 0])
    XCTAssertEqual(claude.windows.first?.resetsAt, Date(timeIntervalSince1970: 60))
    XCTAssertTrue(claude.cached)
    XCTAssertEqual(claude.organization, "acme")
    XCTAssertEqual(claude.email, "default@example.test")
    XCTAssertEqual(
      items.first(where: { $0.provider == "antigravity" })?.windows.map(\.label), ["Pro", "Flash"])
    XCTAssertEqual(items.first(where: { $0.accountID == "b" })?.providerAccount, "remote")
    XCTAssertEqual(items.first(where: { $0.accountID == "a" })?.organization, "org")
    XCTAssertEqual(items.first(where: { $0.accountID == "a" })?.windows.first?.label, "30d")
    XCTAssertNil(OrcaAccountUsage.parse(["type": "end"]))
  }

  func testWslAndDefaultLanesDoNotBorrowHostIdentity() throws {
    let items = try XCTUnwrap(
      OrcaAccountUsage.parse([
        "codex": [
          "activeAccountIdsByRuntime": ["host": "a", "wsl": ["Ubuntu": "b"]],
          "accounts": [["id": "a", "email": "a@example.test"], ["id": "b", "email": "b@example.test"]]
        ],
        "rateLimits": [
          "codexTarget": ["runtime": "wsl", "wslDistro": "Ubuntu"],
          "codex": ["provider": "codex", "session": ["usedPercent": 2]]
        ]
      ]))
    XCTAssertEqual(items.first?.email, "b@example.test")
  }

  func testEveryReadSaysWhetherToRefresh() async throws {
    let transport = CompanionRPCFixture(["accounts.list": [snapshot, snapshot, snapshot, snapshot]])
    let client = OrcaUsageClient(transport)
    let first = try await client.accounts()
    let summary = try await client.accounts(summaryOnly: true)
    let refreshed = try await client.accounts(refresh: true)
    let summaryRefresh = try await client.accounts(refresh: true, summaryOnly: true)
    XCTAssertEqual(first, refreshed)
    XCTAssertEqual(first, summary)
    XCTAssertEqual(first, summaryRefresh)
    let calls = await transport.calls
    XCTAssertEqual(Set(calls.map(\.method)), ["accounts.list"])
    XCTAssertEqual(
      calls.map(\.params),
      [
        ["refreshUsage": false, "refreshStaleUsage": true], ["refreshUsage": false], ["refreshUsage": true],
        ["refreshUsage": true]
      ])
  }

  func testAccountsKeepTheirIdentityAcrossHosts() throws {
    let claude: JSONValue = [
      "claude": [
        "accounts": [["id": "a", "email": " Me@Example.test ", "organizationUuid": "org"]],
        "systemDefaultEmail": "me@example.test"
      ],
      "codex": [
        "accounts": [
          ["id": "c", "email": "me@example.test", "providerAccountId": "p", "workspaceAccountId": "w"],
          ["id": "old", "email": "me@example.test"]
        ],
        "systemDefault": ["email": "me@example.test", "providerAccountId": "p", "workspaceLabel": "Acme"]
      ],
      "rateLimits": [
        "claude": [
          "provider": "claude", "status": "ok", "session": ["usedPercent": 1],
          "usageMetadata": ["readingAccount": ["accountId": "a"]]
        ],
        "inactiveClaudeAccounts": [
          [
            "accountId": "claude-system-default",
            "rateLimits": ["provider": "claude", "status": "ok", "session": ["usedPercent": 2]]
          ]
        ],
        "inactiveCodexAccounts": [
          [
            "accountId": "codex-system-default",
            "rateLimits": ["provider": "codex", "status": "ok", "session": ["usedPercent": 3]]
          ],
          [
            "accountId": "c",
            "rateLimits": ["provider": "codex", "status": "ok", "session": ["usedPercent": 4]]
          ],
          [
            "accountId": "old",
            "rateLimits": ["provider": "codex", "status": "ok", "session": ["usedPercent": 5]]
          ]
        ],
        "grok": ["provider": "grok", "status": "ok", "monthly": ["usedPercent": 6]]
      ]
    ]
    let items = try XCTUnwrap(OrcaAccountUsage.parse(claude))
    func find(_ percent: Double) throws -> OrcaUsageIdentity? {
      try XCTUnwrap(items.first { $0.windows.first?.percent == percent }).identity
    }
    let saved = try XCTUnwrap(find(1))
    XCTAssertEqual(saved.email, "me@example.test")
    XCTAssertEqual(saved.scope, "org")
    let system = try XCTUnwrap(find(2))
    XCTAssertEqual(system.email, saved.email)
    XCTAssertNil(system.scope)
    // The same Codex account, saved on one host and the system login on another.
    XCTAssertEqual(try find(3), try find(4))
    XCTAssertEqual(try find(3)?.scope, "p")
    // One address can belong to several Codex accounts, so without the account id it is not a match.
    XCTAssertNil(try find(5))
    XCTAssertNil(try find(6))
  }

  func testAntigravityAccountsComeWithTheirReadings() throws {
    func reading(_ percent: JSONValue, _ mail: JSONValue = .null) -> JSONValue {
      [
        "provider": "antigravity", "status": "ok", "buckets": [["usedPercent": percent, "name": "Pro"]],
        "usageMetadata": ["account": ["email": mail]]
      ]
    }
    let accounts: JSONValue = [
      ["accountId": "1", "email": "one@example.test", "active": true, "rateLimits": reading(9)],
      ["accountId": "2", "email": "two@example.test", "active": false, "rateLimits": reading(20)],
      ["accountId": "3", "email": "three@example.test", "active": false, "rateLimits": .null]
    ]
    let items = try XCTUnwrap(
      OrcaAccountUsage.parse(["rateLimits": ["antigravity": reading(10), "antigravityAccounts": accounts]]))
    XCTAssertEqual(items.map(\.email), ["one@example.test", "two@example.test"])
    XCTAssertEqual(items.map { $0.windows.first?.percent }, [10, 20])
    XCTAssertEqual(items.map { $0.identity?.scope }, [nil, nil])
    // The reading names the login it used, even while a different account is marked active.
    let switched = try XCTUnwrap(
      OrcaAccountUsage.parse([
        "rateLimits": ["antigravity": reading(10, "two@example.test"), "antigravityAccounts": accounts]
      ]))
    XCTAssertEqual(switched.map(\.email), ["two@example.test", "one@example.test"])
    let alone = try XCTUnwrap(
      OrcaAccountUsage.parse(["rateLimits": ["antigravity": reading(10, "me@example.test")]]))
    XCTAssertEqual(alone.first?.identity?.email, "me@example.test")
  }

  func testAccountsWithoutAWindowKeepTheirRow() throws {
    let items = try XCTUnwrap(
      OrcaAccountUsage.parse([
        "codex": ["accounts": [["id": "a", "email": "me@example.test", "providerAccountId": "p"]]],
        "rateLimits": [
          "deepseek": [
            "provider": "deepseek", "status": "ok",
            "prepaidBalance": [
              "available": true,
              "entries": [["currencyCode": "USD", "total": 12.5, "granted": 0, "toppedUp": 12.5]]
            ]
          ],
          "claude": [
            "provider": "claude", "status": "ok", "usageMetadata": ["apiKeyBilling": true],
            "apiSpend": [
              "day": "2026-12-22", "costUsd": 3.25, "partlyUnpriced": true, "tokens": 900,
              "pricesKnown": true
            ]
          ],
          "muse": [
            "provider": "muse", "status": "ok",
            "apiSpend": [
              "day": "2026-12-22", "costUsd": 0, "partlyUnpriced": false, "tokens": 5, "pricesKnown": false
            ]
          ],
          "inactiveCodexAccounts": [
            ["accountId": "a", "rateLimits": ["provider": "codex", "status": "error"]]
          ],
          "kimi": ["provider": "kimi", "status": "unavailable"],
          "gemini": ["provider": "gemini", "status": "idle"]
        ]
      ]))
    XCTAssertEqual(Set(items.map(\.provider)), ["deepseek", "claude", "muse", "codex"])
    func find(_ provider: String) -> OrcaAccountUsage? { items.first { $0.provider == provider } }
    XCTAssertEqual(find("deepseek")?.balance?.entries.first?.total, 12.5)
    XCTAssertEqual(find("claude")?.spend?.dollars, 3.25)
    XCTAssertEqual(find("claude")?.spend?.isPartial, true)
    XCTAssertNil(find("muse")?.spend?.dollars)
    XCTAssertEqual(find("muse")?.spend?.tokens, 5)
    XCTAssertNil(find("codex")?.fullest)
  }

  func testTheFullestWindowIsATimeWindow() throws {
    func usage(_ limits: JSONValue) throws -> OrcaAccountUsage {
      try XCTUnwrap(OrcaAccountUsage.parse(["rateLimits": ["claude": limits]])?.first)
    }
    let extra: JSONValue = ["enabled": true, "spentPercent": 95]
    let plan = try usage([
      "provider": "claude", "status": "ok", "session": ["usedPercent": 12, "resetsAt": 60_000],
      "weekly": ["usedPercent": 88], "extraUsage": extra
    ])
    XCTAssertEqual(plan.fullest?.percent, 88)
    XCTAssertEqual(
      try usage(["provider": "claude", "status": "ok", "extraUsage": extra]).fullest?.percent, 95)
    let session = try XCTUnwrap(plan.windows.first)
    XCTAssertTrue(session.hasReset(at: Date(timeIntervalSince1970: 60)))
    XCTAssertFalse(session.hasReset(at: Date(timeIntervalSince1970: 59)))
    XCTAssertEqual(plan.fullest?.hasReset(), false)
  }

  func testSessionFallbackAndUnsupportedServer() async throws {
    let transport = CompanionRPCFixture([
      "agentSession.accountUsage": [
        [
          "status": "ok", "account": ["email": "legacy@example.test"],
          "rateLimits": ["provider": "codex", "session": ["usedPercent": 15]]
        ]
      ]
    ])
    let client = OrcaUsageClient(transport)
    let legacy = try await client.accounts(fallbackSession: "chat")
    XCTAssertEqual(legacy.first?.email, "legacy@example.test")
    let calls = await transport.calls
    XCTAssertEqual(calls.map(\.method), ["accounts.list", "agentSession.accountUsage"])
    XCTAssertEqual(calls.last?.params, ["sessionId": "chat"])
    do {
      _ = try await client.accounts()
      XCTFail("Expected unsupported RPC")
    } catch OrcaRpcError.invalidResponse {}
  }
}
