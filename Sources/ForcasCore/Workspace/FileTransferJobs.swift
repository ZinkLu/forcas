import Foundation
import OrcaProtocol

/// The work behind one row. It can run again after a failure, and then does only what is missing.
@MainActor
protocol TransferJob: AnyObject {
  func run(for row: FileTransfer) async throws
  /// Removes what an unfinished run left on this Mac.
  func discard()
}

/// Sends files and folders from this Mac into one folder on a host.
@MainActor
final class UploadJob: TransferJob {
  private let urls: [URL]
  private let folder: [String]
  private let place: TransferPlace
  private let host: TransferHost
  private var survey = UploadSurvey()
  private var isMeasured = false
  /// The path of each item on the host, by its place in the survey. Most keep their own name.
  private var paths: [Int: [String]] = [:]
  private var claims: [[String]] = []
  private var asked = Set<Int>()
  private var made = Set<Int>()
  private var sent = Set<Int>()
  /// The size a file had when the answer to its last step was lost. It may be on the host.
  private var unheard: [Int: Int64] = [:]
  private var sizes: [Int: Int64] = [:]
  private var moving: [Int: Int64] = [:]
  private var total: Int64 = 0
  private var done: Int64 = 0
  private var files = 0

  init(_ urls: [URL], to folder: [String], in place: TransferPlace, host: TransferHost) {
    self.urls = urls
    self.folder = folder
    self.place = place
    self.host = host
  }

  func discard() {}

  func run(for row: FileTransfer) async throws {
    defer {
      for path in claims { host.release(path, in: place.workspace) }
      claims = []
      moving = [:]
    }
    try await measure()
    row.skippedLinks = survey.links
    try await host.steady(in: place.workspace) { transfer, _ in
      guard transfer.canWrite else { throw OrcaTransferProblem.needsUpdate }
    }
    let roots = survey.items.indices.filter { survey.items[$0].parent == nil }
    try await choosePaths(for: roots.filter { paths[$0] == nil })
    for index in survey.items.indices where survey.items[index].size == nil { try await makeFolder(index) }
    try row.enter(.running)
    show(on: row)
    let rest = survey.items.indices.filter { survey.items[$0].size != nil && !sent.contains($0) }
    try await host.each(rest) { [self] in try await send($0, for: row) }
    row.added = roots.compactMap { paths[$0] }
  }

  private func measure() async throws {
    guard !isMeasured else { return }
    do { survey = try await UploadSurvey.read(urls) } catch let error where !(error is CancellationError) {
      throw OrcaTransferProblem(error)
    }
    isMeasured = true
    total = survey.bytes
    for (index, item) in survey.items.enumerated() { sizes[index] = item.size }
    files = sizes.count
  }

  // MARK: - Names

  private func parent(of index: Int) -> [String] {
    guard let parent = survey.items[index].parent else { return folder }
    return path(of: parent)
  }

  private func path(of index: Int) -> [String] {
    paths[index] ?? parent(of: index) + [survey.items[index].name]
  }

  /// Takes the first name nobody uses: `a.md`, `a copy.md`, `a copy 2.md`. The host is asked about ten at once.
  private func choosePaths(for indices: [Int], from first: Int = 0) async throws {
    guard !indices.isEmpty else { return }
    guard first < 100 else { throw OrcaTransferProblem.nameTaken }
    let options = indices.map { index in
      let folder = parent(of: index)
      let name = survey.items[index].name
      return (first..<first + 10).map { folder + [TransferName.candidate(name, $0)] }
    }
    let taken = try await host.steady(in: place.workspace) { transfer, _ in
      try await transfer.taken(options.flatMap { $0 })
    }
    var rest: [Int] = []
    for (row, index) in indices.enumerated() {
      let free = options[row].indices.first {
        !taken[row * 10 + $0] && host.claim(options[row][$0], in: place.workspace)
      }
      guard let free else {
        rest.append(index)
        continue
      }
      paths[index] = options[row][free]
      claims.append(options[row][free])
    }
    try await choosePaths(for: rest, from: first + 10)
  }

  private func makeFolder(_ index: Int) async throws {
    while !made.contains(index) {
      let path = path(of: index)
      let isAsked = !asked.insert(index).inserted
      do {
        try await host.steady(in: place.workspace) { transfer, isRepeat in
          do { try await transfer.makeFolder(path) } catch OrcaTransferProblem.nameTaken
            where isRepeat || isAsked
          {
            // An earlier request went through, and only its answer was lost.
          }
        }
        paths[index] = path
        made.insert(index)
      } catch OrcaTransferProblem.nameTaken {
        asked.remove(index)
        try await choosePaths(for: [index])
      }
    }
  }

  // MARK: - Files

  private func send(_ index: Int, for row: FileTransfer) async throws {
    while !sent.contains(index) {
      do {
        try await host.steady(in: place.workspace) { [self] transfer, _ in
          try await attempt(index, with: transfer, for: row)
        }
        sent.insert(index)
        done += sizes[index] ?? 0
        moving[index] = nil
      } catch OrcaTransferProblem.nameTaken where unheard[index] == nil {
        // Somebody was faster, or the host's disk takes two of these names for one.
        try await choosePaths(for: [index])
      } catch OrcaTransferProblem.nameTaken {
        // The earlier upload may have finished late. The next attempt looks for it once more.
        let size = unheard.removeValue(forKey: index)
        if let size, try await isThere(index, size: size) { unheard[index] = size }
      } catch OrcaTransferProblem.busy {
        // Other clients hold every place this host has for uploads.
        if done == 0, moving.values.allSatisfy({ $0 == 0 }) { try row.enter(.queued) }
        try await Task.sleep(for: host.pause)
        try row.enter(.running)
      }
      show(on: row)
    }
  }

  private func isThere(_ index: Int, size: Int64) async throws -> Bool {
    let path = path(of: index)
    return try await host.steady(in: place.workspace) { [pause = host.pause] transfer, _ in
      try await transfer.arrived(path, size: size, pause: pause)
    }
  }

  private func attempt(_ index: Int, with transfer: OrcaFileTransfer, for row: FileTransfer) async throws {
    let path = path(of: index)
    if let size = unheard[index], try await transfer.arrived(path, size: size, pause: host.pause) { return }
    let source = try await Self.open(survey.items[index].url)
    guard source.size <= UploadLimit.file else { throw OrcaTransferProblem.tooLarge }
    total += source.size - (sizes[index] ?? 0)
    sizes[index] = source.size
    moving[index] = 0
    show(on: row)
    let temporary = OrcaFileTransfer.temporary(beside: path)
    let leftover =
      transfer.stages(source.size)
      ? nil : TransferLeftover(host: host.id, workspace: place.workspace, path: temporary)
    if let leftover {
      // An attempt that failed left its own hidden file. Several of a large one could fill the disk.
      await host.sweep()
      host.leftovers.begin(leftover)
    }
    do {
      try await transfer.upload(source, to: path, temporary: temporary) { [weak self, weak row] bytes in
        Task { @MainActor in
          guard let self, let row, self.moving[index] != nil else { return }
          self.moving[index] = bytes
          self.show(on: row)
        }
      }
      if let leftover { host.leftovers.end(leftover, isGone: true) }
    } catch {
      if let leftover { host.leftovers.end(leftover, isGone: false) }
      guard error is OrcaUploadUnconfirmed else { throw error }
      unheard[index] = source.size
      throw OrcaTransferProblem.disconnected
    }
  }

  private nonisolated static func open(_ url: URL) async throws -> LocalUploadSource { try .init(url) }

  private func show(on row: FileTransfer) {
    guard row.state == .running || row.state == .finishing else { return }
    let moved = done + moving.values.reduce(0, +)
    row.show(total > 0 ? Double(moved) / Double(total) : 0)
    // Nothing is left but the host's last answers.
    row.state = moved >= total && sent.count + moving.count == files ? .finishing : .running
  }
}

/// Fetches one file or folder from a host.
@MainActor
final class DownloadJob: TransferJob {
  private struct Node: Sendable {
    let remote: [String]
    /// Below the stage. Never leads out of it.
    let local: [String]
    let isFolder: Bool
  }

  private struct Part: Sendable {
    let download: OrcaDownload
    let file: LandingFile
  }

  private let path: [String]
  private let isFolder: Bool
  private let place: TransferPlace
  private let destination: DownloadDestination
  private let host: TransferHost
  private var nodes: [Node] = []
  private var links = 0
  /// Where unfinished files lie. macOS chooses the place, and can refuse to list the folder around it.
  private(set) var stage: URL?
  private var parts: [Int: Part] = [:]
  private var fractions: [Int: Double] = [:]
  private var complete = Set<Int>()
  private var files = 0

  init(
    _ path: [String], isFolder: Bool, from place: TransferPlace, to destination: DownloadDestination,
    host: TransferHost
  ) {
    self.path = path
    self.isFolder = isFolder
    self.place = place
    self.destination = destination
    self.host = host
  }

  func discard() {
    parts = [:]
    guard let stage else { return }
    self.stage = nil
    Task.detached { try? FileManager.default.removeItem(at: stage) }
  }

  func run(for row: FileTransfer) async throws {
    if nodes.isEmpty {
      nodes = try await list()
      files = nodes.count { !$0.isFolder }
    }
    row.skippedLinks = links
    let stage = try await prepareStage()
    try row.enter(.running)
    show(on: row)
    let rest = nodes.indices.filter { !nodes[$0].isFolder && !complete.contains($0) }
    try await host.each(rest) { [self] in try await fetch($0, into: stage, for: row) }
    try row.enter(.finishing)
    let name = nodes[0].local[0]
    row.file = try await destination.settle(stage.appendingPathComponent(name), named: name)
    discard()
  }

  /// Everything is listed first, so that a folder arrives whole or not at all.
  private func list() async throws -> [Node] {
    let name = TransferName.safe(path.last ?? "")
    var found = [Node(remote: path, local: [name], isFolder: isFolder)]
    var next = 0
    links = 0
    while next < found.count {
      let folder = found[next]
      next += 1
      guard folder.isFolder else { continue }
      let entries = try await host.steady(in: place.workspace) { transfer, _ in
        try await transfer.list(folder.remote)
      }
      var taken = Set<String>()
      for entry in entries {
        guard !entry.symlink else {
          links += 1
          continue
        }
        let name = TransferName.claim(TransferName.safe(entry.name), in: &taken)
        found.append(
          Node(remote: folder.remote + [entry.name], local: folder.local + [name], isFolder: entry.directory))
      }
    }
    return found
  }

  private func prepareStage() async throws -> URL {
    if let stage { return stage }
    let next = try await destination.makeStage()
    let folders = nodes.filter(\.isFolder).map { Self.url($0, in: next) }
    try await Self.makeFolders(folders, in: next)
    stage = next
    return next
  }

  private nonisolated static func makeFolders(_ folders: [URL], in stage: URL) async throws {
    do {
      for folder in folders {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        Quarantine.mark(folder)
      }
    } catch {
      try? FileManager.default.removeItem(at: stage)
      throw error is CancellationError ? error : OrcaTransferProblem(error)
    }
  }

  private nonisolated static func url(_ node: Node, in stage: URL) -> URL {
    node.local.reduce(stage) { $0.appendingPathComponent($1) }
  }

  // MARK: - Files

  private func fetch(_ index: Int, into stage: URL, for row: FileTransfer) async throws {
    let target = Self.url(nodes[index], in: stage)
    do {
      try await host.steady(
        in: place.workspace, progress: { [self] in await parts[index]?.download.received ?? 0 },
        { [self] transfer, _ in try await attempt(index, into: target, with: transfer, for: row) })
    } catch OrcaTransferProblem.changed {
      // These pieces belong to a version that is gone.
      parts[index] = nil
      fractions[index] = nil
      try? FileManager.default.removeItem(at: target)
      throw OrcaTransferProblem.changed
    }
    parts[index] = nil
    fractions[index] = nil
    complete.insert(index)
    show(on: row)
  }

  private func attempt(
    _ index: Int, into target: URL, with transfer: OrcaFileTransfer, for row: FileTransfer
  ) async throws {
    let path = nodes[index].remote
    let item = try await transfer.item(at: path)
    let part: Part
    if let known = parts[index] {
      part = known
    } else {
      if let free = await destination.freeSpace(), free < item.size { throw OrcaTransferProblem.noSpace }
      if let revision = item.revision, let copy = await place.preview(path, revision, item.size),
        await Self.copy(copy, to: target)
      {
        return
      }
      part = Part(download: OrcaDownload(path), file: try await Self.create(target))
      parts[index] = part
    }
    try await part.download.run(
      with: transfer, known: item, write: { [file = part.file] in try file.write($0, at: $1) },
      progress: { [weak self, weak row] received, size in
        Task { @MainActor in
          guard let self, let row, self.parts[index] != nil else { return }
          self.fractions[index] = size > 0 ? Double(received) / Double(size) : 1
          self.show(on: row)
        }
      })
  }

  private nonisolated static func create(_ url: URL) async throws -> LandingFile { try .init(creating: url) }

  /// The preview already fetched this version. Its copy is private to this app, the new file is not.
  private nonisolated static func copy(_ preview: URL, to target: URL) async -> Bool {
    do {
      try FileManager.default.copyItem(at: preview, to: target)
      try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
      Quarantine.mark(target)
      return true
    } catch {
      try? FileManager.default.removeItem(at: target)
      return false
    }
  }

  /// A listing has no sizes, so a folder counts its files.
  private func show(on row: FileTransfer) {
    guard row.state == .running, files > 0 else { return }
    row.show((Double(complete.count) + fractions.values.reduce(0, +)) / Double(files))
  }
}
