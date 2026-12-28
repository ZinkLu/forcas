import Foundation
import Network
import OrcaProtocol

protocol PortTunnelTransport: OrcaStreamingRpcTransport {
  func sendAuxiliaryBinary(_ data: Data) async throws
}

extension WebSocketRpcClient: PortTunnelTransport {}

/// The authenticated socket owns one tunnel generation. Consume binary frames in arrival order.
/// A stalled loopback consumer receives no more byte credit than it has actually drained.
actor PairedPortTunnel {
  private struct Peer {
    let socket: NWConnection
    // Credits are directional. The host sends its first grant after Opened.
    var credit = 0
    var opened = false
    var reading = false
    var localEnded = false
    var remoteEnded = false
  }
  private enum Event: Sendable {
    case reply(OrcaRpcStreamFrame)
    case binary(Data)
    case failed
  }
  private var peers: [UInt32: Peer] = [:]
  private var next: UInt32 = 1
  private let client: any PortTunnelTransport
  private var started = false
  private var generation: UInt32 = 0
  private let events: AsyncStream<Event>
  private let continuation: AsyncStream<Event>.Continuation
  private var consume: Task<Void, Never>?
  private var ready: CheckedContinuation<Void, any Error>?
  private var stopped = false
  private let queue = DispatchQueue(label: "ai.forcas.paired-ports", qos: .utility)
  private let onFailure: @Sendable () -> Void

  init(offer: OrcaPairingOffer, onFailure: @escaping @Sendable () -> Void) {
    self.init(onFailure: onFailure) { receive in
      WebSocketRpcClient(offer: offer, capabilities: [PortForwardFrame.capability], otherBinary: receive)
    }
  }

  init(
    onFailure: @escaping @Sendable () -> Void,
    transport: @Sendable (@escaping @Sendable (Data) -> Void) -> any PortTunnelTransport
  ) {
    let (events, continuation) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingOldest(256))
    self.events = events
    self.continuation = continuation
    self.onFailure = onFailure
    client = transport { data in
      guard data.count <= PortForwardFrame.payloadLimit + 16 else {
        continuation.finish()
        return
      }
      if case .dropped = continuation.yield(.binary(data)) { continuation.finish() }
    }
  }

  var isReady: Bool { !stopped && generation != 0 }

  func start() async throws {
    guard !started, !stopped else { throw PortIssue.unavailable }
    started = true
    do { try await connect() } catch {
      await stop()
      throw error
    }
  }

  private func connect() async throws {
    let pipe = continuation
    await client.setStateHandler { state in
      if case .failed = state {
        pipe.yield(.failed)
        pipe.finish()
      }
    }
    try Task.checkCancellation()
    guard !stopped else { throw PortIssue.disconnected }
    try await client.connect()
    guard !stopped else {
      await client.disconnect()
      throw PortIssue.disconnected
    }
    _ = try await client.subscribe(method: "network.portForward", params: [:]) { frame in
      if case .dropped = pipe.yield(.reply(frame)) { pipe.finish() }
    }
    guard !stopped else { throw PortIssue.disconnected }
    let deadline = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(12)) } catch { return }
      await self?.stop(reason: .timedOut)
    }
    defer { deadline.cancel() }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { signal in
        ready = signal
        consume = Task { [weak self, events] in
          for await event in events {
            guard !Task.isCancelled, let self else { return }
            do { try await self.handle(event) } catch { break }
          }
          await self?.ended()
        }
      }
    } onCancel: {
      Task { await self.stop() }
    }
  }

  private func ended() async {
    guard !stopped else { return }
    let active = generation != 0
    await stop()
    if active { onFailure() }
  }

  func stop(reason: PortIssue = .unavailable) async {
    guard !stopped else { return }
    stopped = true
    ready?.resume(throwing: reason)
    ready = nil
    continuation.finish()
    consume?.cancel()
    consume = nil
    for peer in peers.values { peer.socket.cancel() }
    peers = [:]
    await client.disconnect()
  }

  private func handle(_ event: Event) async throws {
    guard !stopped else { return }
    switch event {
    case .failed: throw PortIssue.disconnected
    case .reply(let reply):
      guard reply.ok, let result = reply.result, result["type"] == "ready", generation == 0,
        let raw = result["tunnelGeneration"]?.intValue, let id = UInt32(exactly: raw), id > 0
      else { throw PortIssue.unavailable }
      generation = id
      ready?.resume()
      ready = nil
    case .binary(let bytes):
      let frame = try PortForwardFrame(decoding: bytes)
      guard generation > 0, frame.generation == generation else { throw PortIssue.disconnected }
      try await receive(frame)
    }
  }

  private func send(_ frame: PortForwardFrame) async throws {
    guard !stopped else { throw PortIssue.disconnected }
    try await client.sendAuxiliaryBinary(frame.encoded)
  }

  func attach(_ socket: NWConnection, to port: UInt16) async {
    guard !stopped, generation > 0, next <= 65_536, peers.count < 128 else {
      socket.cancel()
      return
    }
    let id = next
    next += 1
    peers[id] = Peer(socket: socket)
    socket.stateUpdateHandler = { [weak self] state in
      switch state {
      case .failed, .cancelled: Task { await self?.close(id, notify: true) }
      default: break
      }
    }
    socket.start(queue: queue)
    do { try await send(.open(generation: generation, stream: id, port: port)) } catch {
      await close(id, notify: false)
    }
  }

  private func receive(_ frame: PortForwardFrame) async throws {
    let id = frame.stream
    if frame.opcode == .ping {
      try await send(.init(.pong, generation: generation, stream: id, payload: frame.payload))
      return
    }
    guard let peer = peers[id] else { return }
    switch frame.opcode {
    case .opened:
      guard !peer.opened else { throw PortIssue.disconnected }
      peers[id]?.opened = true
      try await send(.window(generation: generation, stream: id, count: PortForwardFrame.initialWindow))
    case .window:
      guard peer.opened, peer.credit + frame.credit <= PortForwardFrame.initialWindow else {
        throw PortIssue.disconnected
      }
      peers[id]?.credit += frame.credit
      pump(id)
    case .data:
      guard peer.opened, !peer.remoteEnded else { throw PortIssue.disconnected }
      guard !frame.payload.isEmpty else { return }
      do { try await peer.socket.deliver(frame.payload) } catch {
        await close(id, notify: true)
        return
      }
      if peers[id] != nil {
        try await send(.window(generation: generation, stream: id, count: frame.payload.count))
      }
    case .halfClose:
      peers[id]?.remoteEnded = true
      try? await peer.socket.deliver(nil)
      if peers[id]?.localEnded == true { await close(id, notify: true) }
    case .error, .close: await close(id, notify: false)
    case .open: throw PortIssue.disconnected
    case .ping, .pong: break
    }
  }

  private func pump(_ id: UInt32) {
    guard let peer = peers[id], peer.opened, !peer.localEnded, !peer.reading, peer.credit > 0 else { return }
    peers[id]?.reading = true
    let limit = min(peer.credit, PortForwardFrame.payloadLimit)
    Task {
      do {
        let (data, last) = try await peer.socket.nextChunk(limit: limit)
        guard peers[id] != nil else { return }
        if let data, !data.isEmpty {
          peers[id]?.credit -= data.count
          try await send(.init(.data, generation: generation, stream: id, payload: data))
        }
        if last {
          peers[id]?.localEnded = true
          try await send(.init(.halfClose, generation: generation, stream: id))
          if peers[id]?.remoteEnded == true { await close(id, notify: true) }
        } else {
          peers[id]?.reading = false
          pump(id)
        }
      } catch { await close(id, notify: true) }
    }
  }

  private func close(_ id: UInt32, notify: Bool) async {
    guard let peer = peers.removeValue(forKey: id) else { return }
    peer.socket.cancel()
    if notify && !stopped { try? await send(.init(.close, generation: generation, stream: id)) }
  }
}
