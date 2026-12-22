import Foundation
import XCTest

@testable import OrcaProtocol

final class ContextUsageTests: XCTestCase {
  private func facts(_ used: JSONValue?, window: JSONValue? = nil) -> OrcaContextFacts? {
    var raw: [String: JSONValue] = [:]
    raw["used"] = used
    raw["window"] = window
    return OrcaContextFacts(.object(raw))
  }

  private func estimate(_ input: Int64, at time: Int64) -> JSONValue {
    [
      "kind": "estimate", "capturedAt": .int(time),
      "usage": [
        "inputTokens": .int(input), "cacheCreationInputTokens": 0, "cacheReadInputTokens": 0,
        "outputTokens": 0
      ]
    ]
  }

  func testEveryKindOfCountReadsTheWayOrcaDrawsIt() {
    let report: JSONValue = [
      "kind": "report", "model": "pi", "usedTokens": 78031, "windowTokens": 128_000,
      "percentage": 60.96171875, "capturedAt": 2,
      "categories": [
        ["id": "messages", "name": "Messages", "tokens": 70000],
        ["name": "MCP tools", "tokens": 9000, "deferred": true], ["name": "Broken"]
      ]
    ]
    // A report was measured against its own window, not the one stated beside it.
    XCTAssertEqual(
      facts(report, window: ["tokens": 1_000_000, "capturedAt": 3])?.usage,
      .init(
        percent: 61, tokens: 78031, window: 128_000,
        categories: [
          .init(name: "Messages", tokens: 70000), .init(name: "MCP tools", tokens: 9000, deferred: true)
        ]))

    let response: JSONValue = [
      "kind": "estimate", "capturedAt": 2,
      "usage": [
        "inputTokens": 2, "cacheCreationInputTokens": 15000, "cacheReadInputTokens": 124_822,
        "outputTokens": 9000
      ]
    ]
    XCTAssertEqual(
      facts(response, window: ["tokens": 1_048_576, "capturedAt": 1])?.usage,
      .init(percent: 13, tokens: 139_824, window: 1_048_576))
    XCTAssertNil(facts(response)?.usage, "An estimate means nothing without a window")

    XCTAssertEqual(
      facts(["kind": "percentage", "percentage": 42.4, "capturedAt": 1])?.usage, .init(percent: 42))
    XCTAssertEqual(
      facts(estimate(1200, at: 1), window: ["tokens": 1000, "capturedAt": 1])?.usage,
      .init(percent: 120, tokens: 1200, window: 1000))
    for kind in ["unknown", "future"] {
      let gone = facts(["kind": .string(kind), "capturedAt": 1], window: ["tokens": 1000, "capturedAt": 1])
      XCTAssertEqual(gone?.counted, true)
      XCTAssertNil(gone?.usage, kind)
    }
  }

  func testNonsenseFromTheWireIsNoReading() {
    XCTAssertNil(OrcaContextFacts(nil))
    XCTAssertNil(OrcaContextFacts(.null))
    XCTAssertNil(OrcaContextFacts([]))
    XCTAssertEqual(OrcaContextFacts([:]), OrcaContextFacts())
    XCTAssertEqual(facts(.null, window: .null)?.counted, false)
    let window: JSONValue = ["tokens": 1000, "capturedAt": 1]
    let broken: [JSONValue] = [
      ["kind": "report"], ["kind": "percentage"], ["kind": "estimate"],
      ["kind": "percentage", "percentage": -3], ["kind": "percentage", "percentage": 1e300],
      ["kind": "report", "usedTokens": 10, "windowTokens": 0],
      ["kind": "estimate", "usage": ["inputTokens": 1e300]]
    ]
    for used in broken { XCTAssertNil(facts(used, window: window)?.usage, "\(used)") }
    for tokens in [JSONValue.int(0), .int(-1), .double(1e300), .string("1000")] {
      XCTAssertNil(facts(estimate(10, at: 1), window: ["tokens": tokens, "capturedAt": 1])?.usage)
    }
    // A share too large for Int must not trap.
    let huge = estimate(9_000_000_000_000_000_000, at: 1)
    XCTAssertNil(facts(huge, window: ["tokens": 1, "capturedAt": 1])?.usage)
  }

  func testTheLaterMeasurementWinsForEachPartWhateverItsOrder() throws {
    let old = try XCTUnwrap(facts(estimate(500, at: 10), window: ["tokens": 1000, "capturedAt": 10]))
    let new = try XCTUnwrap(facts(estimate(700, at: 20)))
    XCTAssertEqual(old.updated(by: new).usage, .init(percent: 70, tokens: 700, window: 1000))
    XCTAssertEqual(new.updated(by: old), old.updated(by: new))
    XCTAssertEqual(old.updated(by: nil), old)
    XCTAssertEqual(OrcaContextFacts().updated(by: old), old)

    let window = try XCTUnwrap(facts(nil, window: ["tokens": 2000, "capturedAt": 30]))
    XCTAssertEqual(
      old.updated(by: new).updated(by: window).usage, .init(percent: 35, tokens: 700, window: 2000))

    // Two facts from one moment: the one that came last.
    let retold = try XCTUnwrap(facts(estimate(800, at: 20)))
    XCTAssertEqual(old.updated(by: new).updated(by: retold).usage?.tokens, 800)

    let unknown = try XCTUnwrap(facts(["kind": "unknown", "capturedAt": 25]))
    XCTAssertNil(old.updated(by: unknown).updated(by: new).usage, "A late count can't outlive a compaction")
  }

  func testTurnRowsAndOptionsCarryTheSameFacts() throws {
    let context: JSONValue = [
      "used": ["kind": "percentage", "percentage": 34, "capturedAt": 1]
    ]
    let bodies: [JSONValue] = [
      ["kind": "turn", "turnId": "1", "state": "running", "contextUsage": context],
      [
        "kind": "status", "text": "",
        "turnLifecycle": ["turnId": "1", "state": "running", "contextUsage": context]
      ]
    ]
    for body in bodies {
      let row = try XCTUnwrap(OrcaChatItem.parse(["itemId": "turn", "sequence": 4, "body": body]))
      XCTAssertEqual(row.detail.context?.usage, .init(percent: 34))
    }
    let plain = try XCTUnwrap(
      OrcaChatItem.parse([
        "itemId": "answer", "sequence": 5,
        "body": ["kind": "message", "role": "assistant", "blocks": [["type": "text", "text": "Hi"]]]
      ]))
    XCTAssertNil(plain.detail.context)

    let options = OrcaComposerOptions([
      "contextUsage": ["current": context, "contextFloor": ["epoch": "e", "sequence": 7]]
    ])
    XCTAssertEqual(options.context?.usage, .init(percent: 34))
    XCTAssertEqual(options.contextFloorSequence, 7)
    XCTAssertEqual(OrcaComposerOptions(["contextUsage": ["current": [:]]]).context?.counted, false)
    XCTAssertNil(OrcaComposerOptions([:]).context, "This agent never reports its context")
  }
}
