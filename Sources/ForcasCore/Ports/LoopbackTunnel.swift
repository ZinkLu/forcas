import Foundation
import Network
import OrcaProtocol

enum PortIssue: Error, LocalizedError {
  case invalidPort, inUse, unavailable, disconnected, timedOut, unknownHost
  var errorDescription: String? {
    switch self {
    case .invalidPort: "Use ports from 1 to 65535"
    case .inUse: "Local port unavailable"
    case .unavailable: "Forwarding unavailable on this host"
    case .disconnected: "Port forward disconnected"
    case .timedOut: "Port forwarding timed out"
    case .unknownHost: "Can’t identify the link’s host"
    }
  }
}

/// A listener is owned by exactly one rule. Restrict accept and destination to IPv4 loopback.
actor LoopbackTunnel {
  let local: UInt16
  let remote: UInt16
  let paired: PairedPortTunnel?
  private let queue = DispatchQueue(label: "ai.forcas.ports", qos: .utility)
  private var listener: NWListener?
  private var connections: [UUID: (NWConnection, NWConnection)] = [:]
  private var startup: CheckedContinuation<Void, any Error>?
  private var stopped = false
  let onFailure: @Sendable () -> Void

  init(
    local: UInt16, remote: UInt16, paired: PairedPortTunnel? = nil,
    onFailure: @escaping @Sendable () -> Void = {}
  ) {
    self.local = local
    self.remote = remote
    self.paired = paired
    self.onFailure = onFailure
  }

  func isReady() async -> Bool {
    if let paired, !(await paired.isReady) { return false }
    return !stopped && listener?.state == .ready
  }

  func start() async throws {
    guard !stopped, listener == nil, local != 0, remote != 0, let port = NWEndpoint.Port(rawValue: local),
      paired != nil || local != remote
    else { throw PortIssue.invalidPort }
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
    let service = try NWListener(using: parameters)
    listener = service
    service.newConnectionHandler = { [weak self] connection in
      Task { await self?.accept(connection) }
    }
    service.stateUpdateHandler = { [weak self] state in
      switch state {
      case .ready: Task { await self?.started() }
      case .failed, .cancelled, .waiting: Task { await self?.failed() }
      default: break
      }
    }
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        startup = continuation
        service.start(queue: queue)
      }
    } onCancel: {
      Task { await self.stop() }
    }
  }

  private func started() {
    startup?.resume()
    startup = nil
  }
  private func failed() async {
    guard !stopped else { return }
    let wasActive = startup == nil
    await stop()
    if wasActive { onFailure() }
  }

  private func accept(_ inbound: NWConnection) async {
    guard !stopped, case .hostPort(let host, _) = inbound.endpoint, case .ipv4(let address) = host,
      address.rawValue.first == 127
    else {
      inbound.cancel()
      return
    }
    if let paired {
      await paired.attach(inbound, to: remote)
      return
    }
    guard connections.count < 128, let port = NWEndpoint.Port(rawValue: remote) else {
      inbound.cancel()
      return
    }
    let outgoing = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
    let key = UUID()
    connections[key] = (inbound, outgoing)
    for connection in [inbound, outgoing] {
      connection.stateUpdateHandler = { [weak self] state in
        // Network.framework can report .failed before delivering a response
        // already buffered behind the peer's FIN. Relay reads and writes receive
        // terminal errors in order. Only .waiting can stall those indefinitely.
        if case .waiting = state { Task { await self?.close(key) } }
      }
      connection.start(queue: queue)
    }
    Task {
      await withTaskGroup(of: Bool.self) { tasks in
        tasks.addTask { await Self.relay(from: inbound, to: outgoing) }
        tasks.addTask { await Self.relay(from: outgoing, to: inbound) }
        for await succeeded in tasks where !succeeded { close(key) }
      }
      close(key)
    }
  }

  private func close(_ key: UUID) {
    guard let pair = connections.removeValue(forKey: key) else { return }
    pair.0.cancel()
    pair.1.cancel()
  }

  private static func relay(from sender: NWConnection, to receiver: NWConnection) async -> Bool {
    do {
      while !Task.isCancelled {
        let (data, last) = try await sender.nextChunk(limit: PortForwardFrame.payloadLimit)
        if let data, !data.isEmpty { try await receiver.deliver(data) }
        if last {
          try await receiver.deliver(nil)
          return true
        }
      }
    } catch { return false }
    return false
  }

  func stop() async {
    guard !stopped else { return }
    stopped = true
    startup?.resume(throwing: PortIssue.inUse)
    startup = nil
    listener?.cancel()
    listener = nil
    for key in Array(connections.keys) { close(key) }
    await paired?.stop()
  }
}

extension NWConnection {
  func nextChunk(limit: Int) async throws -> (Data?, Bool) {
    try await withCheckedThrowingContinuation { continuation in
      receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, last, error in
        if let error {
          continuation.resume(throwing: error)
        } else {
          continuation.resume(returning: (data, last))
        }
      }
    }
  }
  func deliver(_ data: Data?) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
      send(
        content: data, contentContext: data == nil ? .finalMessage : .defaultMessage,
        isComplete: true,
        completion: .contentProcessed { error in
          if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        })
    }
  }
}
