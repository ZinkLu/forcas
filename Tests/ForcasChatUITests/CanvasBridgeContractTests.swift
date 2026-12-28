import AppKit
import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasChatUI

/// Bidirectional bridge contract tests between Swift (`CanvasProjection` / `CanvasDiff` / `CanvasAction`)
/// and TypeScript (`Web/canvas/src/types.ts`).
@MainActor
final class CanvasBridgeContractTests: XCTestCase {
  private static let expectedRowKinds: Set<String> = [
    "user", "answer", "stack", "taskItem", "approval", "question", "receipt", "dispatch",
    "report", "subagent", "visual", "divider", "changes", "notice", "card", "attention",
    "images", "working"
  ]

  private static let expectedOpKinds: Set<String> = [
    "reset", "upsert", "append", "remove", "prepend", "latest", "reveal", "focus",
    "asset", "closeMenu", "insets", "background", "environment"
  ]

  private static let repoRoot: URL = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  private func item(_ id: String, _ body: JSONValue, seq: Int64 = 1, at time: Double = 0) throws
    -> OrcaChatItem
  {
    try XCTUnwrap(
      OrcaChatItem.parse([
        "itemId": .string(id), "body": body, "sequence": .int(seq), "observedAt": .double(time)
      ]))
  }

  private func buildFullContractBatch() throws -> JSONValue {
    var callbacks = ChatCallbacks()
    callbacks.openFile = { _ in }
    callbacks.openWorker = { _ in }
    callbacks.workerResult = { _ in nil }
    callbacks.canAnswer = { _ in true }
    callbacks.canCancelPrompt = { _ in true }
    callbacks.cancelPrompt = { _ in }
    callbacks.rewind = { _ in }
    callbacks.botQuestion = { _ in nil }
    callbacks.answerItem = { _, _, _ in }

    let userItem = try item(
      "m1",
      [
        "kind": "message", "role": "user",
        "blocks": [
          ["type": "text", "text": "@ChatTranscript.swift $review Fix the scrolling"],
          ["type": "image-ref", "path": "shots/before.png", "alt": "Before"]
        ]
      ],
      seq: 1,
      at: 1_700_000_000_000)

    let thoughtItem = try item(
      "s1",
      [
        "kind": "message", "role": "reasoning",
        "blocks": [["type": "text", "text": "Checking scroll anchor."]]
      ],
      seq: 2)
    let readItem = try item(
      "s2",
      [
        "kind": "tool-call", "name": "Read", "input": ["file_path": "/Users/dev/work/Sources/A.swift"],
        "output": "312 lines", "state": "completed"
      ],
      seq: 3)
    let editItem = try item(
      "s3",
      [
        "kind": "tool-call", "name": "Edit", "input": ["file_path": "/Users/dev/work/Sources/A.swift"],
        "state": "completed"
      ],
      seq: 4)
    let diffItem = try item(
      "s3d",
      [
        "kind": "diff", "path": "/Users/dev/work/Sources/A.swift",
        "patch": ["head": "@@ -1,1 +1,2 @@\n-old\n+new\n+added"]
      ],
      seq: 5)
    let runFailedItem = try item(
      "s4",
      [
        "kind": "tool-call", "name": "Bash", "input": ["command": "swift test"],
        "output": "error: expected 0, got 1", "state": "failed", "exitCode": 1
      ],
      seq: 6)

    let answerWithVisual = try item(
      "x1",
      [
        "kind": "message", "role": "assistant",
        "blocks": [
          [
            "type": "text",
            "text": "Scrolling is **smooth** now.\n::orca-visual{file=\"timings.html\" title=\"Open times\"}"
          ]
        ]
      ],
      seq: 7)

    let standaloneImage = try item(
      "i0",
      [
        "kind": "message", "role": "assistant",
        "blocks": [["type": "image-ref", "path": "shots/plot.png", "alt": "Plot"]]
      ],
      seq: 8)

    let openTaskNote = try item(
      "t1",
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "n1",
        "entries": [
          [
            "uid": "u1", "number": 12, "title": "Ship the scroll fix", "status": "needs_you",
            "event": "commented", "question": ["id": "e41", "text": "Which changes go out today?"]
          ],
          [
            "uid": "u2", "number": 13, "title": "Archive notes", "status": "done",
            "event": "status", "note": "Archived after release."
          ]
        ]
      ],
      seq: 9)

    let settledTaskNote = try item(
      "t2",
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "n2",
        "entries": [
          [
            "uid": "u3", "number": 14, "title": "Publish checksums", "status": "working",
            "event": "commented", "question": ["id": "e50", "text": "Sign the DMG?"]
          ]
        ]
      ],
      seq: 10,
      at: 1_700_000_000_000)

    let pendingApproval = try item(
      "p1",
      [
        "kind": "approval", "title": "Run a command", "detail": "git push origin main",
        "resolution": ["state": "pending"],
        "options": [
          ["id": "a", "label": "Allow Once", "intent": "allow_once"],
          ["id": "c", "label": "Deny", "intent": "reject_once"]
        ]
      ],
      seq: 11)

    let resolvedApproval = try item(
      "r1",
      [
        "kind": "approval", "title": "git push origin main",
        "options": [["id": "a", "label": "Allow Once", "intent": "allow_once"]],
        "resolution": ["state": "resolved", "selectedOptionId": "a"]
      ],
      seq: 12,
      at: 1_700_000_000_000)

    let pendingQuestion = try item(
      "q1",
      [
        "kind": "question",
        "questions": [
          [
            "id": "x", "question": "Which tests?", "header": "Tests", "multiSelect": true,
            "freeTextQuestionId": "x", "skippable": true,
            "options": [["id": "o1", "label": "Scroll"], ["id": "o2", "label": "Keyboard"]]
          ]
        ]
      ],
      seq: 13)

    let resolvedQuestion = try item(
      "r2",
      [
        "kind": "question",
        "questions": [
          ["id": "x", "question": "Which tests?", "options": [["id": "o1", "label": "Scroll"]]]
        ],
        "resolution": ["state": "resolved", "answers": [["questionId": "x", "optionIds": ["o1"]]]]
      ],
      seq: 14,
      at: 1_700_000_000_000)

    let dispatchRow = try AgentFixtures.start()
    let linkRow = try AgentFixtures.link()
    let reportRow = try AgentFixtures.row(AgentFixtures.mail(folded: true), "w1")

    let subagentItem = try XCTUnwrap(
      OrcaChatItem.parse([
        "itemId": "g1", "sequence": 15, "observedAt": 0, "agentId": "sub1",
        "body": [
          "kind": "message", "role": "assistant",
          "blocks": [["type": "text", "text": "Reviewing focus handling."]]
        ]
      ]))

    let dividerItem = try item(
      "h1",
      ["kind": "status", "presentation": "context-cleared", "text": "Context cleared"],
      seq: 16)

    let automationCard = try item(
      "o1",
      [
        "kind": "automation-saved",
        "automation": ["name": "Nightly"],
        "detail": "Runs at 02:00"
      ],
      seq: 17)

    let connectorCard = try item(
      "o2",
      [
        "kind": "status",
        "connectorOffer": ["source": "linear", "workspace": "Forcas", "addAccess": true]
      ],
      seq: 18)

    let usageAttention = try item(
      "e2",
      [
        "kind": "status",
        "presentation": "usage-limit",
        "failure": ["message": "Rate limit reached"]
      ],
      seq: 19)

    let stoppedNotice = try item(
      "n1",
      ["kind": "status", "orcaNotice": "turnStopped", "text": "Stopped after 8s"],
      seq: 20)

    let streamingAnswer = try item(
      "stream1",
      [
        "kind": "message", "role": "assistant", "streaming": true,
        "blocks": [["type": "text", "text": "Hello"]]
      ],
      seq: 21)

    let temporaryNotice = try item(
      "temp1",
      ["kind": "status", "text": "Temporary"],
      seq: 22)

    let skippedDividerItem = try item(
      "h2",
      ["kind": "status", "presentation": "compaction-skipped", "text": "Compaction skipped"],
      seq: 23)

    let ownerReplyMail = try item(
      "m-reply",
      [
        "kind": "message", "role": "user",
        "blocks": [
          [
            "type": "text",
            "text": """
            ──── From: ORCA:ITEMS (orca:items) ────
            Subject: Your owner changed item 12 "Ship the scroll fix"
            Your owner changed item 12 "Ship the scroll fix":
            - item 12 "Ship the scroll fix": answered your question (event e41): <<<<
            Which changes go out today? → Scroll fix only
            >>>>
            """
          ]
        ]
      ],
      seq: 24,
      at: 1_700_000_000_000)

    let baseItems: [OrcaChatItem] = [
      userItem, thoughtItem, readItem, editItem, diffItem, runFailedItem,
      answerWithVisual, standaloneImage, openTaskNote, settledTaskNote,
      pendingApproval, resolvedApproval, pendingQuestion, resolvedQuestion,
      subagentItem, dividerItem, skippedDividerItem, automationCard, connectorCard,
      usageAttention, stoppedNotice, streamingAnswer, temporaryNotice, ownerReplyMail
    ]

    let baseRows = baseItems.flatMap(\.fragments).map { ChatRow(item: $0, actionable: true) }
    let allRows = ChatRow.sections(baseRows + [dispatchRow, linkRow, reportRow])

    let subEntry = try XCTUnwrap(
      SubagentEntry([
        "id": "sub1", "label": "Focus review", "state": "working", "agentType": "codex",
        "tokens": 12_400, "operation": ["toolName": "Read"]
      ]))
    let heads: [String: SubagentHead] = [
      "sub1": SubagentHead(id: "sub1", entry: subEntry)
    ]

    let openQuestionState = try XCTUnwrap(
      BotItemQuestionState([
        "uid": "u1",
        "status": "needs_you",
        "lastEventId": "e41",
        "waitingAsk": "e41",
        "question": [
          "eventId": "e41",
          "text": "Which changes go out today?",
          "decisions": [
            [
              "question": "Which changes go out today?",
              "replies": [
                ["label": "Scroll fix only", "detail": "48 tests pass", "recommended": true],
                ["label": "Wait until Monday"]
              ]
            ]
          ]
        ]
      ]))
    let settledQuestionState = try XCTUnwrap(
      BotItemQuestionState([
        "uid": "u3",
        "status": "working",
        "lastEventId": "e51"
      ]))
    var memory = CanvasProjection.Memory()
    memory.questions["u1"] = .known(openQuestionState)
    memory.questions["u3"] = .known(settledQuestionState)

    let queuedMail = try AgentFixtures.queued("w2")
    var queueActions = QueueActions()
    queueActions.sendable = { _ in true }
    queueActions.editable = { _ in true }
    queueActions.removable = { _ in true }

    var turn = ChatTurnIndicator(working: true, activity: "Running tests", tokens: 3200)
    turn.start = Date(timeIntervalSince1970: 958)
    turn.agent = "claude"
    turn.streamingItem = "stream1"

    let projectionSource = CanvasProjection.Source(
      segments: ActivitySegment.segments(
        allRows.flatMap { $0.actions.isEmpty ? [$0.item] : $0.actions }, working: false),
      rows: allRows,
      turn: turn,
      heads: heads,
      queue: .init([queuedMail], transcript: true),
      queueActions: queueActions,
      callbacks: callbacks)

    let projection = CanvasProjection(projectionSource, memory)
    let now: Double = 1_000_000
    let resetRows = projection.rows.map { canonicalizeTimes($0.json(now: now)) }

    // Produce real diff ops (`prepend`, `upsert`, `append`, `remove`) against the real projected rows via CanvasDiff.
    let olderRow = CanvasRow("m0", "user", ["text": "Earlier prompt"])
    let streamBefore = try XCTUnwrap(projection.rows.first { $0.id == "stream1" })
    let tempBefore = try XCTUnwrap(projection.rows.first { $0.id == "temp1" })
    let streamAfter = CanvasRow("stream1", "answer", ["markdown": "Hello world", "streaming": true])
    let insertedRow = CanvasRow("n2", "notice", ["icon": "check", "text": "Verified"])

    let diffOps = CanvasDiff.ops(
      from: [streamBefore, tempBefore],
      to: [olderRow, streamAfter, insertedRow],
      older: true,
      now: now)

    let lookOp = CanvasBridge.Look(
      isDark: true, hasContrast: true, isSolid: true, isPaused: false, isCompact: true
    ).op
    let insetsOp = CanvasBridge.Insets(top: 52, bottom: 108).op

    var ops: [JSONValue] = [
      [
        "op": "reset",
        "rows": .array(resetRows),
        "open": ["k1"],
        "older": true
      ],
      lookOp,
      insetsOp,
      [
        "op": "asset", "key": "image:0:m1",
        "src": "data:image/gif;base64,R0lGODlhAQABAAAAACH5BAEKAAEALAAAAAABAAEAAAICTAEAOw==",
        "width": 1, "height": 1
      ],
      ["op": "asset", "key": "agent:missing", "src": .null]
    ]
    ops.append(contentsOf: diffOps)
    ops.append(contentsOf: [
      ["op": "prepend", "rows": [], "older": true, "failed": true],
      ["op": "reveal", "id": "m1"],
      ["op": "focus", "id": "t1#q0"],
      ["op": "latest"],
      ["op": "closeMenu"],
      ["op": "background", "hidden": false]
    ])

    return [
      "session": "contract-session",
      "rev": 1,
      "ops": .array(ops)
    ]
  }

  /// Replaces locale/timezone-dependent formatted `"time"` values (after asserting non-empty)
  /// with a deterministic string so CI across timezones matches the committed sample verbatim.
  private func canonicalizeTimes(_ value: JSONValue) -> JSONValue {
    switch value {
    case .object(let dict):
      var next: [String: JSONValue] = [:]
      for (key, entry) in dict {
        if key == "time", let formatted = entry.stringValue {
          XCTAssertFalse(formatted.isEmpty)
          next[key] = .string("14:02")
        } else {
          next[key] = canonicalizeTimes(entry)
        }
      }
      return .object(next)
    case .array(let list):
      return .array(list.map(canonicalizeTimes))
    default:
      return value
    }
  }

  private func formatJSON(_ value: JSONValue) throws -> String {
    let raw = try value.encodeToString()
    let data = Data(raw.utf8)
    let object = try JSONSerialization.jsonObject(with: data)
    let pretty = try JSONSerialization.data(
      withJSONObject: object,
      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    return String(decoding: pretty, as: UTF8.self)
  }

  private func extractBetween(_ text: String, start: String, end: String) throws -> String {
    let startRange = try XCTUnwrap(text.range(of: start), "Missing marker \(start)")
    let tail = text[startRange.upperBound...]
    let endRange = try XCTUnwrap(tail.range(of: end), "Missing marker \(end)")
    return String(tail[..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func testSwiftToTypeScriptBatchSampleCoversAllRowsAndOpsAndMatchesCommittedFile() throws {
    let batch = try buildFullContractBatch()
    let ops = try XCTUnwrap(batch["ops"]?.arrayValue)
    let opKinds = Set(ops.compactMap { $0["op"]?.stringValue })
    XCTAssertEqual(opKinds, Self.expectedOpKinds, "Contract batch must cover all 13 Op kinds")

    let resetRows = try XCTUnwrap(ops.first?["rows"]?.arrayValue)
    let rowKinds = Set(resetRows.compactMap { $0["kind"]?.stringValue })
    XCTAssertEqual(rowKinds, Self.expectedRowKinds, "Contract batch must cover all 18 Row kinds")

    let rendered = """
      // Generated from real Swift CanvasProjection & CanvasDiff output. Do not edit by hand.
      // Regenerate via: UPDATE_BRIDGE_SAMPLES=1 swift test --filter CanvasBridgeContractTests
      import type { Batch } from "../src/types";

      export const swiftBatchSample = /* @swift-sample-start */ \(try formatJSON(batch)) /* @swift-sample-end */ satisfies Batch;

      """

    let sampleURL = Self.repoRoot.appendingPathComponent("Web/canvas/test/swift-samples.ts")
    if ProcessInfo.processInfo.environment["UPDATE_BRIDGE_SAMPLES"] == "1" {
      try rendered.write(to: sampleURL, atomically: true, encoding: .utf8)
    }
    let committed = try String(contentsOf: sampleURL, encoding: .utf8)
    XCTAssertEqual(
      committed, rendered,
      "Web/canvas/test/swift-samples.ts is out of sync with Swift CanvasProjection/CanvasDiff. "
        + "Run UPDATE_BRIDGE_SAMPLES=1 swift test --filter CanvasBridgeContractTests")
  }

  func testTypeScriptToSwiftActionSamplesDecodeAllRetainedActions() throws {
    let fileURL = Self.repoRoot.appendingPathComponent("Web/canvas/test/action-samples.ts")
    let source = try String(contentsOf: fileURL, encoding: .utf8)

    let byKindJSON = try extractBetween(
      source, start: "/* @ts-actions-start */", end: "/* @ts-actions-end */")
    let extraJSON = try extractBetween(
      source, start: "/* @ts-extra-actions-start */", end: "/* @ts-extra-actions-end */")
    let devJSON = try extractBetween(
      source, start: "/* @ts-dev-actions-start */", end: "/* @ts-dev-actions-end */")

    let byKind = try XCTUnwrap(try JSONValue.decode(from: byKindJSON).objectValue)
    let extras = try XCTUnwrap(try JSONValue.decode(from: extraJSON).arrayValue)
    let devSamples = try XCTUnwrap(try JSONValue.decode(from: devJSON).arrayValue)

    var decodedCases: Set<String> = []
    func tag(_ action: CanvasAction) -> String {
      switch action {
      case .answerItem: "answerItem"
      case .decide: "decide"
      case .answerQuestion: "answerQuestion"
      case .cancelPrompt: "cancelPrompt"
      case .openWorker: "openWorker"
      case .openReport: "openReport"
      case .openAgent: "openAgent"
      case .openPreview: "openPreview"
      case .openDiagram: "openDiagram"
      case .openImage: "openImage"
      case .openFile: "openFile"
      case .openLink: "openLink"
      case .openItem: "openItem"
      case .openCustomLink: "openCustomLink"
      case .openPath: "openPath"
      case .openOrca: "openOrca"
      case .copy: "copy"
      case .loadOlder: "loadOlder"
      case .asset: "asset"
      case .detail: "detail"
      case .rewind: "rewind"
      case .choose: "choose"
      case .disclosure: "disclosure"
      case .menu: "menu"
      case .latest: "latest"
      case .painted: "painted"
      case .resync: "resync"
      #if DEBUG
        case .ready: "ready"
      #endif
      }
    }

    for (key, payload) in byKind {
      let decoded = try XCTUnwrap(CanvasAction(payload), "Failed to decode TS action sample '\(key)'")
      decodedCases.insert(tag(decoded))
    }
    for payload in extras {
      let decoded = try XCTUnwrap(CanvasAction(payload), "Failed to decode extra TS action sample \(payload)")
      decodedCases.insert(tag(decoded))
    }
    #if DEBUG
      for payload in devSamples {
        let decoded = try XCTUnwrap(CanvasAction(payload), "Failed to decode dev TS action sample \(payload)")
        decodedCases.insert(tag(decoded))
      }
    #endif

    var expectedCases: Set<String> = [
      "answerItem", "decide", "answerQuestion", "cancelPrompt", "openWorker", "openReport",
      "openAgent", "openPreview", "openDiagram", "openImage", "openFile", "openLink",
      "openItem", "openCustomLink", "openPath", "openOrca", "copy", "loadOlder", "asset",
      "detail", "rewind", "choose", "disclosure", "menu", "latest", "painted", "resync"
    ]
    #if DEBUG
      expectedCases.insert("ready")
    #endif
    XCTAssertEqual(
      decodedCases, expectedCases, "TS action samples must exercise every Swift CanvasAction case")
  }

  func testRemovedAndMalformedActionsAreRejected() {
    // Removed dead wire action `openItem` must no longer decode; item jumps go via `openLink` ("item:<n>").
    XCTAssertNil(CanvasAction(["action": "openItem", "number": 12]))
    XCTAssertEqual(CanvasAction(["action": "openLink", "url": "item:12"]), .openItem(number: 12))
    XCTAssertNil(CanvasAction(["action": "openLink", "url": "item:0"]))
    XCTAssertNil(CanvasAction(["action": "openLink", "url": "item:-1"]))

    // `painted` requires a non-negative integer `rev`.
    XCTAssertNil(CanvasAction(["action": "painted", "session": "s"]))
    XCTAssertNil(CanvasAction(["action": "painted", "session": "s", "rev": -1]))
    XCTAssertNil(CanvasAction(["action": "painted", "session": "s", "rev": "1"]))
    XCTAssertEqual(
      CanvasAction(["action": "painted", "session": "s", "rev": 0]),
      .painted(session: "s", rev: 0))

    // Security boundaries remain enforced.
    XCTAssertNil(CanvasAction(["action": "openPreview", "file": "../secret.html", "title": "x"]))
    XCTAssertNil(CanvasAction(["action": "openLink", "url": "javascript:alert(1)"]))
    XCTAssertNil(CanvasAction(["action": "openLink", "url": "data:text/html,hi"]))
    XCTAssertNil(CanvasAction(["action": "openLink", "url": "forcas://pair"]))
    XCTAssertNil(CanvasAction(["action": "openFile", "path": ""]))
  }

  func testPaintedRevisionGateRejectsStaleAndAllowsStreaming() async throws {
    _ = NSApplication.shared
    let screen = CanvasScreen()
    let bridge = CanvasBridge(screen: screen)
    let view = bridge.makeView()
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 640, height: 480), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer {
      bridge.dismantle(view)
      window.close()
    }

    let first = try item(
      "a1",
      ["kind": "message", "role": "assistant", "streaming": true, "blocks": [["type": "text", "text": "Hi"]]])
    let second = try item(
      "a1",
      [
        "kind": "message", "role": "assistant", "streaming": true,
        "blocks": [["type": "text", "text": "Hi there"]]
      ])
    func source(for items: [OrcaChatItem]) -> CanvasProjection.Source {
      let parts = items.flatMap(\.fragments)
      return .init(
        segments: ActivitySegment.segments(parts, working: true),
        rows: parts.map { ChatRow(item: $0) }, turn: .init(working: true),
        heads: [:], queue: .init([], transcript: true), queueActions: .init(), callbacks: .init())
    }

    // Start session and wait until the initial reset batch has been sent (`minimumPaintedRevision != nil`).
    bridge.show(
      .init(
        session: "stream-session", isLoaded: true, source: source(for: [first]),
        look: .init(), visuals: .init(), details: .init()))
    for _ in 0..<500 where bridge.minimumPaintedRevision == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    let resetRev = try XCTUnwrap(bridge.minimumPaintedRevision)
    let activeToken = bridge.token

    // Simulate a fresh session reset before painting completes, verifying stale/future revs are ignored
    // while any rev >= minimumPaintedRevision && <= current revision lifts the curtain even during streaming.
    bridge.show(
      .init(
        session: "stream-session-2", isLoaded: true, source: source(for: [first]),
        look: .init(), visuals: .init(), details: .init()))
    for _ in 0..<500 where bridge.minimumPaintedRevision == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    let secondResetRev = try XCTUnwrap(bridge.minimumPaintedRevision)
    XCTAssertGreaterThan(secondResetRev, resetRev)

    // Advance revision with a streaming update before painted arrives.
    bridge.show(
      .init(
        session: "stream-session-2", isLoaded: true, source: source(for: [second]),
        look: .init(), visuals: .init(), details: .init()))

    // Stale token or rev before secondResetRev must never reveal.
    if !bridge.isPainted {
      bridge.receive(.painted(session: activeToken, rev: resetRev))
      XCTAssertFalse(bridge.isPainted)
      bridge.receive(.painted(session: bridge.token, rev: secondResetRev - 1))
      XCTAssertFalse(bridge.isPainted)
      bridge.receive(.painted(session: bridge.token, rev: bridge.revision + 50))
      XCTAssertFalse(bridge.isPainted)
      // A rev matching the reset (even if newer streaming revisions exist) reveals cleanly.
      bridge.receive(.painted(session: bridge.token, rev: secondResetRev))
      XCTAssertTrue(bridge.isPainted)
    }
  }

  func testOwnerItemReplyParsingAndProjection() throws {
    let fenced = """
      ──── From: ORCA:ITEMS (orca:items) ────
      Subject: Your owner changed 2 items:
      Your owner changed 2 items:
      - item 12 "Ship fix": answered your question (event e1): <<<<
      Keep >>> literal inside answer
      >>>>
      - item 13 "Review PR": commented (event e2): <<<
      Looks good to merge
      >>>
      Your owner replied on the item, so it moved to In progress.
      """
    let parsed = OwnerItemReply.parse(text: fenced)
    XCTAssertEqual(
      parsed,
      [
        OwnerItemReply(number: 12, title: "Ship fix", text: "Keep >>> literal inside answer"),
        OwnerItemReply(number: 13, title: "Review PR", text: "Looks good to merge")
      ])

    // An owner can also comment without changing the status.
    let unresumed = """
      Your owner changed item 13 "Review PR":
      - item 13 "Review PR": commented: <<<
      Just a note
      >>>
      """
    XCTAssertEqual(OwnerItemReply.parse(text: unresumed).first?.text, "Just a note")

    // Explicit ownerSourced: false or non-orca:items address must be rejected.
    XCTAssertEqual(
      OwnerItemReply.parse(text: fenced, payload: #"{"ownerSourced":false}"#),
      [])
    XCTAssertEqual(OwnerItemReply.parse(text: fenced, fromAddress: "dispatch:d1"), [])

    // Unsplit second delivery must be rejected rather than dropping the second message.
    let unsplit = fenced + "\n──── From: Atlas (worker_done) ────\nDone"
    XCTAssertEqual(OwnerItemReply.parse(text: unsplit), [])

    // CanvasProjection converts raw ORCA:ITEMS user mail into structured `itemReply` user bubbles.
    let mailItem = try item(
      "r-mail",
      ["kind": "message", "role": "user", "blocks": [["type": "text", "text": .string(fenced)]]],
      seq: 1)
    let projection = CanvasProjection(
      .init(
        segments: ActivitySegment.segments([mailItem], working: false),
        rows: [ChatRow(item: mailItem)], turn: .init(working: false), heads: [:],
        queue: .init([], transcript: true), queueActions: .init(), callbacks: .init()))
    XCTAssertEqual(projection.rows.count, 2)
    XCTAssertEqual(projection.rows[0].id, "r-mail#reply0")
    XCTAssertEqual(projection.rows[0].kind, "user")
    XCTAssertEqual(projection.rows[0].fields["itemReply"]?["number"], 12)
    XCTAssertEqual(projection.rows[0].fields["text"], "Keep >>> literal inside answer")
    XCTAssertEqual(projection.rows[1].id, "r-mail")
    XCTAssertEqual(projection.rows[1].fields["itemReply"]?["number"], 13)
  }

  func testItemMailAttributionImagesAndFallback() throws {
    func project(_ body: String, owner: Bool, image: Bool = false, offsets: Bool = true) throws -> [CanvasRow]
    {
      let subject = "Update"
      let text = subject + "\n" + body
      var blocks: [JSONValue] = [["type": "text", "text": .string(text)]]
      if image { blocks.append(["type": "image-ref", "path": "example.png", "alt": "Example"]) }
      let content: JSONValue = [
        "subject": [0, 6], "body": [7, .int(Int64(text.utf16.count))]
      ]
      let mail = try item(
        "mail",
        [
          "kind": "message", "role": "user", "blocks": .array(blocks),
          "from": [
            "kind": "agent", "senders": [["name": "Items", "party": ["address": "orca:items"]]],
            "orchestration": [
              "message": "mail-notice", "mailbox": "orca_session_id:other",
              "messages": [
                [
                  "messageId": "m", "runId": "r", "from": "orca:items", "ownerSourced": .bool(owner),
                  "content": offsets ? content : .null
                ]
              ]
            ]
          ]
        ])
      let parts = mail.fragments
      return CanvasProjection(
        .init(
          segments: ActivitySegment.segments(parts, working: false), rows: parts.map { ChatRow(item: $0) },
          turn: .init(working: false), heads: [:], queue: .init([], transcript: true),
          queueActions: .init(), callbacks: .init())
      ).rows
    }

    let answer = """
      Alice changed item 3 "Test":
      - item 3 "Test": answered your question e5 (event e6):
      The question:
      <<<
      Where?
      >>>
      The answer:
      <<<
      Here 📷 [Image #1]
      >>>
        [Orca: they attached an image, sent with this message. If you can't see it, open with your image tool: [Image #1] "example.png"]
      - item 3 "Test": moved it to In progress (event e7)
      """
    let bubble = try XCTUnwrap(project(answer, owner: true, image: true).first)
    XCTAssertEqual(bubble.kind, "user")
    XCTAssertEqual(bubble.fields["text"], "Here 📷")
    XCTAssertEqual(bubble.fields["itemReply"]?["number"], 3)
    XCTAssertEqual(bubble.fields["images"]?.arrayValue?.count, 1)
    let mixed = answer + "\n- item 4 \"Next\": commented (event e9):\n<<<\nSecond\n>>>"
    let replies = try project(mixed, owner: true, image: true)
    XCTAssertEqual(replies.map { $0.fields["text"] }, ["Here 📷", "Second"])
    XCTAssertEqual(replies.first?.fields["images"]?.arrayValue?.count, 1)
    XCTAssertNil(replies.last?.fields["images"])
    let comment = """
      Your other chat changed item 3 "Test":
      - item 3 "Test": commented (event e8):
      <<<
      A comment
      >>>
      """
    let unknown = answer.replacingOccurrences(of: "The answer:", with: "New format:")
    for (mail, owner) in [(comment, false), (unknown, true), (answer + "\n" + unknown, true)] {
      let fallback = try XCTUnwrap(project(mail, owner: owner).first)
      XCTAssertEqual(fallback.kind, "report")
      XCTAssertEqual(fallback.fields["text"], .string(mail))
    }
    let other = answer.replacingOccurrences(of: "Alice", with: "Your owner")
    XCTAssertEqual(try project(other, owner: false, offsets: false).first?.kind, "report")
    let status = """
      Your owner changed item 3 "Test":
      - item 3 "Test": moved it to In progress (event e7)
      - item 3 "Test": canceled it (event e9)
      """
    XCTAssertTrue(try project(status, owner: true).isEmpty)
  }

  func testCardSemanticNamesAndStructuredEntriesAreEmitted() throws {
    let itemUpdate = try item(
      "u-note",
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "n9",
        "entries": [
          [
            "uid": "u9", "number": 42, "title": "Clean dead code", "status": "working",
            "event": "status", "note": "In progress"
          ]
        ]
      ],
      seq: 1)
    let failedAuto = try item(
      "a-fail",
      ["kind": "automation-run-not-started", "automation": ["name": "Nightly"], "error": "Busy"],
      seq: 2)
    let items = [itemUpdate, failedAuto]
    let projection = CanvasProjection(
      .init(
        segments: ActivitySegment.segments(items, working: false),
        rows: items.map { ChatRow(item: $0) }, turn: .init(working: false), heads: [:],
        queue: .init([], transcript: true), queueActions: .init(), callbacks: .init()))

    let noteRow = try XCTUnwrap(projection.rows.first { $0.id == "u-note" })
    XCTAssertEqual(noteRow.fields["name"], "bot-item-note")
    XCTAssertEqual(noteRow.fields["number"], 42)
    let entries = try XCTUnwrap(noteRow.fields["entries"]?.arrayValue)
    XCTAssertEqual(entries.count, 1)
    XCTAssertEqual(entries[0]["number"], 42)
    XCTAssertEqual(entries[0]["title"], "Clean dead code")
    XCTAssertEqual(entries[0]["status"], "In Progress")
    XCTAssertEqual(entries[0]["comment"], "In progress")

    let failRow = try XCTUnwrap(projection.rows.first { $0.id == "a-fail" })
    XCTAssertEqual(failRow.fields["name"], "automation-run-not-started")
  }

  func testSharedItemReceiptNamesThePersonWithoutForwardingAccountIdentity() throws {
    let note = try item(
      "task",
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "note",
        "entries": [
          [
            "uid": "u", "number": 1, "title": "Release", "status": "working",
            "event": "commented", "question": ["id": "e8", "text": "When?"]
          ]
        ]
      ])
    let state = try XCTUnwrap(
      BotItemQuestionState(reply: [
        "item": ["uid": "u", "number": 1, "title": "Release", "status": "working", "lastEventId": "e9"],
        "events": [
          [
            "id": "e9", "kind": "commented",
            "actor": [
              "kind": "owner",
              "person": ["accountId": "hidden-id", "name": "Casey"]
            ],
            "data": ["text": "Friday", "answers": "e8"]
          ]
        ]
      ]))
    var memory = CanvasProjection.Memory()
    memory.questions["u"] = .known(state)
    var callbacks = ChatCallbacks()
    callbacks.botQuestion = { _ in state }
    let projection = CanvasProjection(
      .init(
        segments: ActivitySegment.segments([note], working: false),
        rows: [ChatRow(item: note)], turn: .init(working: false), heads: [:],
        queue: .init([], transcript: true), queueActions: .init(), callbacks: callbacks), memory)
    let row = try XCTUnwrap(projection.rows.first)
    XCTAssertEqual(row.fields["strong"], "Answered by Casey")
    XCTAssertEqual(row.fields["lines"]?.arrayValue?.first?["reply"], "Friday")
    XCTAssertFalse(try formatJSON(row.json(now: 100)).contains("hidden-id"))
  }

  func testBotItemNoteFilteringDeduplicationAndItemMailSuppression() throws {
    // 1. Non-status/non-ask bot notes and non-bot notes are suppressed.
    let commentNote = try item(
      "n-comment",
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "w1",
        "entries": [
          [
            "uid": "u42", "number": 42, "title": "Fix dupes", "status": "working",
            "event": "commented", "text": "Investigating..."
          ]
        ]
      ],
      seq: 1)
    let editNote = try item(
      "n-edit",
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "w2",
        "entries": [
          ["uid": "u42", "number": 42, "title": "Fix dupes", "status": "working", "event": "edited"]
        ]
      ],
      seq: 2)
    let linkNote = try item(
      "n-link",
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "w3",
        "entries": [
          [
            "uid": "u42", "number": 42, "title": "Fix dupes", "status": "working",
            "event": "linked", "refs": ["pr:org/repo#17"]
          ]
        ]
      ],
      seq: 3)
    let ownerStatusNote = try item(
      "n-owner",
      [
        "kind": "bot-item-note", "by": "owner", "noteId": "w4",
        "entries": [
          ["uid": "u42", "number": 42, "title": "Fix dupes", "status": "done", "event": "status"]
        ]
      ],
      seq: 4)
    // 2. Multi-event single bot write (`edited` + `commented` + `status`) coalesces to 1 entry.
    let multiEventStatus = try item(
      "n-multi",
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "w5",
        "entries": [
          ["uid": "u42", "number": 42, "title": "Old title", "status": "planned", "event": "edited"],
          [
            "uid": "u42", "number": 42, "title": "Fix dupes", "status": "working",
            "event": "commented", "text": "Started fix"
          ],
          ["uid": "u42", "number": 42, "title": "Fix dupes", "status": "working", "event": "status"]
        ]
      ],
      seq: 5)
    // 3. Mixed ask note drops plain non-status comment entries on other items.
    let mixedAsk = try item(
      "n-ask",
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "w6",
        "entries": [
          [
            "uid": "u42", "number": 42, "title": "Fix dupes", "status": "needs_you",
            "event": "commented", "question": ["id": "e10", "text": "Option A or B?"]
          ],
          ["uid": "u42", "number": 42, "title": "Fix dupes", "status": "needs_you", "event": "status"],
          [
            "uid": "u43", "number": 43, "title": "Other item", "status": "working",
            "event": "commented", "text": "Side remark"
          ]
        ]
      ],
      seq: 6)

    // 4. Non-answer `orca:items` mail is suppressed, while owner answer `orca:items` mail renders `itemReply`.
    let nonAnswerText = """
      ──── From: ORCA:ITEMS (status) ────
      Subject: Your owner moved it to Done (item 42 "Fix dupes")
      Your owner changed item 42 "Fix dupes":
      - item 42 "Fix dupes": marked it Done (event e11)
      """
    let nonAnswerRange = (nonAnswerText as NSString).range(
      of: "Your owner moved it to Done (item 42 \"Fix dupes\")")
    let nonAnswerBodyRange = (nonAnswerText as NSString).range(
      of: "Your owner changed item 42 \"Fix dupes\":\n- item 42 \"Fix dupes\": marked it Done (event e11)")
    let nonAnswerItemMail = try item(
      "m-non-answer",
      [
        "kind": "message", "role": "user",
        "blocks": [["type": "text", "text": .string(nonAnswerText)]],
        "from": [
          "kind": "agent",
          "senders": [["name": "ORCA:ITEMS", "party": ["address": "orca:items"]]],
          "orchestration": [
            "message": "mail-notice", "mailbox": "orca_session_id:s1",
            "messages": [
              [
                "messageId": "msg_item_e11", "runId": "r1", "from": "orca:items", "ownerSourced": true,
                "content": [
                  "subject": [.int(Int64(nonAnswerRange.location)), .int(Int64(NSMaxRange(nonAnswerRange)))],
                  "body": [
                    .int(Int64(nonAnswerBodyRange.location)), .int(Int64(NSMaxRange(nonAnswerBodyRange)))
                  ]
                ]
              ]
            ]
          ]
        ]
      ],
      seq: 7)

    let answerText = """
      ──── From: ORCA:ITEMS (status) ────
      Subject: Your owner answered your question e10 (item 42 "Fix dupes")
      Your owner changed item 42 "Fix dupes":
      - item 42 "Fix dupes": answered your question e10 (event e12): <<<
      Option A
      >>>
      """
    let ansSubRange = (answerText as NSString).range(
      of: "Your owner answered your question e10 (item 42 \"Fix dupes\")")
    let ansBodyRange = (answerText as NSString).range(
      of:
        "Your owner changed item 42 \"Fix dupes\":\n- item 42 \"Fix dupes\": answered your question e10 (event e12): <<<\nOption A\n>>>"
    )
    let answerItemMail = try item(
      "m-answer",
      [
        "kind": "message", "role": "user",
        "blocks": [["type": "text", "text": .string(answerText)]],
        "from": [
          "kind": "agent",
          "senders": [["name": "ORCA:ITEMS", "party": ["address": "orca:items"]]],
          "orchestration": [
            "message": "mail-notice", "mailbox": "orca_session_id:s1",
            "messages": [
              [
                "messageId": "msg_item_e12", "runId": "r1", "from": "orca:items", "ownerSourced": true,
                "content": [
                  "subject": [.int(Int64(ansSubRange.location)), .int(Int64(NSMaxRange(ansSubRange)))],
                  "body": [.int(Int64(ansBodyRange.location)), .int(Int64(NSMaxRange(ansBodyRange)))]
                ]
              ]
            ]
          ]
        ]
      ],
      seq: 8)

    let items = [
      commentNote, editNote, linkNote, ownerStatusNote, multiEventStatus, mixedAsk,
      nonAnswerItemMail, answerItemMail
    ]
    let projection = CanvasProjection(
      .init(
        segments: ActivitySegment.segments(items, working: false),
        rows: items.map { ChatRow(item: $0) }, turn: .init(working: false), heads: [:],
        queue: .init([], transcript: true), queueActions: .init(), callbacks: .init()))

    XCTAssertEqual(projection.rows.map(\.id), ["n-multi", "n-ask#q0", "m-answer"])

    let multiRow = try XCTUnwrap(projection.rows.first { $0.id == "n-multi" })
    XCTAssertEqual(multiRow.fields["number"], 42)
    let entries = try XCTUnwrap(multiRow.fields["entries"]?.arrayValue)
    XCTAssertEqual(entries.count, 1)
    XCTAssertEqual(entries[0]["number"], 42)
    XCTAssertEqual(entries[0]["title"], "Fix dupes")
    XCTAssertEqual(entries[0]["status"], "In Progress")
    XCTAssertEqual(entries[0]["comment"], "Started fix")

    let content = ChatCardContent(try XCTUnwrap(multiEventStatus.card))
    XCTAssertEqual(content.lines.count, 1)

    let replyRow = try XCTUnwrap(projection.rows.first { $0.id == "m-answer" })
    XCTAssertEqual(replyRow.kind, "user")
    XCTAssertEqual(replyRow.fields["itemReply"]?["number"], 42)
    XCTAssertEqual(replyRow.fields["text"], "Option A")
  }
}
