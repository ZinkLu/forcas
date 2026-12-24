import Foundation

/// Finds a Worker, opens it and reads what it left. None of these moves Orca's own window.
public struct WorkerClient: Sendable {
  private let transport: any OrcaUnaryRpcTransport

  public init(_ transport: any OrcaUnaryRpcTransport) { self.transport = transport }

  /// Where it runs now. It is asked of the host that dispatched it.
  public func location(_ link: WorkerLink) async throws -> WorkerPartyLocation {
    let raw = try await transport.call(
      method: "orchestration.partyLocation", params: link.params, timeoutSeconds: 6)
    guard let location = WorkerPartyLocation(raw) else { throw OrcaRpcError.invalidResponse }
    return location
  }

  /// Resumes a Worker whose terminal Orca closed, in a background tab. This starts a process, so only a
  /// person opening the Worker may ask for it.
  public func reopen(_ link: WorkerLink) async throws -> WorkerPartyLocation {
    let raw = try await transport.call(
      method: "orchestration.partyOpen", params: link.params, timeoutSeconds: 60)
    guard let location = WorkerPartyLocation(raw) else { throw OrcaRpcError.invalidResponse }
    return location
  }

  /// - Parameter cursor: Of an earlier record, to read only what came after it.
  public func record(_ dispatch: String, after cursor: String? = nil) async throws -> WorkerRecord {
    var params: [String: JSONValue] = ["dispatch": .string(dispatch), "source": "auto", "limit": 200]
    if let cursor { params["cursor"] = .string(cursor) }
    let raw = try await transport.call(
      method: "orchestration.workerRead", params: params, timeoutSeconds: 20)
    guard let record = WorkerRecord(raw), record.dispatchId == dispatch else {
      throw OrcaRpcError.invalidResponse
    }
    return record
  }

  public func closing(_ subject: WorkerSubject) async throws -> WorkerClosing {
    WorkerClosing(
      try await transport.call(
        method: "orchestration.workerAutoClose", params: subject.params, timeoutSeconds: 8))
  }

  public func keepOpen(_ subject: WorkerSubject) async throws -> WorkerClosing {
    var params = subject.params
    params["keep"] = true
    return WorkerClosing(
      try await transport.call(
        method: "orchestration.workerKeepOpen", params: params, timeoutSeconds: 8))
  }

  /// Every dispatch that can still be running here. The newest hundred come first. Terminals dispatched
  /// before those are read on their own; `active` alone would miss Workers in chats.
  public func fleet() async throws -> [FleetWorker] {
    let newest = try await page([:])
    guard newest.more else { return newest.rows }
    let active = try await page(["terminalState": "active"])
    return FleetWorker.merge([newest.rows, active.rows])
  }

  private func page(_ filter: [String: JSONValue]) async throws -> (rows: [FleetWorker], more: Bool) {
    let raw = try await transport.call(
      method: "orchestration.workerList",
      params: filter.merging(["paginate": true, "limit": 100]) { _, new in new }, timeoutSeconds: 10)
    guard raw["workers"]?.arrayValue != nil else { throw OrcaRpcError.invalidResponse }
    return (raw.entries("workers", FleetWorker.init), raw["page"]?["hasMore"]?.boolValue ?? false)
  }
}
