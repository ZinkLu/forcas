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
  @ObservationIgnored private var lapse: Task<Void, Never>?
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
        // A newer entry can share the same publication as prompts this client understands.
        // Never use its display identity to authorize a response.
        if raw["type"] == "approval", let version = raw["entry"]?["approval"]?["v"]?.intValue,
          version != 1
        {
          return true
        }
        guard let frame = WorkerApprovalsFrame(raw) else { return false }
        self?.accept(frame)
        return true
      },
      lost: { [weak self] refusal in
        if refusal {
          self?.stop()
        } else {
          self?.available = false
          self?.pending = nil
        }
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
      publish(pending)
      available = true
    case .end:
      available = false
      pending = nil
    }
  }

  /// Orca leaves a 15 second grace period for the closing receipt. The actual expiry
  /// still disables answers immediately. One wake per list suffices if no receipt arrives.
  private func publish(_ update: [WorkerApprovalEntry]) {
    lapse?.cancel()
    lapse = nil
    let now = Date()
    var next: Date?
    let visible = update.filter { entry in
      guard entry.approval.state == .open, let expiration = entry.approval.expiration else { return true }
      let deadline = expiration.addingTimeInterval(15)
      guard deadline > now else { return false }
      next = min(next ?? deadline, deadline)
      return true
    }
    let open = Set(visible.filter { $0.approval.state == .open }.map(\.id))
    confirmed = confirmed.filter { open.contains($0.key) }
    failed.formIntersection(open)
    if entries != visible { entries = visible }
    if let next {
      lapse = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(min(31_557_600, next.timeIntervalSince(now)))) } catch {
          return
        }
        guard !Task.isCancelled, let self else { return }
        self.publish(self.entries)
      }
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
    lapse?.cancel()
    lapse = nil
    stream = nil
    client = nil
    available = false
    entries = []
    pending = nil
    confirmed = [:]
    failed = []
    submitting = []
  }

  deinit {
    stream?.cancel()
    lapse?.cancel()
  }
}
