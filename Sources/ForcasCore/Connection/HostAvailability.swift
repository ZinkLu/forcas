import Foundation
import OrcaProtocol

/// Whether something can be done on a host now, and if not, what would help.
public enum HostAvailability: Equatable, Sendable {
  case online
  case connecting
  case offline
  /// The host took back this Mac's access, or its entry has no usable address.
  case needsPairing
  /// It is connected and works, except for the one thing that was asked.
  case needsUpdate

  public init(
    _ connection: OrcaConnectionStatus, accessRevoked: Bool, hasAddress: Bool = true,
    capabilities: OrcaHostCapabilities? = nil, needing features: [OrcaHostCapabilities.Feature] = []
  ) {
    guard hasAddress else {
      self = .needsPairing
      return
    }
    switch connection {
    case .liveWebSocket, .liveUnix:
      // Until the host has listed what it can do, nothing is known to be missing.
      self = capabilities?.missing(features).isEmpty == false ? .needsUpdate : .online
    case .connecting: self = .connecting
    case .offline: self = accessRevoked ? .needsPairing : .offline
    }
  }

  public var isUsable: Bool { self == .online }

  /// The words beside a host that can't be picked.
  public var note: String? {
    switch self {
    case .online: nil
    case .connecting: "Connecting…"
    case .offline: "Offline"
    case .needsPairing: "Pair again in Orca"
    case .needsUpdate: "Update Orca"
    }
  }

  /// Orca's own rule for access that was taken back.
  static func isRevoked(_ error: any Error) -> Bool {
    [
      "unauthorized", "forbidden", "relay_credential_unavailable", "relay_credential_mismatch"
    ].contains((error as? OrcaRpcError)?.code)
  }
}
