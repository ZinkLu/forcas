import Foundation
import Observation
import OrcaProtocol

/// One visit to a structured chat. Presence belongs to the chat, not to a coordinator turn.
@Observable
@MainActor
public final class WorkerDockFeed {
  public private(set) var identities: [WorkerDockIdentity] = []
  public private(set) var rows: [WorkerDockEntry] = []
  public private(set) var elsewhere: [WorkerDockElsewhere] = []
  public private(set) var available = false
  public private(set) var revision: Int?
  public private(set) var presence: WorkerDockPresence?
  public private(set) var refused = false

  let party: String
  @ObservationIgnored private let client: any OrcaUnaryRpcTransport
  @ObservationIgnored private let retry: Duration
  @ObservationIgnored private var seed: Task<Void, Never>?
  @ObservationIgnored private var stream: Task<Void, Never>?
  @ObservationIgnored private var window: Task<Void, Never>?
  @ObservationIgnored private var expiry: Task<Void, Never>?
  @ObservationIgnored private var latest: WorkerDockSnapshot?

  init(party: String, client: any OrcaUnaryRpcTransport, retry: Duration = .seconds(5)) {
    self.party = party
    self.client = client
    self.retry = retry
  }

  func observe(_ next: WorkerDockPresence?) {
    let changed = next != presence
    if changed { presence = next }
    guard next?.open == true else {
      if stream != nil || available {
        stream?.cancel()
        stream = nil
        reset()
      }
      if next == nil, seed == nil, !refused {
        seed = Task { [client, party] in
          guard !Task.isCancelled else { return }
          _ = try? await client.call(
            method: "orchestration.workerDockRead",
            params: ["party": .string(party), "seed": true, "includeRows": false, "currentOnly": true])
        }
      }
      return
    }
    guard !refused else { return }
    let params: [String: JSONValue] = ["party": .string(party), "includeRows": true, "currentOnly": true]
    if let ws = client as? any OrcaStreamingRpcTransport {
      guard stream == nil else { return }
      stream = WorkerSubscription.start(
        client: ws, method: "orchestration.workerDockSubscribe", params: params, retry: retry,
        receive: { [weak self] raw in self?.accept(raw) == true },
        lost: { [weak self] refusal in self?.lost(refusal) })
    } else if changed || stream == nil {
      // Unix dispatch is unary. Use the revision already published by the history poller.
      stream?.cancel()
      stream = Task { [weak self, client, retry] in
        while !Task.isCancelled {
          do {
            let raw = try await client.call(method: "orchestration.workerDockRead", params: params)
            guard !Task.isCancelled else { return }
            if self?.accept(raw) != false { return }
            throw OrcaRpcError.invalidResponse
          } catch {
            guard !Task.isCancelled else { return }
            let refusal = WorkerSubscription.refused((error as? OrcaRpcError)?.situation)
            self?.lost(refusal)
            if refusal { return }
            do { try await Task.sleep(for: retry) } catch { return }
          }
        }
      }
    }
  }

  @discardableResult
  func accept(_ raw: JSONValue) -> Bool {
    guard let snapshot = WorkerDockSnapshot(raw) else { return false }
    guard snapshot.revision >= (revision ?? 0), snapshot != latest || !available else { return true }
    publish(snapshot)
    return true
  }

  private func publish(_ snapshot: WorkerDockSnapshot) {
    window?.cancel()
    expiry?.cancel()
    latest = snapshot
    revision = snapshot.revision
    available = !snapshot.unavailable && !snapshot.expired
    let now = Date().timeIntervalSince1970 * 1000
    let membership = WorkerDockMembership(snapshot, now: now)
    let visible = available ? membership.identities : []
    if identities != visible { identities = visible }
    let ids = Set(visible.map(\.id))
    let current = snapshot.currentRows(cached: rows).filter { ids.contains($0.id) }
    if current != rows { rows = current }
    let other = available ? snapshot.elsewhere : []
    if elsewhere != other { elsewhere = other }
    guard available else { return }
    if let until = membership.nextExpiry {
      expiry = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(min(86_400_000, until - now))) } catch { return }
        guard !Task.isCancelled, let self, self.available, self.latest == snapshot else { return }
        self.publish(snapshot)
      }
    }
    guard current.count < ids.count else { return }
    // A large dock may send all identities but only one detail window.
    window = Task { [weak self, client, party] in
      var missing = ids.subtracting(current.map(\.id))
      for identity in visible where missing.contains(identity.id) {
        guard !Task.isCancelled else { return }
        let anchor = identity.id
        guard
          let raw = try? await client.call(
            method: "orchestration.workerDockRead",
            params: [
              "party": .string(party), "revision": .int(Int64(snapshot.revision)),
              "includeRows": true, "currentOnly": true, "anchor": .string(anchor)
            ]),
          let page = WorkerDockSnapshot(raw), page.revision == snapshot.revision,
          !page.expired, !page.unavailable, !Task.isCancelled, let self,
          self.revision == page.revision,
          page.rows.contains(where: { $0.id == anchor && $0.dispatchId == identity.dispatchId })
        else { return }
        missing.subtract(page.rows.map(\.id))
        self.rows = snapshot.currentRows(cached: self.rows + page.rows).filter { ids.contains($0.id) }
      }
    }
  }

  private func lost(_ refusal: Bool) {
    refused = refusal
    if refusal {
      reset()
    } else {
      // During reconnect the last known roster is useful, but no longer authorizes owner actions.
      window?.cancel()
      expiry?.cancel()
      available = false
    }
  }

  private func reset() {
    window?.cancel()
    window = nil
    expiry?.cancel()
    expiry = nil
    latest = nil
    revision = nil
    available = false
    identities = []
    rows = []
    elsewhere = []
  }

  func stop() {
    stream?.cancel()
    seed?.cancel()
    stream = nil
    seed = nil
    presence = nil
    reset()
  }

  deinit {
    stream?.cancel()
    seed?.cancel()
    window?.cancel()
    expiry?.cancel()
  }
}
