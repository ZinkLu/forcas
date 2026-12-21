import Foundation
import Observation
import OrcaProtocol

/// The approval stream replaces a whole list atomically. A broken publication cannot authorize a write.
@MainActor
@Observable
public final class WorkerApprovalsFeed {
  public private(set) var entries: [WorkerApprovalEntry] = []
  public private(set) var available = false
  public private(set) var submitting: Set<WorkerApprovalEntry.ID> = []
  public private(set) var confirmed: [WorkerApprovalEntry.ID: WorkerApprovalDecision] = [:]
  public private(set) var failed = Set<WorkerApprovalEntry.ID>()
  @ObservationIgnored private var pending: [WorkerApprovalEntry]?
  @ObservationIgnored private var stream: Task<Void, Never>?
  @ObservationIgnored private var client: (any OrcaStreamingRpcTransport)?

  public var pinned: [WorkerApprovalEntry] { entries.filter(\.pinned) }
  public var receipts: [WorkerApprovalEntry] { entries.filter { !$0.pinned } }

  func start(client: any OrcaStreamingRpcTransport, party: String, retry: Duration = .seconds(5)) {
    guard stream == nil else { return }
    self.client = client
    stream = WorkerSubscription.start(
      client: client, method: "orchestration.workerApprovalsSubscribe", params: ["party": .string(party)],
      retry: retry,
      receive: { [weak self] raw in
        guard let frame = WorkerApprovalsFrame(raw) else { return false }
        self?.accept(frame)
        return true
      },
      lost: { [weak self] _ in
        self?.available = false
        self?.pending = nil
      })
  }

  func accept(_ frame: WorkerApprovalsFrame) {
    switch frame {
    case .begin:
      pending = []
    case .approval(let entry):
      guard pending != nil else { return }
      if let index = pending?.firstIndex(where: { $0.id == entry.id }) {
        pending?[index] = entry
      } else {
        pending?.append(entry)
      }
    case .complete:
      guard let pending else { return }
      self.pending = nil
      let open = Set(pending.filter { $0.approval.state == .open }.map(\.id))
      confirmed = confirmed.filter { open.contains($0.key) }
      failed.formIntersection(open)
      if entries != pending { entries = pending }
      available = true
    case .end:
      available = false
      pending = nil
    }
  }

  func answer(_ entry: WorkerApprovalEntry, decision: WorkerApprovalDecision) async {
    guard let client, available, !Task.isCancelled, entries.contains(entry),
      entry.approval.decisions.contains(decision),
      entry.approval.expiresAt == nil || entry.approval.expiration.map({ $0 > Date() }) == true,
      confirmed[entry.id] == nil, submitting.insert(entry.id).inserted
    else { return }
    failed.remove(entry.id)
    defer { submitting.remove(entry.id) }
    var fields: [String: JSONValue] = [
      "dispatch": .string(entry.id.dispatchId), "prompt": .string(entry.id.approvalId),
      "decision": .string(decision.rawValue)
    ]
    if decision == .deny { fields["reason"] = "Denied by the owner." }
    do {
      let reply = try await client.call(method: "orchestration.approvalAnswer", params: fields)
      guard reply["approvalId"]?.stringValue == entry.id.approvalId,
        reply["dispatchId"]?.stringValue == entry.id.dispatchId,
        reply["decision"]?.stringValue == decision.rawValue
          || (decision == .allowForSession && reply["decision"] == "allow" && reply["forSession"] == true)
      else { throw OrcaRpcError.invalidResponse }
      if entries.contains(entry) { confirmed[entry.id] = decision }
    } catch {
      if entries.contains(entry) { failed.insert(entry.id) }
    }
  }

  func stop() {
    stream?.cancel()
    stream = nil
    client = nil
    available = false
    entries = []
    pending = nil
    confirmed = [:]
    failed = []
    submitting = []
  }

  deinit { stream?.cancel() }
}
