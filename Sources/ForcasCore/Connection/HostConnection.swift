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
      followUpPreferences = FollowUpPreferences()
      connectionIDChanged.send(connectionID)
    }
  }
  public internal(set) var hasSavedPairingCredential = false
  public var isStartingServe = false
  public var lastErrorMessage: String?
  public internal(set) var runtimeIsLocal = false
  /// Nil until a feature has asked. A new connection may reach a newer or an older host.
  public internal(set) var capabilities: OrcaHostCapabilities?
  /// The last attempt was refused because this Mac's access was taken back.
  public internal(set) var accessRevoked = false
  internal var currentRuntimeId: String?
  internal var currentIdentity: String?
  internal var remoteIdentity: Data?
  internal var connectedOffer: OrcaPairingOffer?
  internal var currentFence: Int = 1
  var followUpPreferences = FollowUpPreferences()

  @ObservationIgnored let capabilityCache = HostCapabilityCache()
  @ObservationIgnored let statusChanged = PassthroughSubject<OrcaConnectionStatus, Never>()
  @ObservationIgnored let connectionIDChanged = PassthroughSubject<UUID, Never>()

  @ObservationIgnored var unixClient: (any OrcaUnaryRpcTransport)?
  @ObservationIgnored var wsClient: (any OrcaStreamingRpcTransport)?
  @ObservationIgnored var candidate: (any OrcaStreamingRpcTransport)?
  @ObservationIgnored var attemptID = UUID()
  @ObservationIgnored private var attemptStarted: ContinuousClock.Instant?
  /// An attempt that runs longer than this is lost, and its host may be asked again.
  @ObservationIgnored var attemptLimit: Duration = .seconds(25)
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

  var isAttempting: Bool {
    attemptStarted.map { $0.duration(to: .now) < attemptLimit } == true
  }

  /// Not connected, with no attempt running and no retry on its timer. Nothing here will change that.
  var isStranded: Bool { !status.isConnected && !isAttempting && reconnectTask == nil }

  /// An automatic retry leaves the last error alone, so the user still has time to read it.
  @discardableResult
  public func beginAttempt(automatic: Bool = false) -> UUID {
    attemptID = UUID()
    attemptStarted = .now
    if let old = candidate {
      candidate = nil
      Task { await old.disconnect() }
    }
    reconnectTask?.cancel()
    reconnectTask = nil
    if !automatic { lastErrorMessage = nil }
    return attemptID
  }

  /// False when a newer attempt has taken over. The outcome is then no longer this one's to decide.
  func endAttempt(_ id: UUID) -> Bool {
    guard id == attemptID else { return false }
    attemptStarted = nil
    return true
  }

  /// Give up the running attempt and its retry without starting another.
  func abandonAttempt() {
    _ = endAttempt(beginAttempt())
  }

  public func invalidateTransports() {
    connectedOffer = nil
    connectionID = UUID()
    capabilities = nil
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
    abandonAttempt()
    invalidateTransports()
  }

  public func resetBackoff() {
    reconnectBackoff.reset()
  }

  func portTunnel(onFailure: @escaping @Sendable () -> Void) -> PairedPortTunnel? {
    guard !runtimeIsLocal, let connectedOffer, wsClient != nil else { return nil }
    return PairedPortTunnel(offer: connectedOffer, onFailure: onFailure)
  }

  /// Opens connections of its own to this host, for files only. Nil for this Mac, whose files need none.
  func transferDial(
    _ factory: any OrcaTransportCreating
  ) -> (@MainActor () -> any OrcaStreamingRpcTransport)? {
    guard !runtimeIsLocal, let first = connectedOffer, wsClient != nil else { return nil }
    return { [weak self] in
      // Its address and token can be new by the next time. A host with another key is another host.
      let newest = self?.connectedOffer.flatMap { $0.publicKeyB64 == first.publicKeyB64 ? $0 : nil }
      return factory.makeTransferClient(offer: newest ?? first)
    }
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
        message: (error ?? result["refusal"])?["message"]?.stringValue ?? "Orca rejected the operation.",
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
      self.reconnectTask = nil
      if case .offline = self.status { await action() }
    }
  }
}
