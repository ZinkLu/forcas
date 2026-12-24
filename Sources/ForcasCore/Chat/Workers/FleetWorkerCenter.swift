import Foundation
import Observation
import OrcaProtocol

/// The Workers at work on every connected host, for the number on the notch. A host is read when it
/// connects, shortly after it reports a change, and at an interval: a Worker that starts to wait for a
/// permission may change no record. None of this depends on a visible window.
@MainActor
@Observable
public final class FleetWorkerCenter {
  struct Pace {
    var busy: Duration = .seconds(5)
    var idle: Duration = .seconds(45)
    var settle: Duration = .milliseconds(250)
  }

  /// In terminals and in chats.
  public internal(set) var running = 0
  /// Those in chats. Only VoiceOver tells them apart.
  public internal(set) var inChats = 0

  @ObservationIgnored private var hosts: [String: HostFleet] = [:]
  @ObservationIgnored private var order: [String] = []
  @ObservationIgnored private let pace: Pace

  init(pace: Pace = Pace()) { self.pace = pace }

  /// Takes the hosts that answer now. One that is gone, or came back on a new connection, loses its number.
  func follow(_ sources: [WorkspaceSource]) {
    let connected = sources.filter { $0.available && $0.session.connectionStatus.isConnected }
    order = connected.map(\.id)
    let live = Dictionary(uniqueKeysWithValues: connected.map { ($0.id, $0.session) })
    for (id, host) in hosts where live[id]?.connectionID != host.epoch {
      host.stop()
      hosts[id] = nil
    }
    for (id, session) in live where hosts[id] == nil {
      guard let client = session.transport else { continue }
      let host = HostFleet(client, epoch: session.connectionID, pace: pace) { [weak self] in self?.count() }
      hosts[id] = host
      host.read(after: .zero)
    }
    count()
  }

  /// The host reported a change. Orca groups its writes, and a short wait groups its reports.
  func changed(on id: String) { hosts[id]?.read(after: pace.settle) }

  func stop() {
    for host in hosts.values { host.stop() }
    hosts = [:]
    order = []
    count()
  }

  private func count() {
    let rows = FleetWorker.merge(order.compactMap { hosts[$0]?.rows }).filter(\.isRunning)
    if running != rows.count { running = rows.count }
    let chats = rows.filter(\.isChat).count
    if inChats != chats { inChats = chats }
  }
}

/// One connection of one host.
@MainActor
private final class HostFleet {
  let epoch: UUID
  private(set) var rows: [FleetWorker] = []
  private let client: any OrcaUnaryRpcTransport
  private let pace: FleetWorkerCenter.Pace
  private let changed: () -> Void
  private var task: Task<Void, Never>?
  private var due: ContinuousClock.Instant?
  private var again = false
  private var stopped = false

  init(
    _ client: any OrcaUnaryRpcTransport, epoch: UUID, pace: FleetWorkerCenter.Pace,
    changed: @escaping () -> Void
  ) {
    self.client = client
    self.epoch = epoch
    self.pace = pace
    self.changed = changed
  }

  /// Never later than a read that already waits, so a busy host cannot put it off forever.
  func read(after delay: Duration) {
    guard !stopped else { return }
    let time = ContinuousClock.now + delay
    if let due, due <= time { return }
    guard task == nil || due != nil else {
      again = true
      return
    }
    task?.cancel()
    due = time
    task = Task { [weak self] in
      if delay > .zero { do { try await Task.sleep(until: time) } catch { return } }
      await self?.read()
    }
  }

  private func read() async {
    due = nil
    do {
      let found = try await WorkerClient(client).fleet()
      guard !Task.isCancelled else { return }
      rows = found
      changed()
    } catch {
      guard !Task.isCancelled else { return }
      // It does not know the method, or may not answer it. That holds until the next connection.
      if WorkerSubscription.refused((error as? OrcaRpcError)?.situation) {
        rows = []
        changed()
        stop()
        return
      }
    }
    task = nil
    let next = again ? pace.settle : rows.contains(where: \.isRunning) ? pace.busy : pace.idle
    again = false
    read(after: next)
  }

  func stop() {
    stopped = true
    task?.cancel()
    task = nil
    due = nil
  }
}
