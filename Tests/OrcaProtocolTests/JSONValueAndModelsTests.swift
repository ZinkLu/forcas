import Foundation
import OrcaProtocol
import XCTest

final class JSONValueAndModelsTests: XCTestCase {
  func testJSONValueRoundTripPreservesTypesIncludingBoolVsInt() throws {
    let original: JSONValue = [
      "nilVal": nil,
      "flagTrue": true,
      "flagFalse": false,
      "zero": 0,
      "one": 1,
      "neg": -42,
      "pi": 3.14159,
      "text": "hello \"orca\"\nline2",
      "list": [true, 1, false, 0, "abc", nil],
      "nested": ["k": "v"]
    ]

    let data = try original.encodeToData()
    let decoded = try JSONValue.decode(from: data)

    XCTAssertEqual(decoded, original)
    XCTAssertEqual(decoded["flagTrue"], .bool(true))
    XCTAssertEqual(decoded["flagFalse"], .bool(false))
    XCTAssertEqual(decoded["one"], .int(1))
    XCTAssertEqual(decoded["zero"], .int(0))
    XCTAssertNil(decoded["flagTrue"]?.intValue)
    XCTAssertNil(decoded["one"]?.boolValue)
    XCTAssertEqual(decoded["pi"]?.doubleValue ?? 0, 3.14159, accuracy: 0.00001)
    XCTAssertEqual(decoded["nested"]?["k"]?.stringValue, "v")
  }

  func testStrictUTF8JSONParserMatchesJSONDecoderAndHandlesEdgeCases() throws {
    let sample = """
      {
        "empty": "",
        "unicode": "中文 👩‍💻 \\u4E2D\\u6587 \\uD83D\\uDE80",
        "escapes": "\\\"\\\\\\/\\b\\f\\n\\r\\t",
        "intMin": -9223372036854775808,
        "intMax": 9223372036854775807,
        "negZero": -0,
        "bigFloat": 9223372036854775808,
        "sci": -1.25e-4,
        "nested": [[{}, [true, false, null]], {"k": [1, 2.5, 3e2]}]
      }
      """
    let data = Data(sample.utf8)
    let fast = try JSONValue.decode(from: data)
    let reference = try JSONDecoder().decode(JSONValue.self, from: data)
    XCTAssertEqual(fast["empty"], .string(""))
    XCTAssertEqual(fast["unicode"], .string("中文 👩‍💻 中文 🚀"))
    XCTAssertEqual(fast["escapes"], .string("\"\\/\u{08}\u{0C}\n\r\t"))
    XCTAssertEqual(fast["intMin"], .int(Int64.min))
    XCTAssertEqual(fast["intMax"], .int(Int64.max))
    XCTAssertEqual(fast["negZero"], .int(0))
    XCTAssertEqual(fast["bigFloat"]?.doubleValue ?? 0, 9223372036854775808.0, accuracy: 1024)
    XCTAssertEqual(fast["sci"]?.doubleValue ?? 0, -1.25e-4, accuracy: 1e-12)
    XCTAssertEqual(fast["unicode"], reference["unicode"])
    XCTAssertEqual(fast["escapes"], reference["escapes"])
    XCTAssertEqual(fast["intMin"], reference["intMin"])
    XCTAssertEqual(fast["intMax"], reference["intMax"])

    let invalidInputs = [
      "",
      "   ",
      "{",
      "[1,]",
      "{\"a\":1,}",
      "01",
      "-01",
      "+1",
      ".5",
      "1.",
      "1e",
      "1e+",
      "\"unterminated",
      "\"raw\nnewline\"",
      "\"\\x20\"",
      "\"\\uD800\"",
      "\"\\uDC00\"",
      "\"\\uD800\\u0041\"",
      "true false",
      "nul",
      String(repeating: "[", count: 300) + String(repeating: "]", count: 300)
    ]
    for bad in invalidInputs {
      XCTAssertThrowsError(try JSONValue.decode(from: bad), "Expected parse failure for: \(bad)")
    }

    // Reject invalid UTF-8 byte sequences inside strings.
    let badUTF8 = Data([0x22, 0xFF, 0xFE, 0x22])
    XCTAssertThrowsError(try JSONValue.decode(from: badUTF8))
  }

  func testPairingURLParsingSupportsAllSchemesAndRejectsInvalid() throws {
    let json = """
      {"v":2,"endpoint":"ws://127.0.0.1:6768","deviceToken":"tok_abc123","publicKeyB64":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=","scope":"runtime"}
      """
    let b64url = Data(json.utf8)
      .base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")

    let fromOrca = try OrcaPairingParser.parse("orca://pair?code=\(b64url)")
    let fromForcas = try OrcaPairingParser.parse("forcas://pair?code=\(b64url)")
    let fromFragment = try OrcaPairingParser.parse("orca://pair#\(b64url)")
    let fromHTTPS = try OrcaPairingParser.parse("https://app.orca.so/mobile#pair=\(b64url)")
    let fromRaw = try OrcaPairingParser.parse(b64url)

    XCTAssertEqual(fromOrca, fromForcas)
    XCTAssertEqual(fromOrca, fromFragment)
    XCTAssertEqual(fromOrca, fromHTTPS)
    XCTAssertEqual(fromOrca, fromRaw)
    XCTAssertEqual(fromOrca.endpoint, "ws://127.0.0.1:6768")
    XCTAssertEqual(fromOrca.deviceToken, "tok_abc123")

    XCTAssertThrowsError(try OrcaPairingParser.parse("")) { error in
      XCTAssertEqual(error as? OrcaPairingError, .invalidURL)
    }
    XCTAssertThrowsError(try OrcaPairingParser.parse("forcas://other?code=abc")) { error in
      XCTAssertEqual(error as? OrcaPairingError, .invalidURL)
    }
    XCTAssertThrowsError(try OrcaPairingParser.parse("orca://pair?code=!!!not-base64!!!")) { error in
      XCTAssertEqual(error as? OrcaPairingError, .invalidBase64)
    }
    let badPayload = Data("{\"v\":2,\"endpoint\":\"\"}".utf8).base64EncodedString()
    XCTAssertThrowsError(try OrcaPairingParser.parse(badPayload)) { error in
      XCTAssertEqual(error as? OrcaPairingError, .invalidPayload)
    }
  }

  func testBotListSnapshotSortingAndNeedsYouParsing() {
    let raw: JSONValue = [
      "bots": [
        [
          "id": "b-unordered-z",
          "name": "Zebra",
          "agent": "codex",
          "folderWorkspaceId": "ws-z"
        ],
        [
          "id": "b-second",
          "name": "Beta",
          "agent": "claude",
          "folderWorkspaceId": "ws-2",
          "sidebarOrder": 1
        ],
        [
          "id": "b-unordered-a",
          "name": "Alpha",
          "agent": "claude",
          "folderWorkspaceId": "ws-a"
        ],
        [
          "id": "b-first",
          "name": "Omega",
          "agent": "antigravity",
          "folderWorkspaceId": "ws-1",
          "sidebarOrder": 0
        ]
      ],
      "needsYou": [
        "b-second": 3
      ]
    ]

    let snapshot = OrcaBotListSnapshot.parse(raw)
    XCTAssertEqual(
      snapshot.bots.map(\.id),
      ["b-first", "b-second", "b-unordered-a", "b-unordered-z"]
    )
    XCTAssertEqual(snapshot.needsYouCounts["b-second"], 3)
  }

  func testChatRowDisplayTitleFallbacks() {
    let titled = OrcaBotChatRow(
      id: "c1",
      title: "Release check",
      lastActivityAt: 1,
      lastAsked: "ignored",
      lastSaid: nil,
      home: true,
      closed: false
    )
    XCTAssertEqual(titled.displayTitle, "Release check")

    let home = OrcaBotChatRow(
      id: "c2",
      title: "   ",
      lastActivityAt: 1,
      lastAsked: "ignored",
      lastSaid: nil,
      home: true,
      closed: false
    )
    XCTAssertEqual(home.displayTitle, "Home Chat")

    let asked = OrcaBotChatRow(
      id: "c3",
      title: nil,
      lastActivityAt: 1,
      lastAsked: "Fix the CI build failure on macOS",
      lastSaid: nil,
      home: false,
      closed: false
    )
    XCTAssertEqual(asked.displayTitle, "Fix the CI build failure on macOS")
  }

  func testSessionStatusParsingAndSubtitles() {
    let rawApproval: JSONValue = [
      "sessionId": "s1",
      "workspaceId": "ws-1",
      "agent": "claude",
      "status": "attention",
      "awaitsApproval": ["tool": "bash", "input": "git push"],
      "updatedAt": 1700000000000.0
    ]
    let status = OrcaSessionStatus.parse(rawApproval)
    XCTAssertEqual(status?.status, .attention)
    XCTAssertEqual(status?.activitySubtitle, "Approve bash")

    let working = OrcaSessionStatus(
      sessionId: "s2",
      workspaceId: "ws-2",
      agent: "codex",
      status: .working,
      toolName: "ripgrep",
      toolInput: "ForcasStore"
    )
    XCTAssertEqual(working.activitySubtitle, "ripgrep · ForcasStore")

    let stopping = OrcaSessionStatus(
      sessionId: "s3",
      workspaceId: "ws-3",
      agent: "claude",
      status: .working,
      stopping: true
    )
    XCTAssertEqual(stopping.activitySubtitle, "Stopping…")
  }

  func testChatItemParsingAllVariantsAndHistoryPage() {
    let pageJSON: JSONValue = [
      "sessionId": "sess-1",
      "fence": 7,
      "hasOlder": true,
      "removedItemIds": ["old-1"],
      "items": [
        [
          "itemId": "i-user",
          "sequence": 1,
          "body": [
            "kind": "message",
            "role": "user",
            "blocks": [
              ["type": "text", "text": "Inspect repo"],
              ["type": "image-ref"]
            ]
          ]
        ],
        [
          "itemId": "i-tool",
          "sequence": 2,
          "body": [
            "kind": "tool-call",
            "name": "bash",
            "state": "completed",
            "input": ["command": "swift test"],
            "output": ["head": "All tests passed"]
          ]
        ],
        [
          "itemId": "i-approval",
          "sequence": 3,
          "revision": 2,
          "body": [
            "kind": "approval",
            "title": "Run shell command",
            "detail": "git push",
            "options": [
              ["id": "allow", "label": "Allow", "intent": "allow_once"]
            ],
            "resolution": ["state": "pending"]
          ]
        ],
        [
          "itemId": "i-diff",
          "sequence": 4,
          "body": ["kind": "diff", "path": "Package.swift"]
        ]
      ]
    ]

    let page = OrcaHistoryPage.parse(pageJSON)
    XCTAssertEqual(page.sessionId, "sess-1")
    XCTAssertEqual(page.fence, 7)
    XCTAssertTrue(page.hasOlder)
    XCTAssertEqual(page.removedItemIds, ["old-1"])
    XCTAssertEqual(page.items.count, 4)

    XCTAssertEqual(page.items[0].kind, .userMessage(text: "Inspect repo\n[Image]"))
    XCTAssertEqual(
      page.items[1].kind,
      .toolCall(
        name: "bash",
        state: "completed",
        inputSummary: "swift test",
        outputPreview: "All tests passed"
      )
    )
    XCTAssertEqual(page.items[3].kind, .diff(path: "Package.swift"))
    if case .approval(let title, let detail, let options, let state, _) = page.items[2].kind {
      XCTAssertEqual(title, "Run shell command")
      XCTAssertEqual(detail, "git push")
      XCTAssertEqual(options.map(\.id), ["allow"])
      XCTAssertEqual(state, "pending")
    } else {
      XCTFail("Expected approval chat item")
    }
  }
}
