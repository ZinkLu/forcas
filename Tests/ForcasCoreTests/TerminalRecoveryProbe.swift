import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

extension IsolatedRuntimeProbe {
  @MainActor
  func verifyRecovery(_ terminal: OrcaTerminal, over transport: any OrcaTerminalTransport) async throws {
    let fault = InterruptedTerminalStream(transport)
    let session = TerminalSession()
    let job = Task {
      await session.bind(workspace: terminal.workspace, runtime: "probe", client: fault, target: terminal)
    }
    defer {
      job.cancel()
      session.unbind()
    }
    for _ in 0..<150 where !session.canControl { try await Task.sleep(for: .milliseconds(30)) }
    let prior = try XCTUnwrap(session.screen)
    XCTAssertFalse(prior.visibleText.contains("DA1_OK"))
    try await fault.interrupt()
    for _ in 0..<100 where session.issue == nil { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(session.issue, .unavailable)
    XCTAssertTrue(prior == session.screen)
    for _ in 0..<150 where !session.canControl { try await Task.sleep(for: .milliseconds(30)) }
    XCTAssertTrue(session.canControl)
    let observation = await fault.observation
    XCTAssertEqual(observation.subscriptions, 2)
    XCTAssertTrue(observation.offered)
    XCTAssertEqual(observation.snapshots, observation.resumed ? 1 : 2)
    print(
      "Private PTY resume offered, accepted \(observation.resumed), snapshots \(observation.snapshots), cwd fields \(observation.directories)"
    )
  }
}

/// Interrupt just this read-only subscription while preserving the real private socket,
/// host, snapshot serialization, token negotiation, and authorization checks.
private actor InterruptedTerminalStream: OrcaTerminalTransport {
  struct Observation: Sendable {
    var subscriptions = 0
    var offered = false
    var resumed = false
    var snapshots = 0
    var directories = 0
  }
  private let transport: any OrcaTerminalTransport
  private var disconnectReader: (@Sendable () -> Void)?
  private(set) var observation = Observation()
  init(_ transport: any OrcaTerminalTransport) { self.transport = transport }
  func setStateHandler(_ handler: @escaping @Sendable (OrcaRpcTransportState) -> Void) {}
  func connect() {}
  func disconnect(failureReason: String?) {}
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
    let id = try await transport.subscribe(method: method, params: params) { [weak self] frame in
      if frame.terminal?.opcode == .snapshotStart || frame.terminal?.opcode == .metadata
        || frame.result?["resumed"] == true
      {
        Task { await self?.record(frame) }
      }
      onFrame(frame)
    }
    disconnectReader = { onFrame(.init(id: id, ok: false, errorCode: "connection_closed")) }
    return id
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
  func interrupt() throws {
    guard let disconnectReader else { throw OrcaRpcError.closed }
    disconnectReader()
  }
  func cancelLocalStream(requestId: String) async {
    await transport.cancelLocalStream(requestId: requestId)
  }
  func sendTerminalFrame(_ frame: TerminalFrame, requestID: String) throws {
    throw OrcaRpcError.invalidResponse
  }
}
