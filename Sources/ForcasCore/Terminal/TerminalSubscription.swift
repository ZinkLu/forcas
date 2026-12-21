import Foundation
import OrcaProtocol

/// One consumer, one ordered input writer. Each attachment owns its credit and cancellation.
/// The socket reader must never wait for Ghostty, or share backpressure with another terminal.
@MainActor
final class TerminalSubscription {
  typealias Frames = AsyncThrowingStream<OrcaRpcStreamFrame, any Error>
  let frames: Frames
  let request: String
  let offeredResume: Bool
  let slot: UInt32?
  let reused: Bool
  private weak var multiplex: TerminalMultiplexer?
  private let client: any OrcaTerminalTransport
  private let sink: Frames.Continuation
  private let legacy: (terminal: String, viewer: String)?
  private var credit: Task<Void, Never>?
  private var pendingUnits = 0
  private var closed = false

  private init(
    client: any OrcaTerminalTransport, request: String,
    frames: Frames, sink: Frames.Continuation, offeredResume: Bool,
    legacy: (terminal: String, viewer: String)? = nil, slot: UInt32? = nil, reused: Bool = false
  ) {
    self.client = client
    self.legacy = legacy
    self.request = request
    self.frames = frames
    self.sink = sink
    self.offeredResume = offeredResume
    self.slot = slot
    self.reused = reused
  }

  convenience init(
    multiplex: TerminalMultiplexer, request: String, slot: UInt32, reused: Bool
  ) {
    let (frames, sink) = Frames.makeStream(bufferingPolicy: .bufferingOldest(192))
    self.init(
      client: multiplex.client, request: request, frames: frames, sink: sink,
      offeredResume: false, slot: slot, reused: reused)
    self.multiplex = multiplex
  }

  func receive(_ frame: OrcaRpcStreamFrame) {
    if case .dropped = sink.yield(frame) { sink.finish(throwing: TerminalIssue.overloaded) }
  }

  func fail(_ error: any Error) {
    closed = true
    sink.finish(throwing: error)
  }

  static func open(
    _ client: any OrcaTerminalTransport, terminal: String, prior: TerminalDecoder?
  ) async throws -> TerminalSubscription {
    let viewer = "forcas-" + UUID().uuidString
    let (frames, sink) = Frames.makeStream(bufferingPolicy: .bufferingOldest(192))
    let resume = await prior?.takeResume()
    try Task.checkCancellation()
    var params: [String: JSONValue] = [
      "terminal": .string(terminal),
      "client": ["type": "desktop", "id": .string(viewer)],
      "capabilities": [
        "terminalBinaryStream": 1, "desktopViewportClaims": 1, "outputAck": 1, "writeUnavailable": 1
      ],
      "snapshotByteBudget": .int(2_097_152)
    ]
    params["resume"] = resume
    let request = try await client.subscribe(method: "terminal.subscribe", params: params) { frame in
      if case .dropped = sink.yield(frame) { sink.finish(throwing: TerminalIssue.overloaded) }
      if !frame.ok || frame.result?["type"]?.stringValue == "end" { sink.finish() }
    }
    return TerminalSubscription(
      client: client, request: request, frames: frames, sink: sink, offeredResume: resume != nil,
      legacy: (terminal, viewer))
  }

  func send(_ packet: TerminalFrame) async throws {
    guard !closed, slot == nil || packet.streamID == slot else { throw OrcaRpcError.closed }
    try await client.sendTerminalFrame(packet, requestID: request)
  }

  /// Batch small writes, flush even if output goes quiet, and never block the VT reader on an RPC.
  func acknowledge(_ packet: TerminalFrame, units: Int, token: String?) {
    if let slot {
      multiplex?.applied(packet, slot: slot)
      return
    }
    guard let token, units > 0, !closed else { return }
    pendingUnits += units
    guard credit == nil else { return }
    credit = Task { [weak self] in
      guard let self else { return }
      defer { self.credit = nil }
      do {
        while self.pendingUnits > 0, !Task.isCancelled {
          if self.pendingUnits < 32_768 { try await Task.sleep(for: .milliseconds(100)) }
          let applied = self.pendingUnits
          self.pendingUnits = 0
          let result = try await self.client.call(
            method: "terminal.ackOutput",
            params: ["streamToken": .string(token), "units": .int(Int64(applied))], timeoutSeconds: 4)
          guard result["credited"] != false else { throw TerminalIssue.unavailable }
        }
      } catch {
        if !Task.isCancelled { self.sink.finish(throwing: error) }
      }
    }
  }

  func close(keeping decoder: TerminalDecoder? = nil) {
    guard !closed else { return }
    closed = true
    credit?.cancel()
    sink.finish()
    if let slot {
      multiplex?.retire(slot, keeping: decoder)
      return
    }
    guard let (terminal, viewer) = legacy else { return }
    Task { [client, request] in
      await client.cancelLocalStream(requestId: request)
      _ = try? await client.call(
        method: "terminal.unsubscribe",
        params: [
          "requestId": .string(request), "subscriptionId": .string("\(terminal):\(viewer)"),
          "client": ["id": .string(viewer)]
        ], timeoutSeconds: 3)
    }
  }
}
