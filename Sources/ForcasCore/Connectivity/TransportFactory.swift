import Foundation
import OrcaProtocol

public protocol OrcaTransportCreating: Sendable {
  func makeUnixClient(socketPath: String, authToken: String) -> any OrcaUnaryRpcTransport
  func makeWebSocketClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport
  func makeTranscriptClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport
}

extension OrcaTransportCreating {
  public func makeTranscriptClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport {
    makeWebSocketClient(offer: offer)
  }
}

public struct LiveOrcaTransportFactory: OrcaTransportCreating {
  public init() {}

  public func makeUnixClient(socketPath: String, authToken: String) -> any OrcaUnaryRpcTransport {
    UnixSocketRpcClient(socketPath: socketPath, authToken: authToken)
  }

  // Match Orca CLI agent.read, which receives only host-rendered text. Keep
  // this separate from the interactive channel: it cannot answer Pi dialogs.
  public func makeTranscriptClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport {
    WebSocketRpcClient(
      offer: offer,
      capabilities: [
        "agent-session.structured.v1", "agent-session.structured.claude.v1",
        "agent-session.structured.registered-agents.v1", "agent-session.structured.pi-dialogs.v1"
      ])
  }

  public func makeWebSocketClient(offer: OrcaPairingOffer) -> any OrcaStreamingRpcTransport {
    // The host gates structured history, status and completion streams on the
    // audience negotiated during token authentication. Advertise only views we render.
    WebSocketRpcClient(
      offer: offer,
      capabilities: [
        "agent-session.structured.v1",
        "agent-session.structured.client-launch-mode.v1",
        "agent-session.structured.claude.v1",
        "agent-session.structured.registered-agents.v1",
        "agent-session.options.optional-model.v1",
        "agent-session.coherent-model-catalog.v1",
        "agent-session.model-catalog.progress.v1",
        "agent-session.model-catalog.model-efforts.v1",
        "agent-session.queued-image-cards.v1", "agent-session.accepted-send.v1",
        "agent-session.turn-item.v1", OrcaRequestMarker.capability
      ])
  }
}
