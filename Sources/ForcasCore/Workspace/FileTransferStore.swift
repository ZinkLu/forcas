import Foundation
import Observation
import OrcaProtocol

/// One folder tree on a paired host, and the way to it for files.
struct TransferPlace: Sendable {
  /// The host's own identity. Its address can change.
  let host: String
  let workspace: OrcaWorkspace.Key
  let dial: @MainActor () -> any OrcaStreamingRpcTransport
  /// The copy that a preview keeps of one version of a file.
  var preview: @Sendable (_ path: [String], _ revision: String, _ size: Int64) async -> URL? = { _, _, _ in
    nil
  }
}

/// One upload or download, as the strip below the files shows it.
@MainActor
@Observable
public final class FileTransfer: Identifiable {
  public enum State: Equatable, Sendable {
    /// Waits for a free place.
    case queued
    /// Counts files, looks for free names, and makes folders.
    case preparing
    case running
    /// The host or this Mac puts the finished file in its place. That can't be stopped.
    case finishing
    case done
    case failed(OrcaTransferProblem)
    case cancelled
  }

  public nonisolated let id = UUID()
  /// The identity of the host at the other end.
  public let host: String
  public let isUpload: Bool
  /// The name, or how many there are.
  public let title: String
  public internal(set) var state = State.queued {
    didSet { if state != oldValue { changes.wake() } }
  }
  /// Nil until something can move. 99 until the file is in its place.
  public private(set) var percent: Int?
  public internal(set) var skippedLinks = 0
  /// Where a finished download lies.
  public internal(set) var file: URL?
  /// What an upload added, as paths on the host.
  public internal(set) var added: [[String]] = []
  @ObservationIgnored private let changes = ChangeWaiters()

  init(host: String, isUpload: Bool, title: String) {
    self.host = host
    self.isUpload = isUpload
    self.title = title
  }

  func show(_ fraction: Double) {
    let next = min(99, max(0, Int(fraction * 100)))
    if percent != next { percent = next }
  }

  /// Called from the work itself. A cancelled row stays cancelled.
  func enter(_ next: State) throws {
    try Task.checkCancellation()
    state = next
  }

  func restart() {
    state = .queued
    percent = nil
  }

  func finish() {
    percent = 100
    state = .done
  }

  public var canCancel: Bool { [.queued, .preparing, .running].contains(state) }
  public var canRetry: Bool { problem?.canRetry == true }
  var isActive: Bool { canCancel || state == .finishing }

  public var problem: OrcaTransferProblem? {
    if case .failed(let problem) = state { return problem }
    return nil
  }

  /// The second line.
  public var note: String? {
    if let problem { return problem.text(uploading: isUpload) }
    return state == .done && isUpload ? skipped : nil
  }

  /// For the tooltip: the host's own sentence, or what a download left out.
  public var detail: String? {
    if case .other(let detail)? = problem { return detail }
    return state == .done && !isUpload ? skipped : nil
  }

  private var skipped: String? {
    guard skippedLinks > 0 else { return nil }
    return skippedLinks == 1 ? "1 link skipped" : "\(skippedLinks) links skipped"
  }

  /// Waits for the end, for a drag that promised this file to another app.
  /// - Throws: `CocoaError.userCancelled` after a cancel, or the reason of a failure.
  public func finished() async throws -> URL {
    while isActive {
      await changes.wait()
      try Task.checkCancellation()
    }
    if let problem { throw problem }
    guard state == .done, let file else { throw CocoaError(.userCancelled) }
    return file
  }
}

/// Every upload and download, one queue for each host.
///
/// They belong to the host and not to what is on screen, so closing the drawer or going to another chat
/// or project changes nothing here.
@MainActor
@Observable
public final class FileTransferStore {
  struct Timing {
    var patience: Duration = .seconds(30)
    var backoff = ReconnectBackoff()
    /// Between two looks at something the host is still busy with.
    var pause: Duration = .seconds(2)
    var doneUpload: Duration = .seconds(2)
    var doneDownload: Duration = .seconds(8)
  }

  public private(set) var rows: [FileTransfer] = []
  /// An upload ended, and the folder on the host may hold something new.
  @ObservationIgnored var onArrival: ((TransferPlace) -> Void)?
  @ObservationIgnored private let timing: Timing
  @ObservationIgnored private let leftovers: TransferLeftovers
  @ObservationIgnored private var hosts: [String: TransferHost] = [:]
  @ObservationIgnored private(set) var jobs: [UUID: (job: any TransferJob, place: TransferPlace)] = [:]
  @ObservationIgnored private var tasks: [UUID: Task<Void, Never>] = [:]
  @ObservationIgnored private var leaving: [UUID: Task<Void, Never>] = [:]
  /// The pointer rests on these.
  @ObservationIgnored private var held = Set<UUID>()

  init(preferences: any PreferencesStoring, timing: Timing = Timing()) {
    self.timing = timing
    leftovers = TransferLeftovers(preferences)
  }

  public func rows(on host: String) -> [FileTransfer] { rows.filter { $0.host == host } }

  @discardableResult
  func upload(_ urls: [URL], to folder: [String], in place: TransferPlace) -> FileTransfer {
    let areFiles = urls.allSatisfy { !$0.hasDirectoryPath }
    let row = FileTransfer(
      host: place.host, isUpload: true,
      title: urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) \(areFiles ? "files" : "items")")
    add(row, UploadJob(urls, to: folder, in: place, host: host(place.host, dial: place.dial)), place)
    return row
  }

  @discardableResult
  func download(
    _ path: [String], isFolder: Bool, from place: TransferPlace, to destination: DownloadDestination
  ) -> FileTransfer {
    let row = FileTransfer(
      host: place.host, isUpload: false, title: TransferName.safe(path.last ?? ""))
    let host = host(place.host, dial: place.dial)
    add(row, DownloadJob(path, isFolder: isFolder, from: place, to: destination, host: host), place)
    return row
  }

  public func cancel(_ row: FileTransfer) {
    guard row.canCancel, rows.contains(where: { $0 === row }) else { return }
    remove(row)
  }

  /// Does what is still missing. Finished files stay as they are.
  public func retry(_ row: FileTransfer) {
    guard row.canRetry, let work = jobs[row.id] else { return }
    row.restart()
    start(row, work.job, work.place)
  }

  /// Takes a finished or failed row away.
  public func dismiss(_ row: FileTransfer) {
    if !row.isActive { remove(row) }
  }

  /// A finished row stays for as long as the pointer rests on it, also when the pointer was there first.
  public func hold(_ row: FileTransfer, _ isHeld: Bool) {
    guard rows.contains(where: { $0 === row }) else { return }
    leaving.removeValue(forKey: row.id)?.cancel()
    if isHeld {
      held.insert(row.id)
    } else {
      held.remove(row.id)
      leave(row)
    }
  }

  // MARK: - Hosts

  private func host(
    _ id: String, dial: @escaping @MainActor () -> any OrcaStreamingRpcTransport
  ) -> TransferHost {
    if let known = hosts[id] {
      known.link.dial = dial
      return known
    }
    let next = TransferHost(
      id: id, link: TransferLink(patience: timing.patience, backoff: timing.backoff, dial: dial),
      leftovers: leftovers, pause: timing.pause)
    hosts[id] = next
    return next
  }

  /// A host is there again. Deletes the hidden files that uploads could not delete when it left.
  func clean(_ id: String, dial: @escaping @MainActor () -> any OrcaStreamingRpcTransport) async {
    guard !leftovers.waiting(on: id).isEmpty else { return }
    let host = host(id, dial: dial)
    await host.sweep()
    closeIfIdle(host)
  }

  /// Hosts that Orca no longer lists take their transfers with them.
  func keep(only known: Set<String>) {
    for row in rows where !known.contains(row.host) { remove(row) }
    for (id, host) in hosts where !known.contains(id) {
      host.link.close()
      hosts[id] = nil
    }
  }

  func stop() {
    for row in rows { remove(row) }
    for host in hosts.values { host.link.close() }
    hosts = [:]
  }

  private func closeIfIdle(_ host: TransferHost) {
    if !rows.contains(where: { $0.host == host.id && $0.isActive }) { host.link.close() }
  }

  // MARK: - Rows

  private func add(_ row: FileTransfer, _ job: any TransferJob, _ place: TransferPlace) {
    rows.append(row)
    jobs[row.id] = (job, place)
    start(row, job, place)
  }

  private func remove(_ row: FileTransfer) {
    leaving.removeValue(forKey: row.id)?.cancel()
    held.remove(row.id)
    rows.removeAll { $0 === row }
    let work = jobs.removeValue(forKey: row.id)
    if row.state != .done { row.state = .cancelled }
    // A run that still winds down cleans up behind itself.
    if let task = tasks[row.id] { task.cancel() } else { work?.job.discard() }
  }

  private func start(_ row: FileTransfer, _ job: any TransferJob, _ place: TransferPlace) {
    let host = host(place.host, dial: place.dial)
    tasks[row.id] = Task { [weak self] in
      do {
        try await host.slots.take()
        defer { host.slots.give() }
        try row.enter(.preparing)
        try await job.run(for: row)
        row.finish()
      } catch {
        if row.state != .cancelled { row.state = .failed(OrcaTransferProblem(error)) }
      }
      if row.state == .cancelled { job.discard() }
      guard let self else { return }
      tasks[row.id] = nil
      if row.state == .done {
        jobs[row.id] = nil
        leave(row)
      }
      if row.isUpload { onArrival?(place) }
      // A host that was removed gets no new connection.
      guard hosts[host.id] === host else { return }
      await host.sweep()
      closeIfIdle(host)
    }
  }

  private func leave(_ row: FileTransfer) {
    guard row.state == .done, !held.contains(row.id) else { return }
    let time = row.isUpload && row.note == nil ? timing.doneUpload : timing.doneDownload
    leaving[row.id] = Task { [weak self] in
      try? await Task.sleep(for: time)
      if !Task.isCancelled { self?.remove(row) }
    }
  }
}
