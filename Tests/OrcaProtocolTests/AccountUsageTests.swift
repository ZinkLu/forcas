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

  func testManualAndAutomaticRequestContracts() async throws {
    let transport = CompanionRPCFixture(["accounts.list": [snapshot, snapshot]])
    let client = OrcaUsageClient(transport)
    let first = try await client.accounts()
    let refreshed = try await client.accounts(refresh: true)
    XCTAssertEqual(first, refreshed)
    let calls = await transport.calls
    XCTAssertEqual(calls.map(\.method), ["accounts.list", "accounts.list"])
    XCTAssertEqual(calls.first?.params, ["refreshStaleUsage": true])
    XCTAssertEqual(calls.last?.params, ["refreshUsage": true])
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
