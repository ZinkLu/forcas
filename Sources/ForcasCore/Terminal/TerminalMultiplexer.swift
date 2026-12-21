import Foundation
import OrcaProtocol

/// One control RPC per connected transport. A fresh attachment still checks PTY identity and
/// permissions; only a completely applied, paused, unchanged stream may reuse its native grid.
@MainActor
final class TerminalMultiplexer {
  @MainActor
  private final class Slot {
    let id: UInt32
    let terminal: OrcaTerminal
    var lease: TerminalSubscription?
    weak var retained: TerminalDecoder?
    var committed = false
    var pausable = false
    var outstanding = 0
    var bytes = 0
    var credit: Task<Void, Never>?
    var pause: Task<Void, any Error>?
    var expiry: Task<Void, Never>?

    init(id: UInt32, terminal: OrcaTerminal) {
      self.id = id
      self.terminal = terminal
    }
  }

  let client: any OrcaTerminalMultiplexTransport
  private var handshake: Task<String?, any Error>?
  private var reader: Task<Void, Never>?
  private var request: String?
  private(set) var retired = false
  private var slots: [UInt32: Slot] = [:]
  private var dormant: [UInt32] = []
  // Legacy terminal.subscribe IDs are allocated upwards from the low end by Orca.
  private var nextID = UInt32.random(in: 0x4000_0000...0x7000_0000)

  init(_ client: any OrcaTerminalMultiplexTransport) { self.client = client }

  /// Only the ready handshake is shared. Cancelling one view cannot interrupt another.
  private func connect() async throws -> String? {
    if let handshake { return try await handshake.value }
    let open = Task<String?, any Error> { [weak self, client] in
      let (ready, confirmation) = AsyncThrowingStream<String, any Error>.makeStream(
        bufferingPolicy: .bufferingOldest(1))
      let (frames, sink) = TerminalSubscription.Frames.makeStream(bufferingPolicy: .bufferingOldest(384))
      let timer = Task {
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        confirmation.finish(throwing: OrcaRpcError.timeout)
      }
      defer { timer.cancel() }
      var key: String?
      do {
        let id = try await client.subscribe(method: "terminal.multiplex", params: [:]) { frame in
          if !frame.ok {
            let error = TerminalIssue.failure(code: frame.errorCode)
            confirmation.finish(throwing: error)
            sink.finish(throwing: error)
          } else if frame.result?["type"] == "ready" {
            confirmation.yield(frame.id)
            confirmation.finish()
          } else if frame.result?["type"] == "end", frame.result?["streamId"] == nil {
            confirmation.finish(throwing: TerminalIssue.unavailable)
            sink.finish()
          } else if case .dropped = sink.yield(frame) {
            sink.finish(throwing: TerminalIssue.overloaded)
          }
        }
        key = id
        var response = ready.makeAsyncIterator()
        guard try await response.next() == id else { throw OrcaRpcError.invalidResponse }
        try Task.checkCancellation()
        guard let self, !self.retired else { throw CancellationError() }
        self.request = id
        self.listen(frames, request: id)
        return id
      } catch {
        if let key { await client.cancelLocalStream(requestId: key) }
        try Task.checkCancellation()
        if TerminalIssue.failure(error) == .readOnly { throw error }
        // Older hosts may not implement terminal.multiplex. Cache this decision per transport.
        return nil
      }
    }
    handshake = open
    return try await open.value
  }

  private func listen(_ frames: TerminalSubscription.Frames, request: String) {
    reader = Task { [weak self] in
      do {
        for try await frame in frames {
          guard let self, !self.retired, !Task.isCancelled else { return }
          guard frame.id == request else { throw OrcaRpcError.invalidResponse }
          self.receive(frame)
        }
        self?.shutdown()
      } catch {
        self?.shutdown(error)
      }
    }
  }

  func open(_ terminal: OrcaTerminal, prior: TerminalDecoder?) async throws -> TerminalSubscription? {
    guard let request = try await connect() else { return nil }
    try Task.checkCancellation()
    guard !retired else { throw OrcaRpcError.closed }

    for id in dormant {
      guard let slot = slots[id], slot.terminal.id == terminal.id else { continue }
      guard let prior, slot.retained === prior, slot.terminal.isSameProcess(as: terminal),
        let pause = slot.pause
      else {
        discard(slot)
        continue
      }
      // A rapid A -> B -> A must never deliver pause after unpause.
      let paused = await pause.result
      try Task.checkCancellation()
      guard slots[id] === slot, slot.lease == nil else { continue }
      guard case .success = paused else {
        discard(slot)
        continue
      }
      slot.expiry?.cancel()
      slot.expiry = nil
      slot.pause = nil
      dormant.removeAll { $0 == id }
      let lease = TerminalSubscription(multiplex: self, request: request, slot: id, reused: true)
      slot.lease = lease
      slot.retained = nil
      do {
        try await client.sendTerminalFrame(try Self.pauseFrame(id, false), requestID: request)
        return lease
      } catch {
        discard(slot)
        try Task.checkCancellation()
      }
    }

    try Task.checkCancellation()
    guard !retired else { throw OrcaRpcError.closed }
    nextID &+= 1
    let slot = Slot(id: nextID, terminal: terminal)
    let lease = TerminalSubscription(multiplex: self, request: request, slot: slot.id, reused: false)
    slots[slot.id] = slot
    slot.lease = lease
    let params: JSONValue = [
      "streamId": .int(Int64(slot.id)), "terminal": .string(terminal.id),
      "client": ["type": "desktop", "id": .string("forcas-" + UUID().uuidString)],
      "capabilities": [
        "ackOutput": 1, "desktopViewportClaims": 1, "writeUnavailable": 1, "endpointLossNotice": 1,
        "outputPause": 1, "outputPauseDropNotice": 1, "paneVisibility": 1, "inputQueryReplyFlag": 1
      ]
    ]
    do {
      try await client.sendTerminalFrame(
        .init(opcode: .subscribe, streamID: 0, payload: try params.encodeToData()), requestID: request)
      return lease
    } catch {
      discard(slot)
      throw error
    }
  }

  private func receive(_ frame: OrcaRpcStreamFrame) {
    guard
      let id = frame.terminal?.streamID ?? frame.result?["streamId"]?.intValue.flatMap(UInt32.init(exactly:)),
      let slot = slots[id]
    else { return }
    let type = frame.result?["type"]?.stringValue
    if type == "end" {
      slot.lease?.receive(frame)
      discard(slot, notify: false)
      return
    }
    // Dropped output, late data, geometry or metadata while hidden invalidates this grid.
    // A subsequent selection will request an authoritative snapshot on the same control RPC.
    guard let lease = slot.lease else {
      discard(slot)
      return
    }
    if type == "subscribed" {
      guard frame.result?["terminal"]?.stringValue == slot.terminal.id else {
        discard(slot, error: TerminalIssue.mismatch)
        return
      }
      let caps = frame.result?["capabilities"]
      slot.pausable = caps?["outputPause"] == 1 && caps?["outputPauseDropNotice"] == 1
    }
    if type == "error" || frame.terminal?.opcode == .error {
      let code =
        frame.result?["message"]?.stringValue
        ?? frame.terminal.flatMap {
          String(data: $0.payload, encoding: .utf8)
        }
      discard(slot, error: TerminalIssue.failure(code: code))
      return
    }
    if let packet = frame.terminal {
      switch packet.opcode {
      case .snapshotStart: slot.committed = false
      case .pausedOutputDropped:
        // A notice can cross an in-flight unpause. Quarantine the slot before any newer input.
        discard(slot, error: TerminalIssue.unavailable)
        return
      case .writeUnavailable:
        discard(slot, error: TerminalIssue.readOnly)
        return
      default: break
      }
      slot.outstanding += 1
    }
    lease.receive(frame)
  }

  /// Mux Ack counts encoded payload bytes, including OutputSpan JSON, unlike legacy UTF-16 units.
  func applied(_ packet: TerminalFrame, slot id: UInt32) {
    guard let slot = slots[id], let request, slot.lease != nil else { return }
    slot.outstanding -= 1
    if packet.opcode == .snapshotEnd { slot.committed = true }
    guard packet.opcode == .output || packet.opcode == .outputSpan else { return }
    slot.bytes += packet.payload.count
    guard slot.bytes > 0, slot.credit == nil else { return }
    slot.credit = Task { [weak self, weak slot, client] in
      guard let slot else { return }
      defer { slot.credit = nil }
      do {
        while slot.bytes > 0, !Task.isCancelled {
          if slot.bytes < 32_768 { try await Task.sleep(for: .milliseconds(20)) }
          let ack: JSONValue = ["bytes": .int(Int64(slot.bytes))]
          slot.bytes = 0
          try await client.sendTerminalFrame(
            .init(opcode: .ack, streamID: id, payload: try ack.encodeToData()), requestID: request)
        }
      } catch {
        if !Task.isCancelled { self?.discard(slot, error: error) }
      }
    }
  }

  private static func pauseFrame(_ id: UInt32, _ paused: Bool) throws -> TerminalFrame {
    let value: JSONValue = ["paused": .bool(paused)]
    return .init(opcode: .setOutputPaused, streamID: id, payload: try value.encodeToData())
  }

  func retire(_ id: UInt32, keeping decoder: TerminalDecoder?) {
    guard let slot = slots[id] else { return }
    slot.lease = nil
    guard let decoder, let request, slot.committed, slot.pausable, slot.outstanding == 0 else {
      discard(slot)
      return
    }
    slot.retained = decoder
    dormant.append(id)
    if dormant.count > 2, let first = dormant.first, let oldest = slots[first] { discard(oldest) }
    let pause = Task { [client] in
      try await client.sendTerminalFrame(try Self.pauseFrame(id, true), requestID: request)
    }
    slot.pause = pause
    slot.expiry = Task { [weak self, weak slot] in
      do {
        try await pause.value
        try await Task.sleep(for: .seconds(30))
      } catch {}
      guard let slot, !Task.isCancelled, slot.lease == nil else { return }
      self?.discard(slot)
    }
  }

  private func discard(_ slot: Slot, error: (any Error)? = nil, notify: Bool = true) {
    guard slots[slot.id] === slot else { return }
    slots[slot.id] = nil
    dormant.removeAll { $0 == slot.id }
    slot.expiry?.cancel()
    slot.credit?.cancel()
    slot.pause?.cancel()
    if let error { slot.lease?.fail(error) }
    guard notify, let request else { return }
    Task { [client, id = slot.id] in
      try? await client.sendTerminalFrame(.init(opcode: .unsubscribe, streamID: id), requestID: request)
    }
  }

  func shutdown(_ error: any Error = TerminalIssue.unavailable) {
    guard !retired else { return }
    retired = true
    reader?.cancel()
    handshake?.cancel()
    let ids = Array(slots.keys)
    for slot in slots.values { discard(slot, error: error, notify: false) }
    guard let request else { return }
    Task { [client] in
      for id in ids {
        try? await client.sendTerminalFrame(.init(opcode: .unsubscribe, streamID: id), requestID: request)
      }
      await client.cancelLocalStream(requestId: request)
    }
  }

  isolated deinit { shutdown() }
}
