import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

private actor PTYTransport: OrcaTerminalTransport {
  private var callback: (@Sendable (OrcaRpcStreamFrame) -> Void)?
  private var listIncarnation = "first"
  var writes: [TerminalFrame] = []
  var subscriptions = 0
  var detachments = 0
  var denied = false
  private var writable = true
  private(set) var cursors: [JSONValue] = []
  private(set) var credits: [[String: JSONValue]] = []
  private var acceptResume = false
  private var deferCommit = false

  func interrupt(resumable: Bool, deferCommit: Bool = false) {
    acceptResume = resumable
    self.deferCommit = deferCommit
    callback?(.init(id: "subscription-\(subscriptions)", ok: false, errorCode: "connection_closed"))
  }

  func end(_ verdict: String) {
    callback?(
      .init(
        id: "subscription-\(subscriptions)", ok: true,
        result: ["type": "end", "verdict": .string(verdict)]))
  }

  func commit() {
    callback?(
      .init(
        id: "subscription-\(subscriptions)", ok: true,
        terminal: .init(opcode: .snapshotEnd, streamID: 8)))
  }

  func output(_ text: String) {
    callback?(
      .init(
        id: "subscription-\(subscriptions)", ok: true,
        terminal: .init(opcode: .output, streamID: 8, payload: Data(text.utf8))))
  }

  func withdrawControl() { writable = false }

  func replaceProcess() { listIncarnation = "second" }
  func refuseListing() { denied = true }
  func setStateHandler(_ handler: @escaping @Sendable (OrcaRpcTransportState) -> Void) {}
  func connect() {}
  func disconnect(failureReason: String?) {}

  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) throws -> JSONValue {
    if method == "terminal.ackOutput" {
      credits.append(params ?? [:])
      return ["credited": true]
    }
    if method == "terminal.unsubscribe" {
      detachments += 1
      return ["ok": true]
    }
    if denied { throw OrcaRpcError.closed }
    let active: JSONValue = [
      "handle": "h", "worktreeId": "w", "executionHostId": "local", "ptyId": "p",
      "incarnationId": .string(listIncarnation), "title": "shell", "connected": true,
      "writable": .bool(writable)
    ]
    let unrelated: JSONValue = [
      "handle": "other", "worktreeId": "w", "executionHostId": "ssh:other", "ptyId": "x", "connected": true
    ]
    return ["terminals": [unrelated, active, active]]
  }

  func subscribe(
    method: String, params: [String: JSONValue]?,
    onFrame: @escaping @Sendable (OrcaRpcStreamFrame) -> Void
  ) throws -> String {
    guard method == "terminal.subscribe", params?["terminal"]?.stringValue == "h",
      params?["viewport"] == nil, params?["client"]?["type"]?.stringValue == "desktop"
    else { throw OrcaRpcError.invalidResponse }
    callback = onFrame
    subscriptions += 1
    let id = "subscription-\(subscriptions)"
    cursors.append(params?["resume"] ?? .null)
    let resumed = acceptResume && params?["resume"] != nil
    onFrame(
      .init(
        id: id, ok: true,
        result: [
          "type": "subscribed", "streamId": 8, "outputAck": true,
          "streamToken": .string("token-\(subscriptions)"), "resumed": .bool(resumed)
        ]))
    if resumed {
      output("+gap")
      return id
    }
    let size = try TerminalViewport(columns: 64, rows: 20).json.encodeToData()
    let history = deferCommit ? "replacement\u{1b}[c" : "shell"
    for packet in [
      TerminalFrame(opcode: .snapshotStart, streamID: 8, payload: size),
      .init(opcode: .snapshotChunk, streamID: 8, payload: Data(history.utf8)),
      .init(opcode: .output, streamID: 99, payload: Data("UNRELATED".utf8))
    ] {
      onFrame(.init(id: id, ok: true, terminal: packet))
    }
    if !deferCommit { commit() }
    return id
  }

  func cancelLocalStream(requestId: String) {}
  func sendTerminalFrame(_ frame: TerminalFrame, requestID: String) throws {
    guard requestID == "subscription-\(subscriptions)", frame.streamID == 8 else {
      throw OrcaRpcError.invalidResponse
    }
    writes.append(frame)
  }
}

@MainActor
final class TerminalSessionTests: XCTestCase {
  private let key = OrcaWorkspace.Key(host: "local", worktree: "w")

  private func until(_ condition: () async -> Bool) async throws {
    let limit = ContinuousClock.now + .seconds(2)
    while !(await condition()) {
      guard ContinuousClock.now < limit else { throw OrcaRpcError.timeout }
      try await Task.sleep(for: .milliseconds(15))
    }
  }

  func testRetryResumesAtTotalAppliedUTF16AndNeverReplaysUncertainInput() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let binding = Task { await session.bind(workspace: key, runtime: "A", client: client) }
    defer {
      binding.cancel()
      session.unbind()
    }
    try await until { !session.terminals.isEmpty }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { session.canControl }
    session.updateViewport(.init(columns: 64, rows: 20))
    session.setControl(true)
    session.type("once")
    await client.output("中文🦊")
    try await until { await client.credits.count == 1 }
    await client.output("!")
    try await until { session.screen?.visibleText.hasPrefix("shell中文🦊!") == true }
    let before = session.screen
    await client.interrupt(resumable: true)
    try await until { session.issue == .unavailable }
    XCTAssertEqual(session.screen, before)
    XCTAssertTrue(session.reconnecting)
    XCTAssertEqual(session.notice, .reconnecting)
    XCTAssertFalse(session.canControl)
    session.type("lost")
    try await until { session.controlling && session.screen?.visibleText.hasPrefix("shell中文🦊!+gap") == true }
    let credits = await client.credits
    XCTAssertEqual(credits.first, ["streamToken": "token-1", "units": 4])
    let cursors = await client.cursors
    XCTAssertEqual(cursors, [.null, ["streamToken": "token-1", "units": 5]])
    let writes = await client.writes
    XCTAssertEqual(writes.filter { $0.opcode == .input }.map(\.payload), [Data("once".utf8)])
    await client.interrupt(resumable: false, deferCommit: true)
    try await until { session.syncingSnapshot }
    XCTAssertEqual(session.notice, .syncing)
    let latest = await client.cursors.last
    XCTAssertEqual(latest, ["streamToken": "token-2", "units": 4])
    XCTAssertFalse(session.canControl)
    XCTAssertTrue(session.screen?.visibleText.hasPrefix("shell中文🦊!+gap") == true)
    await client.commit()
    try await until { session.controlling && session.screen?.visibleText.hasPrefix("replacement") == true }
    XCTAssertFalse(session.syncingSnapshot)
    XCTAssertNil(session.notice)
    try await until { await client.writes.count >= 7 }
    let latestWrites = await client.writes
    XCTAssertEqual(latestWrites.filter { $0.opcode == .input }.count, 1)
  }

  func testUnverifiableRetriesButExitAndProcessReplacementAreTerminal() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let binding = Task { await session.bind(workspace: key, runtime: "A", client: client) }
    defer {
      binding.cancel()
      session.unbind()
    }
    try await until { !session.terminals.isEmpty }
    let chosen = try XCTUnwrap(session.terminals.first)
    session.select(chosen)
    try await until { session.canControl }
    await client.end("unverifiable")
    try await until { await client.subscriptions == 2 }
    try await until { session.canControl }
    try await until { session.screen != nil }
    let last = session.screen
    await client.end("exited")
    try await until { session.issue == .ended }
    XCTAssertNil(session.screen)
    XCTAssertEqual(session.finalFrame, last)
    XCTAssertEqual(session.notice, .exited)
    XCTAssertFalse(session.canControl)
    try await Task.sleep(for: .milliseconds(410))
    let count = await client.subscriptions
    XCTAssertEqual(count, 2)
    session.select(chosen)
    try await until { session.canControl }
    await client.replaceProcess()
    await client.interrupt(resumable: true)
    try await until { session.issue == .mismatch }
    let final = await client.subscriptions
    XCTAssertEqual(final, 3)
    XCTAssertNil(session.finalFrame)
    XCTAssertNil(session.screen)
    XCTAssertEqual(session.notice, .changed)
    XCTAssertFalse(session.canControl)
  }

  func testAnEndedTerminalChangesItsColoursToo() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let binding = Task { await session.bind(workspace: key, runtime: "A", client: client) }
    defer {
      binding.cancel()
      session.unbind()
    }
    XCTAssertEqual(session.background.tint, TerminalPalette.dark.background)
    session.use(.light)
    XCTAssertEqual(session.background.tint, TerminalPalette.light.background, "before the first frame")
    session.use(.dark)
    try await until { !session.terminals.isEmpty }
    session.select(try XCTUnwrap(session.terminals.first))
    XCTAssertEqual(session.notice, .connecting)
    try await until { session.canControl }
    XCTAssertNil(session.notice)
    await client.end("exited")
    try await until { session.issue == .ended }
    let text = session.finalFrame?.visibleText
    session.use(.light)
    // What is behind the text only changes together with the text.
    XCTAssertEqual(session.background.tint, TerminalPalette.dark.background)
    try await until { session.background.tint == TerminalPalette.light.background }
    XCTAssertEqual(session.finalFrame?.visibleText, text)
    XCTAssertEqual(session.finalFrame?.foreground.tint, TerminalPalette.light.foreground)
    XCTAssertNil(session.screen)
    XCTAssertEqual(session.notice, .exited)
  }

  /// Without a frame there is nothing to show, so the person can try again at once.
  func testAFirstConnectionThatFailsOffersToReconnect() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let binding = Task { await session.bind(workspace: key, runtime: "A", client: client) }
    defer {
      binding.cancel()
      session.unbind()
    }
    try await until { !session.terminals.isEmpty }
    let chosen = try XCTUnwrap(session.terminals.first)
    await client.refuseListing()
    session.select(chosen)
    try await until { session.issue == .unavailable }
    XCTAssertTrue(session.reconnecting)
    XCTAssertEqual(session.notice, .lost)
  }

  func testAReadOnlyTerminalSaysWhetherItsOutputGoesOn() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let binding = Task { await session.bind(workspace: key, runtime: "A", client: client) }
    defer {
      binding.cancel()
      session.unbind()
    }
    try await until { !session.terminals.isEmpty }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { session.canControl }
    session.updateViewport(.init(columns: 64, rows: 20))
    session.setControl(true)
    await client.withdrawControl()
    await session.refresh()
    XCTAssertEqual(session.issue, .readOnly)
    XCTAssertEqual(session.notice, .readOnly(isLive: false))
    let chosen = try XCTUnwrap(session.terminals.first)
    session.select(chosen)
    try await until { session.screen != nil && !session.isConnecting }
    XCTAssertEqual(session.notice, .readOnly(isLive: true))
    XCTAssertEqual(session.notice?.reason, "Live output")
  }

  func testSocketRebindUsesOnlyMatchingRuntimeAndIncarnation() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let first = Task { await session.bind(workspace: key, runtime: "A", client: client) }
    try await until { !session.terminals.isEmpty }
    let chosen = try XCTUnwrap(session.terminals.first)
    session.select(chosen)
    try await until { session.canControl }
    await client.output("PS")
    try await until { session.screen?.visibleText.hasPrefix("shellPS") == true }
    first.cancel()
    await first.value
    let replacement = PTYTransport()
    let second = Task {
      await session.bind(workspace: key, runtime: "A", client: replacement, target: chosen)
    }
    try await until { session.canControl }
    let same = await replacement.cursors
    XCTAssertEqual(same, [["streamToken": "token-1", "units": 2]])
    second.cancel()
    await second.value
    let third = Task { await session.bind(workspace: key, runtime: "B", client: replacement, target: chosen) }
    defer {
      third.cancel()
      session.unbind()
    }
    try await until { session.canControl }
    let other = await replacement.cursors
    XCTAssertEqual(other.last, .null)
  }

  func testSnapshotRestoresKittyFlagsBeforeThePendingEscapeTail() async throws {
    let decoder = TerminalDecoder(stream: 42)
    let meta: JSONValue = [
      "cols": 80, "rows": 24, "kittyKeyboardFlags": 31, "pendingEscapeTailAnsi": "\u{1b}["
    ]
    _ = try await decoder.consume(.init(opcode: .snapshotStart, streamID: 42, payload: meta.encodeToData()))
    _ = try await decoder.consume(.init(opcode: .snapshotEnd, streamID: 42))
    let first = try await decoder.consume(.init(opcode: .output, streamID: 42, payload: Data("6n".utf8)))
    XCTAssertEqual(first.replies, Data("\u{1b}[1;1R".utf8))
    let encoded = await decoder.encode(.key(.init(.enter, action: .release)))
    XCTAssertEqual(encoded, [Data("\u{1b}[13;1:3u".utf8)])
  }

  func testPartialAndInterruptedSnapshotsNeverYieldResumeTokens() async throws {
    let decoder = TerminalDecoder(stream: 7, token: "one")
    let size = try TerminalViewport(columns: 64, rows: 20).json.encodeToData()
    _ = try await decoder.consume(.init(opcode: .snapshotStart, streamID: 7, payload: size))
    let partial = await decoder.takeResume()
    XCTAssertNil(partial)
    _ = try await decoder.consume(.init(opcode: .snapshotEnd, streamID: 7))
    _ = try await decoder.resume(stream: 8, token: "two", size: nil)
    _ = try await decoder.consume(.init(opcode: .output, streamID: 8, payload: Data([0xf0, 0x9f])))
    let scalar = await decoder.takeResume()
    XCTAssertNil(scalar)
    _ = try await decoder.consume(.init(opcode: .output, streamID: 8, payload: Data([0xa6, 0x8a])))
    _ = try await decoder.resume(stream: 9, token: "three", size: nil)
    let offered = await decoder.takeResume()
    let spent = await decoder.takeResume()
    XCTAssertEqual(offered, ["streamToken": "three", "units": 0])
    XCTAssertNil(spent)
  }

  func testGhosttyOnlyAnswersLiveQueriesIncludingSplitWritesAndReplacementSnapshots() async throws {
    let decoder = TerminalDecoder(stream: 7)
    func feed(_ opcode: TerminalFrame.Opcode, _ bytes: String = "") async throws -> String {
      let result = try await decoder.consume(.init(opcode: opcode, streamID: 7, payload: Data(bytes.utf8)))
      return String(decoding: result.replies, as: UTF8.self)
    }
    let queries = "\u{1b}[c\u{1b}[>c\u{1b}[6n\u{1b}]10;?\u{7}\u{1b}]11;?\u{7}"
    for _ in 0..<2 {
      let meta: JSONValue = ["cols": 80, "rows": 24, "pendingEscapeTailAnsi": .string(queries)]
      let start = try await feed(.snapshotStart, meta.encodeToString())
      let chunk = try await feed(.snapshotChunk, "hello" + queries)
      let end = try await feed(.snapshotEnd)
      XCTAssertEqual(start + chunk + end, "")
      let text = try await feed(.output, "!")
      XCTAssertEqual(text, "")
      let replies = try await feed(.output, queries)
      XCTAssertTrue(replies.hasPrefix("\u{1b}[?62;22c\u{1b}[>1;0;0c\u{1b}[1;7R"))
      XCTAssertTrue(replies.contains("\u{1b}]10;rgb:f5f5/f7f7/fafa"))
      XCTAssertTrue(replies.contains("\u{1b}]11;rgb:0707/0808/0b0b"))
      let prefix = try await feed(.output, "\u{1b}[")
      let suffix = try await feed(.output, "6n")
      XCTAssertEqual(prefix, "")
      XCTAssertEqual(suffix, "\u{1b}[1;7R")
      let size = try await feed(.output, "\u{1b}[18t")
      XCTAssertEqual(size, "\u{1b}[8;24;80t")
    }
  }

  func testSplitColorBatchFromOrcaRestoresOnlyTheEarlyTerminatorAndCreditsWireUnits() async throws {
    let decoder = TerminalDecoder(stream: 4, token: "cursor")
    let size = try TerminalViewport(columns: 84, rows: 24).json.encodeToData()
    _ = try await decoder.consume(.init(opcode: .snapshotStart, streamID: 4, payload: size))
    _ = try await decoder.consume(.init(opcode: .snapshotEnd, streamID: 4))
    func feed(_ text: String, _ seq: UInt64) async throws -> String {
      let result = try await decoder.consume(
        .init(opcode: .output, streamID: 4, sequence: seq, payload: Data(text.utf8)))
      XCTAssertEqual(result.credit, text.utf16.count)
      return String(decoding: result.replies, as: UTF8.self)
    }
    // Recorded on a disposable Orca PTY. The owner consumed OSC 10 (seven units),
    // released the final BEL first, then released the six-byte OSC 11 prefix.
    let initial = try await feed("\u{1b}[>c\u{1b}[6n", 7431)
    XCTAssertTrue(initial.hasSuffix("\u{1b}[1;1R"))
    let bell = try await feed("\u{7}", 7439)
    XCTAssertTrue(bell.isEmpty)
    let response = try await feed("\u{1b}]11;?", 7445)
    XCTAssertTrue(response.hasPrefix("\u{1b}]11;rgb:0707/0808/0b0b"))
    let receipt = try await feed("receipt\r\n", 7454)
    XCTAssertTrue(receipt.isEmpty)
    let screen = try await decoder.screen()
    XCTAssertTrue(screen?.visibleText.hasPrefix("receipt") == true)
    let offered = await decoder.takeResume()
    XCTAssertEqual(offered, ["streamToken": "cursor", "units": 24])

    // An ordinary bell followed by an incomplete OSC must never produce a speculative reply.
    _ = try await feed("\u{1b}[6n", 7458)
    _ = try await feed("\u{7}", 7459)
    let prefix = try await feed("\u{1b}]11;?", 7465)
    XCTAssertTrue(prefix.isEmpty)
    let finished = try await feed("\u{7}", 7466)
    XCTAssertTrue(finished.hasPrefix("\u{1b}]11;rgb:"))
  }

  func testStandaloneColorPairDoesNotSpillItsReplyIntoTheNextBracketedPaste() async throws {
    let decoder = TerminalDecoder(stream: 4)
    let size = try TerminalViewport(columns: 84, rows: 24).json.encodeToData()
    _ = try await decoder.consume(.init(opcode: .snapshotStart, streamID: 4, payload: size))
    _ = try await decoder.consume(.init(opcode: .snapshotEnd, streamID: 4))
    func output(_ text: String, _ seq: UInt64) async throws -> String {
      let frame = TerminalFrame(opcode: .output, streamID: 4, sequence: seq, payload: Data(text.utf8))
      return try await String(decoding: decoder.consume(frame).replies, as: UTF8.self)
    }
    // The private PTY consumed both a standalone OSC 11 and the first of a pair.
    // No CPR precedes this pair. The next ESC must not elicit a late reply.
    _ = try await output("ready", 15260)
    _ = try await output("\u{7}", 15275)
    let reply = try await output("\u{1b}]11;?", 15281)
    XCTAssertTrue(reply.hasPrefix("\u{1b}]11;rgb:"))
    let late = try await output("\u{1b}[?2004h\r\nPASTE_READY\r\n", 15304)
    XCTAssertTrue(late.isEmpty)
    let screen = try await decoder.screen()
    XCTAssertTrue(screen?.bracketedPaste == true)
    XCTAssertTrue(screen?.visibleText.contains("PASTE_READY") == true)

    // A single explicitly stripped mux span is sufficient, even before any text arrives.
    _ = try await decoder.consume(.init(opcode: .snapshotStart, streamID: 4, payload: size))
    _ = try await decoder.consume(.init(opcode: .snapshotEnd, streamID: 4))
    let stripped: JSONValue = ["data": "", "rawLength": 7, "transformed": true]
    _ = try await decoder.consume(
      .init(opcode: .outputSpan, streamID: 4, sequence: 200, payload: stripped.encodeToData()))
    _ = try await output("\u{7}", 201)
    let foreground = try await output("\u{1b}]10;?", 207)
    XCTAssertTrue(foreground.hasPrefix("\u{1b}]10;rgb:"))
  }

  func testPendingQueryByteNeverCrossesASnapshotOrAResumeBoundary() async throws {
    let decoder = TerminalDecoder(stream: 8, token: "old")
    let size = try TerminalViewport(columns: 84, rows: 24).json.encodeToData()
    func snapshot() async throws {
      _ = try await decoder.consume(.init(opcode: .snapshotStart, streamID: 8, payload: size))
      _ = try await decoder.consume(.init(opcode: .snapshotEnd, streamID: 8))
    }
    func output(_ text: String, _ seq: UInt64) async throws -> Data {
      try await decoder.consume(
        .init(opcode: .output, streamID: 8, sequence: seq, payload: Data(text.utf8))
      ).replies
    }
    try await snapshot()
    _ = try await output("\u{1b}[6n", 100)
    let stripped: JSONValue = ["data": "", "rawLength": 7, "transformed": true]
    _ = try await decoder.consume(
      .init(opcode: .outputSpan, streamID: 8, sequence: 107, payload: stripped.encodeToData()))
    _ = try await output("\u{7}", 108)
    let offer = await decoder.takeResume()
    XCTAssertNil(offer)
    try await snapshot()
    let incomplete = try await output("\u{1b}]11;?", 114)
    XCTAssertTrue(incomplete.isEmpty)
    let live = try await output("\u{7}", 115)
    XCTAssertFalse(live.isEmpty)
    _ = try await output("\u{1b}[6n", 119)
    _ = try await output("\u{7}", 127)
    let plain = try await output("ordinary", 135)
    XCTAssertTrue(plain.isEmpty)
    let screen = try await decoder.screen()
    XCTAssertTrue(screen?.visibleText.hasPrefix("ordinary") == true)
  }

  func testQueryRepliesUseOrderedInputOnlyOnLiveWritableAttachment() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let task = Task { await session.bind(workspace: key, runtime: "test", client: client) }
    defer {
      task.cancel()
      session.unbind()
    }
    try await until { session.terminals.count == 1 }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { session.canControl }
    session.updateViewport(.init(columns: 64, rows: 20))
    session.setControl(true)
    await client.output("\u{1b}[c")
    try await until { await client.writes.count >= 3 }
    let sent = await client.writes
    XCTAssertEqual(sent.map(\.opcode), [.claimViewport, .resize, .input])
    XCTAssertEqual(sent.last?.payload, Data("\u{1b}[?62;22c".utf8))
    await client.withdrawControl()
    await session.refresh()
    await client.output("\u{1b}[c")
    try await Task.sleep(for: .milliseconds(30))
    let afterWithdrawal = await client.writes
    XCTAssertEqual(afterWithdrawal, sent)
  }

  func testClearFromAlternateScreenDropsHistoryWithoutResettingTUIModes() async throws {
    let decoder = TerminalDecoder(stream: 7, token: "original")
    let size = try TerminalViewport(columns: 64, rows: 20).json.encodeToData()
    _ = try await decoder.consume(.init(opcode: .snapshotStart, streamID: 7, payload: size))
    _ = try await decoder.consume(.init(opcode: .snapshotEnd, streamID: 7))
    func output(_ bytes: String) async throws {
      _ = try await decoder.consume(.init(opcode: .output, streamID: 7, payload: Data(bytes.utf8)))
    }
    try await output(String(repeating: "old\r\n", count: 80) + "\u{1b}[?1049h\u{1b}[?1002h\u{1b}[>31uTUI")
    let cleared = try await decoder.clearScrollback()
    let alternate = try XCTUnwrap(cleared)
    XCTAssertTrue(alternate.alternate)
    XCTAssertEqual(alternate.mouseMode, 1002)
    XCTAssertEqual(alternate.kittyKeyboardFlags, 31)
    XCTAssertTrue(alternate.visibleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    try await output("\u{1b}[?1049l")
    let restored = try await decoder.screen()
    let primary = try XCTUnwrap(restored)
    XCTAssertFalse(primary.alternate)
    XCTAssertEqual(primary.totalRows, primary.viewport.rows)
    let resume = await decoder.takeResume()
    XCTAssertNil(resume)
    try await output(String(repeating: "new\r\n", count: 30))
    let fresh = try await decoder.screen()
    XCTAssertGreaterThan(fresh?.totalRows ?? 0, primary.viewport.rows)
  }

  func testClearScrollbackAffectsOnlyLocalScreenAndFollowsLiveOutput() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let observing = Task { await session.bind(workspace: key, runtime: "A", client: client) }
    defer {
      observing.cancel()
      session.unbind()
    }
    try await until { !session.terminals.isEmpty }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { session.screen != nil }
    await client.output(String(repeating: "\r\nold", count: 50))
    try await until { (session.screen?.totalRows ?? 0) > 20 }
    session.scroll(to: 0)
    try await until { session.screen?.atBottom == false }
    let result = await session.clearScrollback()
    XCTAssertEqual(result, .local)
    let cleared = try XCTUnwrap(session.screen)
    XCTAssertTrue(cleared.visibleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    XCTAssertEqual(cleared.totalRows, cleared.viewport.rows)
    XCTAssertTrue(cleared.atBottom)
    await client.output("new output")
    try await until { session.screen?.visibleText.hasPrefix("new output") == true }
    let sent = await client.writes
    let attached = await client.subscriptions
    let detached = await client.detachments
    XCTAssertTrue(sent.isEmpty)
    XCTAssertEqual(attached, 1)
    XCTAssertEqual(detached, 0)
  }

  func testSelectionIsPassiveAndRebindingCannotLeakInputOrSize() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let observing = Task { await session.bind(workspace: key, runtime: "A", client: client) }
    defer {
      observing.cancel()
      session.unbind()
    }
    try await until { session.terminals.count == 1 }
    let terminal = try XCTUnwrap(session.terminals.first)
    XCTAssertNil(session.selection)
    session.setControl(true)
    session.updateViewport(.init(columns: 72, rows: 19))
    session.select(terminal)
    session.select(terminal)
    try await until { session.screen != nil }
    session.type("ignore")
    XCTAssertTrue(session.screen?.visibleText.hasPrefix("shell") == true)
    XCTAssertFalse(session.screen?.visibleText.contains("UNRELATED") == true)
    let before = await client.writes
    XCTAssertTrue(before.isEmpty)
    let subscriptions = await client.subscriptions
    XCTAssertEqual(subscriptions, 1)
    session.setControl(true)
    session.type("x")
    try await until { await client.writes.count == 3 }
    let first = await client.writes
    XCTAssertEqual(first.map(\.opcode), [.claimViewport, .resize, .input])
    XCTAssertEqual(first.last?.payload, Data("x".utf8))
    for width in 73...100 { session.updateViewport(.init(columns: width, rows: 22)) }
    try await until { await client.writes.count >= 5 }
    let resized = await client.writes
    XCTAssertEqual(resized.count, 5)
    let last = try XCTUnwrap(resized.last)
    XCTAssertEqual(try JSONValue.decode(from: last.payload)["cols"]?.intValue, 100)
    session.updateViewport(.init(columns: 112, rows: 25))
    session.setControl(false)
    try await until { session.screen != nil && !session.controlling }
    session.type("blocked")
    let rebinding = Task { await session.bind(workspace: key, runtime: "B", client: client) }
    defer { rebinding.cancel() }
    try await until { session.selection == nil && session.terminals.count == 1 }
    try await Task.sleep(for: .milliseconds(160))
    let final = await client.writes
    XCTAssertEqual(final.count, 5)
    XCTAssertNil(session.selection)
    XCTAssertFalse(session.controlling)
    rebinding.cancel()
    await rebinding.value
    XCTAssertTrue(session.terminals.isEmpty)
    try await until { await client.detachments == 2 }
  }

  func testLostWritePermissionBetweenListAndSelectionNeverSendsInputOrResize() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let observing = Task { await session.bind(workspace: key, runtime: "A", client: client) }
    defer {
      observing.cancel()
      session.unbind()
    }
    try await until { session.terminals.first?.writable == true }
    let stale = try XCTUnwrap(session.terminals.first)
    await client.withdrawControl()
    session.updateViewport(.init(columns: 75, rows: 21))
    session.select(stale)
    try await until { session.screen != nil }
    XCTAssertFalse(session.canControl)
    session.setControl(true)
    session.type("ignore")
    try await Task.sleep(for: .milliseconds(50))
    let writes = await client.writes
    XCTAssertTrue(writes.isEmpty)
    XCTAssertFalse(session.controlling)
  }

  func testContinuousResizePreviewsWithoutHostEchoAndLimitsNetworkTraffic() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let observing = Task { await session.bind(workspace: key, runtime: "local", client: client) }
    defer {
      observing.cancel()
      session.unbind()
    }
    try await until { !session.terminals.isEmpty }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { session.canControl }
    session.updateViewport(.init(columns: 64, rows: 20))
    session.setControl(true)
    for width in 65...83 {
      session.updateViewport(.init(columns: width, rows: 21), cellSize: .init(width: 13, height: 32))
      try await Task.sleep(for: .milliseconds(7))
    }
    let during = await client.writes.filter { $0.opcode == .resize }
    XCTAssertGreaterThan(during.count, 1)
    XCTAssertLessThan(during.count, 19)
    let final = TerminalViewport(columns: 83, rows: 21)
    try await until { session.screen?.viewport == final }
    try await until {
      guard let last = await client.writes.last, last.opcode == .resize else { return false }
      return (try? JSONValue.decode(from: last.payload)) == final.json
    }
    let beforeScale = await client.writes.count
    session.updateViewport(final, cellSize: .init(width: 7, height: 16))
    try await Task.sleep(for: .milliseconds(55))
    let afterScale = await client.writes.count
    XCTAssertEqual(beforeScale, afterScale)
    await client.output("\u{1b}[16t")
    try await until { await client.writes.last?.payload == Data("\u{1b}[6;16;7t".utf8) }
  }

  func testSynchronizedOutputHoldsPartialPaintThenReleasesWithoutFurtherTraffic() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let observing = Task { await session.bind(workspace: key, runtime: "local", client: client) }
    defer {
      observing.cancel()
      session.unbind()
    }
    try await until { !session.terminals.isEmpty }
    session.select(try XCTUnwrap(session.terminals.first))
    try await until { session.canControl }
    session.updateViewport(.init(columns: 64, rows: 20))
    session.setControl(true)
    session.type("x")
    await client.output("\u{1b}[?2026hpartial")
    try await Task.sleep(for: .milliseconds(40))
    XCTAssertFalse(session.screen?.visibleText.contains("partial") == true)
    await client.output("-done\u{1b}[?2026l")
    try await until { session.screen?.visibleText.contains("partial-done") == true }
    await client.output("\u{1b}[?2026hforgotten")
    try await until { session.screen?.visibleText.contains("forgotten") == true }
    session.unbind()
    await client.output("late")
    try await Task.sleep(for: .milliseconds(35))
    XCTAssertNil(session.screen)
  }

  func testProcessReuseRejectedBeforeSubscribeAndPermissionLossClearsListing() async throws {
    let session = TerminalSession()
    let client = PTYTransport()
    let observing = Task { await session.bind(workspace: key, runtime: "A", client: client) }
    defer {
      observing.cancel()
      session.unbind()
    }
    try await until { session.terminals.count == 1 }
    let stale = try XCTUnwrap(session.terminals.first)
    await client.replaceProcess()
    session.select(stale)
    try await until { session.issue != nil }
    XCTAssertEqual(session.issue, .mismatch)
    XCTAssertFalse(session.canControl)
    let count = await client.subscriptions
    XCTAssertEqual(count, 0)
    await client.refuseListing()
    await session.refresh()
    XCTAssertNotNil(session.listError)
    XCTAssertTrue(session.terminals.isEmpty)
    XCTAssertNil(session.screen)
  }

  func testSnapshotCommitIsAtomicAndCreditsFollowUTF16AcrossByteSplits() async throws {
    let decoder = TerminalDecoder(stream: 4)
    let size = try JSONValue.object(["cols": 72, "rows": 18, "pendingEscapeTailAnsi": "\u{1b}[3"])
      .encodeToData()
    func put(_ opcode: TerminalFrame.Opcode, _ bytes: Data = Data()) async throws -> TerminalDecoder.Output {
      try await decoder.consume(.init(opcode: opcode, streamID: 4, payload: bytes))
    }
    _ = try await put(.snapshotStart, size)
    _ = try await put(.snapshotChunk, Data("old".utf8))
    let notReady = try await decoder.screen()
    XCTAssertNil(notReady)
    _ = try await put(.snapshotEnd)
    _ = try await put(.output, Data("2m".utf8))
    var units = 0
    for byte in "中文🦊".utf8 {
      units += try await put(.output, Data([byte])).credit
    }
    XCTAssertEqual(units, 4)
    let previous = try await decoder.screen()
    XCTAssertTrue(previous?.visibleText.hasPrefix("old中文🦊") == true)
    let fresh = try TerminalViewport(columns: 80, rows: 20).json.encodeToData()
    _ = try await put(.snapshotStart, fresh)
    _ = try await put(.snapshotChunk, Data("new".utf8))
    let before = try await decoder.screen()
    XCTAssertEqual(before, previous)
    _ = try await put(.snapshotEnd)
    let after = try await decoder.screen()
    XCTAssertTrue(after?.visibleText.hasPrefix("new") == true)
    XCTAssertFalse(after?.visibleText.contains("old") == true)
    _ = try await put(.resized, size)
    let resized = try await decoder.screen()
    XCTAssertEqual(resized?.viewport, .init(columns: 72, rows: 18))
    let ignored = try await decoder.consume(.init(opcode: .output, streamID: 19, payload: Data("other".utf8)))
    XCTAssertFalse(ignored.changed)
    do {
      _ = try await put(.snapshotChunk, Data([1]))
      XCTFail("A chunk outside a snapshot must not mutate the grid")
    } catch let error as OrcaRpcError {
      XCTAssertEqual(error, .invalidResponse)
    }
  }
}
