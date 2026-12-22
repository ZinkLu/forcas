import Foundation
import OrcaProtocol

/// What a host can do: one full `status.get` per connection, shared by every feature.
actor HostCapabilityCache {
  private var known: (epoch: UUID, value: OrcaHostCapabilities)?
  private var reading: (epoch: UUID, ticket: UUID, task: Task<OrcaHostCapabilities, any Error>)?

  func read(_ client: any OrcaUnaryRpcTransport, epoch: UUID) async throws -> OrcaHostCapabilities {
    if let known, known.epoch == epoch { return known.value }
    // The transcript, model menu and follow-up controls can all ask at once.
    if let reading, reading.epoch == epoch {
      let result = try await reading.task.value
      try Task.checkCancellation()
      return result
    }
    let ticket = UUID()
    let task = Task {
      OrcaHostCapabilities(status: try await client.call(method: "status.get", timeoutSeconds: 5))
    }
    reading = (epoch, ticket, task)
    defer { if reading?.ticket == ticket { reading = nil } }
    let result = try await task.value
    if reading?.ticket == ticket { known = (epoch, result) }
    try Task.checkCancellation()
    return result
  }
}

extension HostConnection {
  /// Waits for the host's answer the first time. `capabilities` keeps it for views.
  func readCapabilities() async throws -> OrcaHostCapabilities {
    guard let client = transport else { throw OrcaRpcError.closed }
    let epoch = connectionID
    let result = try await capabilityCache.read(client, epoch: epoch)
    guard epoch == connectionID else { throw CancellationError() }
    if capabilities != result { capabilities = result }
    return result
  }
}
