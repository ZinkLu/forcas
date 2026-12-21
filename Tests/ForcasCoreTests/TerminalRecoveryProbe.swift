import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

extension IsolatedRuntimeProbe {
  /// A separate connection to the verified disposable host lets the test close a real
  /// socket without interrupting the profile used to create and clean up this PTY.
  @MainActor
  func verifyRecovery(_ terminal: OrcaTerminal, over offer: OrcaPairingOffer) async throws {
    let socket = WebSocketRpcClient(offer: offer)
    do {
      try await socket.connect()
      try await checkReconnect(terminal, socket: socket, legacy: nil)
      try await checkReconnect(terminal, socket: socket, legacy: ObservedLegacyStream(socket))
      await socket.disconnect()
    } catch {
      await socket.disconnect()
      throw error
    }
  }

  @MainActor
  private func checkReconnect(
    _ terminal: OrcaTerminal, socket: WebSocketRpcClient, legacy: ObservedLegacyStream?
  ) async throws {
    let client: any OrcaTerminalTransport
    if let legacy { client = legacy } else { client = socket }
    let session = TerminalSession()
    let job = Task {
      await session.bind(workspace: terminal.workspace, runtime: "probe", client: client, target: terminal)
    }
    defer {
      job.cancel()
      session.unbind()
    }
    for _ in 0..<150 where !session.canControl { try await Task.sleep(for: .milliseconds(30)) }
    XCTAssertFalse(try XCTUnwrap(session.screen).visibleText.contains("DA1_OK"))
    let slot = session.activeMultiplexSlot
    XCTAssertEqual(slot == nil, legacy != nil)
    let size = TerminalViewport(columns: 84, rows: 24)
    session.updateViewport(size)
    session.setControl(true)
    XCTAssertTrue(session.controlling)
    if let legacy {
      try await Task.sleep(for: .milliseconds(100))
      let initial = await legacy.observation
      XCTAssertEqual(initial.input, 0)
    }
    // Leave an unsaved edit in insert mode. A fresh shell or an empty alt screen cannot
    // pass the continuation check, even if the reconnected transport accepts input.
    session.type("/usr/bin/vim -Nu NONE -i NONE -n -N\r")
    for _ in 0..<200 where session.screen?.alternate != true { try await Task.sleep(for: .milliseconds(20)) }
    guard session.screen?.alternate == true else { throw OrcaRpcError.timeout }
    session.type("iFORCAS_DRAFT")
    for _ in 0..<200 where session.screen?.visibleText.contains("FORCAS_DRAFT") != true {
      try await Task.sleep(for: .milliseconds(10))
    }
    let prior = try XCTUnwrap(session.screen)
    XCTAssertTrue(prior.visibleText.contains("FORCAS_DRAFT"))
    let inputs = await legacy?.observation.input ?? 0
    await socket.disconnect(failureReason: "Private terminal reconnect test")
    for _ in 0..<100 where session.issue == nil { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(session.issue, .unavailable)
    XCTAssertFalse(session.controlling)
    XCTAssertTrue(prior == session.screen)
    try await socket.connect()
    for _ in 0..<150 where !session.controlling { try await Task.sleep(for: .milliseconds(30)) }
    guard session.canControl, session.controlling else {
      return XCTFail("A fresh socket did not reclaim the previous live PTY")
    }
    // The viewport claim and resize precede any automatic responses in the ordered writer.
    try await Task.sleep(for: .milliseconds(100))
    if let legacy {
      let observation = await legacy.observation
      XCTAssertEqual(observation.subscriptions, 2)
      XCTAssertTrue(observation.offered)
      XCTAssertEqual(observation.snapshots, observation.resumed ? 1 : 2)
      XCTAssertEqual(observation.input, inputs)
      print(
        "Private PTY resume offered, accepted \(observation.resumed), snapshots \(observation.snapshots), cwd fields \(observation.directories), replay inputs \(observation.input - inputs)"
      )
    } else {
      XCTAssertNotNil(session.activeMultiplexSlot)
      XCTAssertNotEqual(session.activeMultiplexSlot, slot)
    }
    XCTAssertTrue(session.screen?.alternate == true)
    XCTAssertTrue(session.screen?.visibleText.contains("FORCAS_DRAFT") == true)
    session.type("_RESTORED")
    for _ in 0..<200 where session.screen?.visibleText.contains("FORCAS_DRAFT_RESTORED") != true {
      try await Task.sleep(for: .milliseconds(10))
    }
    guard session.screen?.visibleText.contains("FORCAS_DRAFT_RESTORED") == true else {
      throw OrcaRpcError.timeout
    }
    session.input(.key(.init(.escape)))
    session.type(":q!\r")
    for _ in 0..<200 where session.screen?.alternate == true { try await Task.sleep(for: .milliseconds(10)) }
    guard session.screen?.alternate == false else { throw OrcaRpcError.timeout }
    let path = legacy == nil ? "reconnected mux" : "subscribe"
    print("Private PTY \(path) restored control and continued an unsaved Vim edit")
    try await verifyTerminalQueries(session, path: path)
    guard let legacy else {
      let cleared = await session.clearScrollback()
      XCTAssertEqual(cleared, .synchronized)
      return
    }
    let live = await legacy.observation
    XCTAssertGreaterThanOrEqual(live.input - inputs, 3)
    XCTAssertEqual(live.flagged, 0)
  }
}

/// Hide the optional mux capability to exercise the real terminal.subscribe fallback.
/// Deliberately add device queries to each historical snapshot without changing live traffic.
private actor ObservedLegacyStream: OrcaTerminalTransport {
  struct Observation: Sendable {
    var subscriptions = 0
    var offered = false
    var resumed = false
    var snapshots = 0
    var directories = 0
    var input = 0
    var flagged = 0
  }
  private let transport: WebSocketRpcClient
  private(set) var observation = Observation()
  init(_ transport: WebSocketRpcClient) { self.transport = transport }
  func setStateHandler(_ handler: @escaping @Sendable (OrcaRpcTransportState) -> Void) async {
    await transport.setStateHandler(handler)
  }
  func connect() async throws { try await transport.connect() }
  func disconnect(failureReason: String?) async { await transport.disconnect(failureReason: failureReason) }
  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) async throws
    -> JSONValue
  {
    try await transport.call(method: method, params: params, timeoutSeconds: timeoutSeconds)
  }
  func subscribe(
    method: String, params: [String: JSONValue]?, onFrame: @escaping @Sendable (OrcaRpcStreamFrame) -> Void
  ) async throws -> String {
    guard method == "terminal.subscribe" else { throw OrcaRpcError.invalidResponse }
    observation.subscriptions += 1
    if params?["resume"]?["streamToken"]?.stringValue != nil { observation.offered = true }
    return try await transport.subscribe(method: method, params: params) { [weak self] frame in
      if frame.terminal?.opcode == .snapshotStart || frame.terminal?.opcode == .metadata
        || frame.result?["resumed"] == true
      {
        Task { await self?.record(frame) }
      }
      if let packet = frame.terminal, packet.opcode == .snapshotEnd {
        let replay = Data("\u{1b}[c\u{1b}[6n\u{1b}]11;?\u{7}".utf8)
        onFrame(
          .init(
            id: frame.id, ok: true,
            terminal: .init(
              opcode: .snapshotChunk, streamID: packet.streamID, payload: replay)))
      }
      onFrame(frame)
    }
  }
  private func record(_ frame: OrcaRpcStreamFrame) {
    if frame.result?["resumed"] == true { observation.resumed = true }
    if frame.terminal?.opcode == .snapshotStart { observation.snapshots += 1 }
    if let packet = frame.terminal, let json = try? JSONValue.decode(from: packet.payload),
      TerminalMetadata(json).workingDirectory != nil
    {
      observation.directories += 1
    }
  }
  func cancelLocalStream(requestId: String) async {
    await transport.cancelLocalStream(requestId: requestId)
  }
  func sendTerminalFrame(_ frame: TerminalFrame, requestID: String) async throws {
    if frame.opcode == .input {
      observation.input += 1
      if frame.flags != 0 { observation.flagged += 1 }
    }
    try await transport.sendTerminalFrame(frame, requestID: requestID)
  }
}
