import Foundation
import Observation
import OrcaProtocol

/// One visit to a structured chat. Presence belongs to the chat, not to a coordinator turn.
@Observable
@MainActor
public final class WorkerDockFeed {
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
        lost: { [weak self] refusal in
          self?.refused = refusal
          self?.reset()
        })
    } else if changed || stream == nil {
      // Unix dispatch is unary. Use the revision already published by the history poller.
      stream?.cancel()
      stream = Task { [weak self, client, retry] in
        while !Task.isCancelled {
          do {
            let raw = try await client.call(method: "orchestration.workerDockRead", params: params)
            if !Task.isCancelled { self?.accept(raw) }
            return
          } catch {
            guard !Task.isCancelled else { return }
            self?.reset()
            if WorkerSubscription.refused((error as? OrcaRpcError)?.situation) {
              self?.refused = true
              return
            }
            do { try await Task.sleep(for: retry) } catch { return }
          }
        }
      }
    }
  }

  @discardableResult
  func accept(_ raw: JSONValue) -> Bool {
    guard let snapshot = WorkerDockSnapshot(raw) else {
      reset()
      return false
    }
    guard snapshot.revision >= (revision ?? 0), snapshot != latest else { return true }
    window?.cancel()
    latest = snapshot
    revision = snapshot.revision
    available = !snapshot.unavailable && !snapshot.expired
    let current = snapshot.currentRows(cached: rows)
    if current != rows { rows = current }
    let other = available ? snapshot.elsewhere : []
    if elsewhere != other { elsewhere = other }
    guard available, current.count < snapshot.identities.count else { return true }
    // A large dock may send all identities but only one detail window.
    window = Task { [weak self, client, party] in
      var missing = Set(snapshot.identities.map(\.id)).subtracting(current.map(\.id))
      while let anchor = missing.first, !Task.isCancelled {
        guard
          let raw = try? await client.call(
            method: "orchestration.workerDockRead",
            params: [
              "party": .string(party), "revision": .int(Int64(snapshot.revision)),
              "includeRows": true, "currentOnly": true, "anchor": .string(anchor)
            ]),
          let page = WorkerDockSnapshot(raw), page.revision == snapshot.revision,
          !page.expired, !page.unavailable, !Task.isCancelled, let self,
          self.revision == page.revision, page.rows.contains(where: { $0.id == anchor })
        else { return }
        missing.subtract(page.rows.map(\.id))
        self.rows = snapshot.currentRows(cached: self.rows + page.rows)
      }
    }
    return true
  }

  private func reset() {
    window?.cancel()
    window = nil
    latest = nil
    revision = nil
    available = false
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
  }
}
