import Foundation
import Observation
import OrcaProtocol

/// A single visible session. Host notices replace reads on new rows, not the open-dispatch poll.
@MainActor
@Observable
public final class SessionWorkersFeed {
  public private(set) var workers: [SessionWorker] = []
  @ObservationIgnored private var notices = false
  @ObservationIgnored private var reread = false
  @ObservationIgnored private var stopped = false
  @ObservationIgnored private var read: Task<Void, Never>?
  @ObservationIgnored private var timer: Task<Void, Never>?
  @ObservationIgnored private let client: any OrcaUnaryRpcTransport
  @ObservationIgnored private let session: String
  @ObservationIgnored private let interval: Duration

  init(session: String, client: any OrcaUnaryRpcTransport, interval: Duration = .seconds(3)) {
    self.session = session
    self.client = client
    self.interval = interval
  }

  /// Goes on where a visit to the same chat stops.
  convenience init(continuing last: SessionWorkersFeed, client: any OrcaUnaryRpcTransport) {
    self.init(session: last.session, client: client)
    workers = last.workers
    refresh()
  }

  func refresh(newRow: Bool = false) {
    guard !stopped, !newRow || !notices else { return }
    timer?.cancel()
    timer = nil
    guard read == nil else {
      reread = true
      return
    }
    read = Task { [weak self, session, client] in
      guard !Task.isCancelled else { return }
      do {
        let result = try await client.call(
          method: "orchestration.sessionWorkers", params: ["session": .string(session)], timeoutSeconds: 8)
        guard !Task.isCancelled, let self else { return }
        if let roster = SessionWorkers(result) {
          self.notices = roster.workerNotices && client is any OrcaStreamingRpcTransport
          if self.workers != roster.workers { self.workers = roster.workers }
        }
      } catch {
        guard !Task.isCancelled, let self else { return }
        if WorkerSubscription.refused((error as? OrcaRpcError)?.situation) {
          self.stop()
          return
        }
      }
      guard let self, !Task.isCancelled, !self.stopped else { return }
      self.read = nil
      if self.reread {
        self.reread = false
        self.refresh()
      } else if self.workers.contains(where: \.running) {
        self.timer = Task { [weak self, interval = self.interval] in
          do { try await Task.sleep(for: interval) } catch { return }
          self?.refresh()
        }
      }
    }
  }

  func stop() {
    stopped = true
    timer?.cancel()
    read?.cancel()
    timer = nil
    read = nil
    workers = []
  }

  deinit {
    timer?.cancel()
    read?.cancel()
  }
}
