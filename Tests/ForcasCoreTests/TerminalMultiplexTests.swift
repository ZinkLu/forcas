import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

private actor MultiplexSocket: OrcaTerminalMultiplexTransport {
  enum Support { case full, noPause, legacy, denied }
  private let support: Support
  private var receiver: (@Sendable (OrcaRpcStreamFrame) -> Void)?
  private var request = ""
  private(set) var opens: [String] = []
  private(set) var writes: [TerminalFrame] = []
  private(set) var subscriptions: [JSONValue] = []
  private(set) var active: [String: UInt32] = [:]
  private(set) var cancelled: [String] = []

  init(_ support: Support = .full) { self.support = support }

  func setStateHandler(_ handler: @escaping @Sendable (OrcaRpcTransportState) -> Void) {}
  func connect() {}
  func disconnect(failureReason: String?) {
    receiver?(.init(id: request, ok: false, errorCode: "connection_closed"))
  }

  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) throws -> JSONValue {
    if method == "terminal.unsubscribe" { return ["ok": true] }
    guard method == "terminal.list" else { throw OrcaRpcError.invalidResponse }
    let rows: [JSONValue] = ["a", "b", "c", "d"].map { handle in
      [
        "handle": .string(handle), "worktreeId": "w", "executionHostId": "local",
        "ptyId": .string("pty-" + handle), "incarnationId": "first", "title": "shell",
        "connected": true, "writable": true
      ]
    }
    return ["terminals": .array(rows)]
  }

  func subscribe(
    method: String, params: [String: JSONValue]?,
    onFrame: @escaping @Sendable (OrcaRpcStreamFrame) -> Void
  ) throws -> String {
    opens.append(method)
    request = "rpc-\(opens.count)"
    receiver = onFrame
    switch method {
    case "terminal.multiplex":
      guard params?.isEmpty == true else { throw OrcaRpcError.invalidResponse }
      switch support {
      case .legacy: onFrame(.init(id: request, ok: false, errorCode: "method_not_found"))
      case .denied: onFrame(.init(id: request, ok: false, errorCode: "permission_denied"))
      default: result(["type": "ready"])
      }
    case "terminal.subscribe":
      try start(terminal: params?["terminal"]?.stringValue ?? "", stream: 17)
    default: throw OrcaRpcError.invalidResponse
    }
    return request
  }

  private func start(terminal: String, stream: UInt32) throws {
    active[terminal] = stream
    let caps: JSONValue = support == .full ? ["outputPause": 1, "outputPauseDropNotice": 1] : [:]
    result([
      "type": "subscribed", "streamId": .int(Int64(stream)), "terminal": .string(terminal),
      "capabilities": caps
    ])
    let size: JSONValue = ["cols": 64, "rows": 20, "cwd": .string("/" + terminal), "lastTitle": "shell"]
    packet(.snapshotStart, stream, try size.encodeToData())
    packet(.snapshotChunk, stream, Data("shell-\(terminal)\u{1b}[c\u{1b}[6n\u{1b}]11;?\u{7}".utf8))
    packet(.snapshotEnd, stream)
  }

  func result(_ value: JSONValue) { receiver?(.init(id: request, ok: true, result: value)) }

  func packet(_ opcode: TerminalFrame.Opcode, _ id: UInt32, _ data: Data = Data()) {
    receiver?(.init(id: request, ok: true, terminal: .init(opcode: opcode, streamID: id, payload: data)))
  }

  func cancelLocalStream(requestId: String) { cancelled.append(requestId) }

  func sendTerminalFrame(_ frame: TerminalFrame, requestID: String) throws {
    guard requestID == request else { throw OrcaRpcError.invalidResponse }
    writes.append(frame)
    if frame.opcode == .subscribe {
      let spec = try JSONValue.decode(from: frame.payload)
      guard frame.streamID == 0, let number = spec["streamId"]?.intValue,
        let stream = UInt32(exactly: number), let terminal = spec["terminal"]?.stringValue
      else { throw OrcaRpcError.invalidResponse }
      subscriptions.append(spec)
      try start(terminal: terminal, stream: stream)
    }
    if frame.opcode == .unsubscribe { active = active.filter { $0.value != frame.streamID } }
  }

  func sent(_ opcode: TerminalFrame.Opcode) -> [TerminalFrame] { writes.filter { $0.opcode == opcode } }
}

@MainActor
final class TerminalMultiplexTests: XCTestCase {
  private let key = OrcaWorkspace.Key(host: "local", worktree: "w")

  private func until(_ ready: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !(await ready()) {
      guard ContinuousClock.now < deadline else { throw OrcaRpcError.timeout }
      try await Task.sleep(for: .milliseconds(8))
    }
  }

  private func select(_ handle: String, in session: TerminalSession) async throws {
    try await until { session.terminals.count == 4 }
    session.select(try XCTUnwrap(session.terminals.first { $0.id == handle }))
    try await until { session.canControl && session.selection?.id == handle }
    session.updateViewport(.init(columns: 64, rows: 20))
    session.setControl(true)
  }

  func testLiveOutputSpansAckWireBytesAndTagOnlySyntheticQueryReplies() async throws {
    let session = TerminalSession()
    let socket = MultiplexSocket()
    let binding = Task { await session.bind(workspace: key, runtime: "local", client: socket) }
    defer {
      binding.cancel()
      session.unbind()
    }
    try await select("a", in: session)
    let specs = await socket.subscriptions
    let spec = try XCTUnwrap(specs.first)
    XCTAssertEqual(spec["capabilities"]?["inputQueryReplyFlag"], 1)
    XCTAssertEqual(spec["capabilities"]?["ackOutput"], 1)
    XCTAssertEqual(spec["capabilities"]?["paneVisibility"], 1)
    XCTAssertEqual(spec["client"]?["type"], "desktop")
    XCTAssertNil(spec["viewport"])
    let stream = try XCTUnwrap(spec["streamId"]?.intValue.flatMap(UInt32.init(exactly:)))
    let span: JSONValue = ["data": "你好🐋\u{1b}[c", "rawLength": 63, "transformed": true]
    let stripped: JSONValue = ["data": "", "rawLength": 11, "transformed": true]
    let bytes = try span.encodeToData()
    let empty = try stripped.encodeToData()
    let suffix = Data("!".utf8)
    session.type("user")
    await socket.packet(.outputSpan, stream, bytes)
    await socket.packet(.outputSpan, stream, empty)
    await socket.packet(.output, stream, suffix)
    try await until { session.screen?.visibleText.hasPrefix("shell-a你好🐋!") == true }
    try await until { await socket.sent(.input).count >= 2 }
    let input = await socket.sent(.input)
    XCTAssertEqual(input.map(\.flags), [0, 1])
    XCTAssertEqual(input.map(\.payload), [Data("user".utf8), Data("\u{1b}[?62;22c".utf8)])
    try await until {
      let packets = await socket.sent(.ack)
      return packets.compactMap { (try? JSONValue.decode(from: $0.payload))?["bytes"]?.intValue }
        .reduce(0, +) == bytes.count + empty.count + suffix.count
    }
    XCTAssertEqual(session.screen?.workingDirectory, "/a")
  }

  func testWarmSwitchPausesAndReusesOnlyUnchangedDecoders() async throws {
    let session = TerminalSession()
    let socket = MultiplexSocket()
    let binding = Task { await session.bind(workspace: key, runtime: "local", client: socket) }
    defer {
      binding.cancel()
      session.unbind()
    }
    try await select("a", in: session)
    let ids = await socket.active
    let a = try XCTUnwrap(ids["a"])
    await socket.packet(.output, a, Data("-live".utf8))
    try await until { session.screen?.visibleText.hasPrefix("shell-a-live") == true }
    try await select("b", in: session)
    try await select("a", in: session)
    XCTAssertTrue(session.screen?.visibleText.hasPrefix("shell-a-live") == true)
    let first = await socket.subscriptions
    XCTAssertEqual(first.count, 2)
    let pauses = await socket.sent(.setOutputPaused).filter { $0.streamID == a }
    XCTAssertEqual(try pauses.map { try JSONValue.decode(from: $0.payload)["paused"] }, [true, false])
    try await select("c", in: session)
    await socket.packet(.pausedOutputDropped, a)
    try await until { await socket.active["a"] == nil }
    await socket.packet(.output, a, Data("\u{1b}[6nSTALE".utf8))
    try await select("a", in: session)
    XCTAssertTrue(session.screen?.visibleText.hasPrefix("shell-a\n") == true)
    let newA = await socket.active["a"]
    XCTAssertNotEqual(newA, a)
    let calls = await socket.opens
    XCTAssertEqual(calls, ["terminal.multiplex"])
    let input = await socket.sent(.input)
    XCTAssertTrue(input.isEmpty)
    let all = await socket.subscriptions
    XCTAssertEqual(all.count, 4)
  }

  func testDormantLimitAndSiblingEndDoNotBreakActiveSlot() async throws {
    let session = TerminalSession()
    let socket = MultiplexSocket()
    let binding = Task { await session.bind(workspace: key, runtime: "local", client: socket) }
    defer {
      binding.cancel()
      session.unbind()
    }
    for handle in ["a", "b", "c", "d"] { try await select(handle, in: session) }
    try await until { await socket.active.count == 3 }
    let active = await socket.active
    XCTAssertNil(active["a"])
    let b = try XCTUnwrap(active["b"])
    let d = try XCTUnwrap(active["d"])
    await socket.result(["type": "end", "streamId": .int(Int64(b)), "verdict": "exited"])
    await socket.packet(.output, d, Data("tail".utf8))
    try await until { session.screen?.visibleText.contains("shell-dtail") == true }
    XCTAssertTrue(session.controlling)
    await socket.packet(.writeUnavailable, d)
    try await until { session.issue == .readOnly }
    XCTAssertFalse(session.canControl)
  }

  func testUnsupportedMultiplexFallsBackOnceAndPermissionRefusalsStop() async throws {
    for support in [MultiplexSocket.Support.legacy, .denied, .noPause] {
      let session = TerminalSession()
      let socket = MultiplexSocket(support)
      let binding = Task { await session.bind(workspace: key, runtime: "local", client: socket) }
      defer {
        binding.cancel()
        session.unbind()
      }
      if support == .denied {
        try await until { session.terminals.count == 4 }
        session.select(try XCTUnwrap(session.terminals.first))
        try await until { session.issue == .readOnly }
        let calls = await socket.opens
        XCTAssertEqual(calls, ["terminal.multiplex"])
        continue
      }
      try await select("a", in: session)
      try await select("b", in: session)
      let calls = await socket.opens
      if support == .legacy {
        XCTAssertEqual(calls, ["terminal.multiplex", "terminal.subscribe", "terminal.subscribe"])
        await socket.packet(.output, 17, Data("\u{1b}[c".utf8))
        try await until { await socket.sent(.input).count == 1 }
        let input = await socket.sent(.input)
        XCTAssertEqual(input.first?.flags, 0)
      } else {
        XCTAssertEqual(calls, ["terminal.multiplex"])
        try await until { await socket.sent(.unsubscribe).count == 1 }
        let pause = await socket.sent(.setOutputPaused)
        XCTAssertTrue(pause.isEmpty)
      }
    }
  }

  func testDisconnectRetriesOneSharedControlRPCWithoutReplayingInput() async throws {
    let session = TerminalSession()
    let socket = MultiplexSocket()
    let binding = Task { await session.bind(workspace: key, runtime: "local", client: socket) }
    defer {
      binding.cancel()
      session.unbind()
    }
    try await select("a", in: session)
    session.type("once")
    try await until { await socket.sent(.input).count == 1 }
    await socket.disconnect(failureReason: nil)
    try await until { session.issue == .unavailable }
    XCTAssertTrue(session.screen?.visibleText.hasPrefix("shell-a") == true)
    try await until { session.controlling }
    let calls = await socket.opens
    let input = await socket.sent(.input)
    XCTAssertEqual(calls, ["terminal.multiplex", "terminal.multiplex"])
    XCTAssertEqual(input.count, 1)
  }
}
