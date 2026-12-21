import Foundation
import OrcaProtocol

public protocol OrcaTransportCreating: Sendable {
  func makeUnixClient(socketPath: String, authToken: String) -> any OrcaUnaryRpcTransport
  func makeWebSocketClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport
}

public struct LiveOrcaTransportFactory: OrcaTransportCreating {
  public init() {}

  public func makeUnixClient(socketPath: String, authToken: String) -> any OrcaUnaryRpcTransport {
    UnixSocketRpcClient(socketPath: socketPath, authToken: authToken)
  }

  public func makeWebSocketClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport {
    // The host gates structured history, prompts, status and completion streams on the
    // audience negotiated during token authentication. Local and paired hosts get one list.
    WebSocketRpcClient(offer: offer, capabilities: OrcaClientCapabilities.interactive)
  }
}
