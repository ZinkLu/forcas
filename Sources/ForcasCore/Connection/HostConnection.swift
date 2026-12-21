import Combine
import Foundation
import Observation
import OrcaProtocol

/// Owns the active Orca runtime transport, reconnection backoff, connection epoch,
/// runtime identity, and unary/streaming RPC dispatch for a `ForcasStore`.
@MainActor
@Observable
public final class HostConnection {
  public var status: OrcaConnectionStatus = .connecting("Discovering Orca…") {
    didSet {
      if oldValue != status { statusChanged.send(status) }
    }
  }
  public internal(set) var connectionID = UUID() {
    didSet {
      connectionIDChanged.send(connectionID)
    }
  }
  public internal(set) var hasSavedPairingCredential = false
  public var isStartingServe = false
  public var lastErrorMessage: String?
  public internal(set) var runtimeIsLocal = false
  internal var currentRuntimeId: String?
  internal var currentIdentity: String?
  internal var remoteIdentity: Data?
  internal var connectedOffer: OrcaPairingOffer?
  internal var currentFence: Int = 1

  @ObservationIgnored let statusChanged = PassthroughSubject<OrcaConnectionStatus, Never>()
  @ObservationIgnored let connectionIDChanged = PassthroughSubject<UUID, Never>()

  @ObservationIgnored var unixClient: (any OrcaUnaryRpcTransport)?
  @ObservationIgnored var wsClient: (any OrcaStreamingRpcTransport)?
  @ObservationIgnored var candidate: (any OrcaStreamingRpcTransport)?
  @ObservationIgnored var attemptID = UUID()
  @ObservationIgnored var reconnectBackoff: ReconnectBackoff
  @ObservationIgnored var startupTask: Task<Void, Never>?
  @ObservationIgnored var pollingTask: Task<Void, Never>?
  @ObservationIgnored var reconnectTask: Task<Void, Never>?
  @ObservationIgnored var liveFeedTask: Task<Void, Never>?

  public init(reconnectBackoff: ReconnectBackoff = ReconnectBackoff()) {
    self.reconnectBackoff = reconnectBackoff
  }

  public var transport: (any OrcaUnaryRpcTransport)? {
    if let wsClient { return wsClient }
    return unixClient
  }

  public var localRuntimeID: String? {
    runtimeIsLocal ? currentRuntimeId : nil
  }

  @discardableResult
  public func beginAttempt() -> UUID {
    attemptID = UUID()
    if let old = candidate {
      candidate = nil
      Task { await old.disconnect() }
    }
    reconnectTask?.cancel()
    reconnectTask = nil
    lastErrorMessage = nil
    return attemptID
  }

  public func invalidateTransports() {
    connectedOffer = nil
    connectionID = UUID()
    pollingTask?.cancel()
    pollingTask = nil
    runtimeIsLocal = false
    liveFeedTask?.cancel()
    liveFeedTask = nil
    currentRuntimeId = nil
    unixClient = nil
    if let old = wsClient {
      wsClient = nil
      Task { await old.disconnect() }
    }
  }

  public func stopAll() {
    startupTask?.cancel()
    startupTask = nil
    _ = beginAttempt()
    invalidateTransports()
  }

  public func resetBackoff() {
    reconnectBackoff.reset()
  }

  func portTunnel(onFailure: @escaping @Sendable () -> Void) -> PairedPortTunnel? {
    guard !runtimeIsLocal, let connectedOffer, wsClient != nil else { return nil }
    return PairedPortTunnel(offer: connectedOffer, onFailure: onFailure)
  }

  public func callRPC(
    method: String,
    params: [String: JSONValue]? = nil
  ) async throws -> JSONValue {
    guard let client = transport else { throw OrcaRpcError.closed }
    let result = try await client.call(method: method, params: params)
    if result["ok"]?.boolValue == false {
      // Turn outcomes carry a typed refusal beside `ok: false`. Keep it with the error.
      let error = result["error"]
      throw OrcaRpcError.rpcError(
        code: error?["code"]?.stringValue ?? "not_accepted",
        message: error?["message"]?.stringValue ?? "Orca rejected the operation.",
        refusal: OrcaRefusal(error: error) ?? OrcaRefusal(result["refusal"])
      )
    }
    return result
  }

  public func scheduleReconnect(action: @escaping @MainActor () async -> Void) {
    reconnectTask?.cancel()
    let delay = reconnectBackoff.nextDelaySeconds()
    AppLogger.transport.info(
      "Scheduling reconnect attempt #\(reconnectBackoff.attempt) in \(String(format: "%.1f", delay))s"
    )
    reconnectTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled, let self else { return }
      if case .offline = self.status {
        self.reconnectTask = nil
        await action()
      }
    }
  }
}
