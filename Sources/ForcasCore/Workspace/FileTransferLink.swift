import Foundation
import OrcaProtocol

/// Tasks that wait for something to change. A cancelled one stops waiting at once.
@MainActor
final class ChangeWaiters {
  private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]

  /// Can also return without a change. Look again at what you waited for.
  func wait() async {
    let id = UUID()
    await withTaskCancellationHandler {
      await withCheckedContinuation { waiting[id] = $0 }
    } onCancel: {
      Task { @MainActor in self.waiting.removeValue(forKey: id)?.resume() }
    }
  }

  func wake() {
    let all = waiting.values
    waiting = [:]
    for one in all { one.resume() }
  }
}

/// Two files move at a time on one host. Orca takes no more staged uploads on one connection.
@MainActor
final class TransferSlots {
  private var free = 2
  private var queue: [(id: UUID, next: CheckedContinuation<Bool, Never>)] = []

  /// First come, first served.
  func take() async throws {
    if free > 0 {
      free -= 1
      return
    }
    let id = UUID()
    let isMine = await withTaskCancellationHandler {
      await withCheckedContinuation { queue.append((id, $0)) }
    } onCancel: {
      Task { @MainActor in self.leave(id) }
    }
    guard isMine else { throw CancellationError() }
  }

  /// A second place for a transfer that has one. Nobody waits while a place is free.
  func takeSpare() -> Bool {
    guard free > 0 else { return false }
    free -= 1
    return true
  }

  func give() {
    if queue.isEmpty { free += 1 } else { queue.removeFirst().next.resume(returning: true) }
  }

  private func leave(_ id: UUID) {
    guard let place = queue.firstIndex(where: { $0.id == id }) else { return }
    queue.remove(at: place).next.resume(returning: false)
  }
}

/// The connection that carries files to one host.
///
/// It is never the one the chats use. One write that takes over eight seconds closes a whole connection,
/// and on a slow line a piece of a file can take that long.
@MainActor
final class TransferLink {
  struct Line: Sendable {
    let number: Int
    let client: any OrcaStreamingRpcTransport
    let capabilities: OrcaHostCapabilities
  }

  /// The newest way to the host.
  var dial: @MainActor () -> any OrcaStreamingRpcTransport
  /// How long a transfer waits for a host that is gone.
  private let patience: Duration
  private let backoff: ReconnectBackoff
  private var line: Line?
  private var count = 0
  private var attempt: Task<Void, Never>?
  private var failed = false
  private let changes = ChangeWaiters()

  init(
    patience: Duration, backoff: ReconnectBackoff,
    dial: @escaping @MainActor () -> any OrcaStreamingRpcTransport
  ) {
    self.patience = patience
    self.backoff = backoff
    self.dial = dial
  }

  /// The connection there is, or a new one.
  /// - Parameter broken: The one a call was just lost on. The first to say so replaces it for everybody.
  func open(insteadOf broken: Line? = nil) async throws -> Line {
    if let broken, broken.number == line?.number { hangUp() }
    while true {
      try Task.checkCancellation()
      if let line { return line }
      if attempt == nil {
        failed = false
        attempt = Task { await connect() }
      }
      await changes.wait()
      if line == nil, failed { throw OrcaTransferProblem.disconnected }
    }
  }

  /// Whoever still waits gets `.disconnected`. The next `open` dials again.
  func close() {
    attempt?.cancel()
    attempt = nil
    failed = true
    hangUp()
    changes.wake()
  }

  private func hangUp() {
    guard let old = line?.client else { return }
    line = nil
    Task { await old.disconnect() }
  }

  private func connect() async {
    let end = ContinuousClock.now + patience
    var backoff = backoff
    while !Task.isCancelled {
      let client = dial()
      do {
        try await client.connect()
        let status = try await client.call(method: "status.get", timeoutSeconds: 5)
        try Task.checkCancellation()
        count += 1
        line = Line(number: count, client: client, capabilities: OrcaHostCapabilities(status: status))
        break
      } catch {
        await client.disconnect()
        guard !Task.isCancelled else { return }
        let rest = ContinuousClock.now.duration(to: end)
        guard rest > .zero else {
          failed = true
          break
        }
        // The last try comes when the time is up, however long the pauses have grown.
        try? await Task.sleep(for: min(rest, .seconds(backoff.nextDelaySeconds())))
      }
    }
    // A cancelled attempt has been replaced or given up by `close`.
    guard !Task.isCancelled else { return }
    attempt = nil
    changes.wake()
  }
}

/// A hidden file that a large upload writes beside its final name, on the host.
struct TransferLeftover: Hashable, Sendable {
  let host: String
  let workspace: OrcaWorkspace.Key
  let path: [String]

  init(host: String, workspace: OrcaWorkspace.Key, path: [String]) {
    self.host = host
    self.workspace = workspace
    self.path = path
  }

  init?(_ saved: String) {
    guard let parts = try? JSONDecoder().decode([String].self, from: Data(saved.utf8)), parts.count > 3,
      parts.last?.hasPrefix(OrcaFileTransfer.temporaryPrefix) == true
    else { return nil }
    self.init(host: parts[0], workspace: .init(host: parts[1], worktree: parts[2]), path: Array(parts[3...]))
  }

  var saved: String? {
    let parts = [host, workspace.host, workspace.worktree] + path
    return (try? JSONEncoder().encode(parts)).map { String(decoding: $0, as: UTF8.self) }
  }
}

/// Remembers those files until they are gone, also when Forcas quits first.
@MainActor
final class TransferLeftovers {
  private static let key = "transfers.leftovers"
  private let preferences: any PreferencesStoring
  private var all: Set<TransferLeftover>
  /// An upload still writes these.
  private var inUse = Set<TransferLeftover>()

  init(_ preferences: any PreferencesStoring) {
    self.preferences = preferences
    all = Set((preferences.stringArray(forKey: Self.key) ?? []).compactMap(TransferLeftover.init))
  }

  func begin(_ file: TransferLeftover) {
    all.insert(file)
    inUse.insert(file)
    save()
  }

  /// - Parameter isGone: It became the finished file.
  func end(_ file: TransferLeftover, isGone: Bool) {
    inUse.remove(file)
    if isGone { forget(file) }
  }

  func forget(_ file: TransferLeftover) {
    if all.remove(file) != nil { save() }
  }

  func waiting(on host: String) -> [TransferLeftover] {
    all.filter { $0.host == host && !inUse.contains($0) }
  }

  private func save() { preferences.save(all.compactMap(\.saved).sorted(), key: Self.key) }
}

/// One host's connection, places and names in use, shared by its transfers.
@MainActor
final class TransferHost {
  let id: String
  let link: TransferLink
  let slots = TransferSlots()
  let leftovers: TransferLeftovers
  let pause: Duration
  /// Names that a running upload has chosen but not created.
  private var claimed = Set<String>()
  private var sweeping: Task<Void, Never>?

  init(id: String, link: TransferLink, leftovers: TransferLeftovers, pause: Duration) {
    self.id = id
    self.link = link
    self.leftovers = leftovers
    self.pause = pause
  }

  func claim(_ path: [String], in workspace: OrcaWorkspace.Key) -> Bool {
    claimed.insert(Self.key(path, workspace)).inserted
  }

  func release(_ path: [String], in workspace: OrcaWorkspace.Key) {
    claimed.remove(Self.key(path, workspace))
  }

  private static func key(_ path: [String], _ workspace: OrcaWorkspace.Key) -> String {
    ([workspace.selector] + path.map(TransferName.key)).joined(separator: "/")
  }

  /// Works through files, two at a time while no other transfer waits for the second place. The first
  /// failure stops both.
  func each(_ files: [Int], _ work: @escaping @MainActor (Int) async throws -> Void) async throws {
    var rest = files[...]
    try await withThrowingTaskGroup(of: Void.self) { group in
      var running = 0
      var failure: (any Error)?
      while true {
        while failure == nil, running < 2, let next = rest.first, running == 0 || slots.takeSpare() {
          rest.removeFirst()
          running += 1
          group.addTask { try await work(next) }
        }
        guard let result = await group.nextResult() else { break }
        running -= 1
        if running == 1 { slots.give() }
        if case .failure(let error) = result, failure == nil {
          failure = error
          group.cancelAll()
        }
      }
      if let failure { throw failure }
    }
  }

  /// Runs one step, and again on a new connection when its answer was lost.
  /// - Parameters:
  ///   - progress: Grows with everything a repeat does not have to do again.
  ///   - step: Has to be safe to repeat. It hears whether this is a repeat.
  func steady<Value: Sendable>(
    in workspace: OrcaWorkspace.Key, progress: @MainActor () async -> Int64 = { 0 },
    _ step: @MainActor (OrcaFileTransfer, Bool) async throws -> Value
  ) async throws -> Value {
    var broken: TransferLink.Line?
    var losses = 0
    var reached = await progress()
    while true {
      let line = try await link.open(insteadOf: broken)
      let transfer = OrcaFileTransfer(line.client, workspace: workspace, capabilities: line.capabilities)
      do { return try await step(transfer, broken != nil) } catch OrcaTransferProblem.disconnected {
        broken = line
        let now = await progress()
        // A bad line may break often. One that never gets anything through would go on forever.
        losses = now > reached ? 1 : losses + 1
        reached = now
        guard losses < 5 else { throw OrcaTransferProblem.disconnected }
      }
    }
  }

  /// Deletes the hidden files of uploads that did not finish.
  func sweep() async {
    if let sweeping { return await sweeping.value }
    let task = Task {
      while let file = leftovers.waiting(on: id).first {
        guard let line = try? await link.open() else { return }
        let transfer = OrcaFileTransfer(
          line.client, workspace: file.workspace, capabilities: line.capabilities)
        do { try await transfer.delete(file.path) } catch OrcaTransferProblem.disconnected { return } catch {}
        // Whatever else the host answered, asking again would not change it.
        leftovers.forget(file)
      }
    }
    sweeping = task
    await task.value
    sweeping = nil
  }
}
