import Combine
import Foundation
import Observation
import OrcaProtocol

public struct WorkspaceDocument: Equatable, Sendable, Identifiable {
  public enum Content: Equatable, Sendable {
    case text(String, markers: [Int: String])
    case pdf, image, audio, video, binary
  }
  public let id: UUID
  public let path: [String]
  public let content: Content
  public let url: URL?
  public let cached: Bool
  public let bytes: Int
  public let revision: String?
  /// Its writer replaces whatever anyone else changes in it.
  public let isReadOnly: Bool
  public var name: String { path.last ?? "" }
  public var suffix: String { (name as NSString).pathExtension.lowercased() }
  public var text: String? {
    if case .text(let value, _) = content { return value }
    return nil
  }
  public init(
    id: UUID = UUID(), path: [String], content: Content, url: URL?, cached: Bool, bytes: Int,
    revision: String? = nil, isReadOnly: Bool = false
  ) {
    self.id = id
    self.path = path
    self.content = content
    self.url = url
    self.cached = cached
    self.bytes = bytes
    self.revision = revision
    self.isReadOnly = isReadOnly
  }
}

public struct WorkspaceExplorerService: Sendable {
  let transport: any WorkspaceFileTransport
  let host: String
  let root: String
  let cache: RemoteFileCache
  let localScope: FileScope?
  /// Names in the root folder that open without being editable.
  let readOnly: Set<String>
  /// The way to these files for uploads and downloads. Nil when they are on this Mac, or only to look at.
  private(set) var place: TransferPlace?
  public init(
    transport: any WorkspaceFileTransport, host: String, root: String, cache: RemoteFileCache = .shared,
    localScope: FileScope? = nil, readOnly: Set<String> = []
  ) {
    self.transport = transport
    self.host = host
    self.root = root
    self.cache = cache
    self.localScope = localScope
    self.readOnly = readOnly
  }

  /// Orca serves no files of the SSH hosts below it, so only its own disk can be reached.
  func reached(
    by dial: (@MainActor () -> any OrcaStreamingRpcTransport)?, in workspace: OrcaWorkspace.Key
  ) -> WorkspaceExplorerService {
    guard let dial, workspace.host == "local" else { return self }
    var next = self
    next.place = TransferPlace(host: host, workspace: workspace, dial: dial) { [self] path, revision, size in
      await cache.lookup(cacheKey(path, revision: revision), size: Int(size))
    }
    return next
  }

  /// Where a path that the host itself resolved lies in this folder. Nil: outside of it.
  func locate(_ path: String) async throws -> [String]? {
    guard let files = transport as? OrcaFileClient else { return nil }
    return try await files.locate(path)
  }

  private func isReadOnly(_ path: [String]) -> Bool {
    path.count == 1 && readOnly.contains { $0.caseInsensitiveCompare(path[0]) == .orderedSame }
  }

  public func children(at path: [String]) async throws -> [WorkspaceFile] {
    let rows = try await transport.list(path)
    return rows.filter { $0.name != ".git" && !$0.symlink }.map {
      WorkspaceFile(components: path + [$0.name], isDirectory: $0.directory, canOpen: true)
    }.sorted {
      if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
      return $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
  }

  private func mediaType(_ path: [String]) -> WorkspaceDocument.Content? {
    switch ((path.last ?? "") as NSString).pathExtension.lowercased() {
    case "pdf": return .pdf
    case "png", "tif", "tiff", "jpg", "jpeg", "gif", "heic", "heif", "bmp", "webp", "avif", "icns":
      return .image
    case "wav", "mp3", "m4a", "flac", "aiff", "aac", "caf": return .audio
    case "mp4", "mov", "webm", "m4v", "mpg": return .video
    default: return nil
    }
  }

  private func cacheKey(_ path: [String], revision: String) -> RemoteFileCache.Key {
    .init(host: host, path: root + "/" + path.joined(separator: "/"), revision: revision)
  }

  private func readBytes(_ path: [String], info: OrcaFileInfo) async throws -> Data {
    let data = try await transport.data(path, size: info.size)
    guard data.count == info.size, try await transport.stat(path) == info else {
      throw OrcaFileProblem.changed
    }
    try Task.checkCancellation()
    return data
  }

  /// A binary preview has no need for the bytes until the user explicitly opens it.
  /// Revalidate the local path or obtain the same remote revision if the cache was evicted.
  fileprivate func binaryURL(_ document: WorkspaceDocument) async throws -> URL {
    if let localScope {
      return try await WorkspaceFileReader().previewURL(scope: localScope, path: document.path)
    }
    guard !RemoteFileCache.isSensitivePath(document.path) else { throw OrcaFileProblem.unsupported }
    guard let revision = document.revision else { throw OrcaFileProblem.changed }
    let key = cacheKey(document.path, revision: revision)
    if let cached = await cache.lookup(key, size: document.bytes) { return cached }
    let info = try await transport.stat(document.path)
    guard info.revision == revision, info.size == document.bytes else { throw OrcaFileProblem.changed }
    let bytes = try await readBytes(document.path, info: info)
    return try await cache.store(bytes, for: key)
  }

  public func read(_ path: [String], status: String?) async throws -> WorkspaceDocument {
    guard !path.isEmpty, path.allSatisfy(OrcaFileClient.valid) else { throw OrcaFileProblem.invalidPath }
    let info = try await transport.stat(path)
    let media = mediaType(path) ?? (info.size > 8_388_608 ? .binary : nil)
    let key = cacheKey(path, revision: info.revision)
    if let media, let localScope {
      let url = try await WorkspaceFileReader().previewURL(scope: localScope, path: path)
      return .init(
        path: path, content: media, url: url, cached: false, bytes: info.size, revision: info.revision)
    }
    guard info.size <= 268_435_456 else { throw OrcaFileProblem.large }
    let allowDiskCache = localScope == nil && !RemoteFileCache.isSensitivePath(path)
    let existing = allowDiskCache ? await cache.lookup(key, size: info.size) : nil
    if let media, media == .binary || existing != nil {
      return .init(
        path: path, content: media, url: existing, cached: existing != nil, bytes: info.size,
        revision: info.revision)
    }
    var url: URL?
    let data: Data
    if let existing {
      url = existing
      data = try Data(contentsOf: existing, options: .mappedIfSafe)
    } else {
      data = try await readBytes(path, info: info)
      url = allowDiskCache ? try await cache.store(data, for: key) : nil
    }
    let content: WorkspaceDocument.Content
    if let media {
      content = media
    } else if !data.contains(0), let text = String(data: data, encoding: .utf8) {
      let original = status == "M" ? try? await transport.original(path) : nil
      content = .text(text, markers: LineMarkers.calculate(original: original, latest: text, status: status))
    } else {
      if let localScope { url = try await WorkspaceFileReader().previewURL(scope: localScope, path: path) }
      content = .binary
    }
    return .init(
      path: path, content: content, url: url, cached: existing != nil, bytes: info.size,
      revision: info.revision, isReadOnly: isReadOnly(path))
  }

  /// A picture that a page of this folder names. Nothing outside of the folder is read.
  func picture(
    _ source: String, beside page: [String], limit: Int
  ) async throws -> OrcaVisualImages.Picture {
    typealias Failure = OrcaVisualImages.Failure
    var name = OrcaVisualImages.plain(source)
    name = name.removingPercentEncoding ?? name
    if name.lowercased().hasPrefix("file://") { name = String(name.dropFirst(7)) }
    var path = Array(page.dropLast())
    if OrcaHostPath.isAbsolute(name) {
      guard let inside = OrcaHostPath.relative(name, to: root) else { throw Failure.missing }
      path = inside.split(separator: "/").map(String.init)
    } else {
      for part in name.split(separator: "/") where part != "." {
        if part != ".." {
          path.append(String(part))
        } else if path.popLast() == nil {
          throw Failure.missing
        }
      }
    }
    do {
      guard !path.isEmpty, path.allSatisfy(OrcaFileClient.valid) else { throw Failure.missing }
      guard try await transport.stat(path).size <= limit else { throw Failure.tooLarge }
      let document = try await read(path, status: nil)
      let suffix = document.suffix
      let type = suffix == "svg" ? "svg+xml" : suffix == "jpg" ? "jpeg" : suffix
      if let url = document.url {
        return .init(type: "image/" + type, data: try Data(contentsOf: url, options: .mappedIfSafe))
      }
      guard let text = document.text else { throw Failure.unavailable }
      return .init(type: "image/" + type, data: Data(text.utf8))
    } catch OrcaRpcError.rpcError(_, _, _) {
      throw Failure.missing
    } catch let error where error is OrcaFileProblem || error is WorkspaceFileError {
      throw Failure.missing
    }
  }

  func save(_ doc: WorkspaceDocument, text: String, status: String? = nil) async throws -> WorkspaceDocument {
    guard let baseline = doc.text, !doc.isReadOnly else { throw OrcaFileProblem.unsupported }
    guard text.utf8.count <= 8_388_608 else { throw OrcaFileProblem.large }
    let before = try await transport.stat(doc.path)
    try await transport.save(doc.path, baseline: baseline, content: text)
    await cache.remove(cacheKey(doc.path, revision: before.revision))
    let after = try? await transport.stat(doc.path)
    let original = status == "A" ? nil : try? await transport.original(doc.path)
    return .init(
      id: doc.id, path: doc.path,
      content: .text(
        text,
        markers: LineMarkers.calculate(
          original: original, latest: text, status: status ?? "M")), url: nil, cached: false,
      bytes: text.utf8.count, revision: after?.revision)
  }
}

extension ForcasStore {
  public func explorer(
    for workspace: OrcaWorkspace, source: String, readOnly: Set<String> = []
  ) -> WorkspaceExplorerService? {
    guard let transport, connectionStatus.isConnected, navigation.routeIssue(for: workspace.id) == nil else {
      return nil
    }
    let scope = FileScope(workspace: workspace, runtimeIsLocal: runtimeIsLocal)
    return WorkspaceExplorerService(
      transport: OrcaFileClient(transport, workspace: workspace.id), host: transferHost ?? source,
      root: workspace.path ?? workspace.id.worktree, localScope: scope.localRoot != nil ? scope : nil,
      readOnly: readOnly
    ).reached(by: transferDial(), in: workspace.id)
  }

  /// A Bot's own folder. It opens before the workspace list names it, from its id alone.
  func explorer(for bot: OrcaBot, source: String) -> WorkspaceExplorerService? {
    // Orca writes these again as soon as they differ from what it wants.
    let generated: Set = ["AGENTS.md", "CLAUDE.md", "bot.json"]
    if let folder = navigation.catalog?.workspace(for: bot) {
      return explorer(for: folder, source: source, readOnly: generated)
    }
    guard let transport, connectionStatus.isConnected, let key = bot.folderKey, key.host == "local" else {
      return nil
    }
    return WorkspaceExplorerService(
      transport: OrcaFileClient(transport, workspace: key), host: transferHost ?? source, root: key.worktree,
      readOnly: generated
    ).reached(by: transferDial(), in: key)
  }
}

/// Isolated cursor readout so CodeMirror caret updates never invalidate the file tree,
/// sheet header, or root companion panel.
@MainActor
@Observable
public final class EditorCursorState {
  public var location = "Ln 1, Col 1"
  public init() {}
}

/// A separate ticket per directory prevents unrelated expansions from cancelling one another.
@MainActor
public final class WorkspaceExplorer: ObservableObject {
  @Published public private(set) var children: [[String]: [WorkspaceFile]] = [:]
  @Published public private(set) var expanded = Set<[String]>()
  @Published public private(set) var status: [String: String] = [:]
  @Published public private(set) var document: WorkspaceDocument? {
    didSet {
      if (oldValue == nil) != (document == nil) { onPreviewChange?(document != nil) }
    }
  }
  var onPreviewChange: ((Bool) -> Void)?
  private var fileTask: Task<WorkspaceDocument, any Error>?
  private var listingTasks: [[String]: Task<[WorkspaceFile], any Error>] = [:]
  private var statusTask: Task<[String: String]?, Never>?
  private var statusTicket = UUID()
  @Published public private(set) var issue: String?
  @Published public private(set) var saving = false
  @Published public var dirty = false
  public let cursor = EditorCursorState()
  public var location: String {
    get { cursor.location }
    set { if cursor.location != newValue { cursor.location = newValue } }
  }
  @Published public var saveRequest = 0
  private var service: WorkspaceExplorerService?
  private var generation = UUID()
  private var selection = UUID()
  private var requests: [[String]: UUID] = [:]
  private var editRevision: UInt64 = 0

  public init() {}

  public var isBound: Bool { service != nil }
  var place: TransferPlace? { service?.place }
  /// Finder only ever gets paths of these.
  var isOnThisMac: Bool { service?.localScope != nil }

  func isPackage(_ path: [String]) -> Bool { service?.localScope?.isPackage(path) == true }

  /// Asked again for each click, because the disk may have changed since the listing.
  /// - Parameter path: From the root of these files. Empty for the root itself.
  /// - Throws: `WorkspaceFileError`
  public func finderTarget(_ path: [String] = []) async throws -> FinderTarget {
    guard let scope = service?.localScope else { throw WorkspaceFileError.remote }
    return try await scope.finderTarget(path)
  }

  /// The whole path on the computer the file is on, for the clipboard. Nil while Orca has not named the
  /// folder's own.
  public func fullPath(of path: [String]) -> String? {
    guard let root = service?.root, OrcaHostPath.isAbsolute(root) || root == "~" else { return nil }
    return path.reduce(root, OrcaHostPath.join)
  }

  /// A page of these files with the pictures it names, for a view that can read none of them.
  public func filled(_ html: String, at path: [String]) async -> String {
    guard let service else { return html }
    return await OrcaVisualImages.fill(html, climbs: true) { source, limit in
      try await service.picture(source, beside: path, limit: limit)
    }
  }

  public func changed(_ state: Bool, in documentID: UUID) {
    guard document?.id == documentID else { return }
    editRevision &+= 1
    if dirty != state { dirty = state }
  }

  public func reportEditorFailure(_ id: UUID) {
    if document?.id == id { issue = "Couldn’t load editor" }
  }

  /// Cancels I/O while leaving a dirty editor and its service intact.
  func cancelLoading() {
    selection = UUID()
    statusTicket = UUID()
    statusTask?.cancel()
    statusTask = nil
    fileTask?.cancel()
    fileTask = nil
    for read in listingTasks.values { read.cancel() }
    listingTasks.removeAll()
    requests.removeAll()
  }

  func unbind() {
    guard !dirty, !saving else { return }
    cancelLoading()
    generation = UUID()
    service = nil
    if !children.isEmpty { children = [:] }
    if !expanded.isEmpty { expanded = [] }
    if !status.isEmpty { status = [:] }
    close()
  }

  /// - Parameter listing: False when only one file of it is wanted.
  public func bind(_ next: WorkspaceExplorerService?, listing: Bool = true) async {
    guard !dirty, !saving, !Task.isCancelled else { return }
    cancelLoading()
    generation = UUID()
    service = next
    children = [:]
    expanded = []
    requests = [:]
    status = [:]
    document = nil
    issue = nil
    dirty = false
    saving = false
    if listing { await refresh() }
  }

  public func refresh() async {
    guard let service else { return }
    let ticket = UUID()
    statusTicket = ticket
    statusTask?.cancel()
    let git = Task { try? await service.transport.status() }
    statusTask = git
    await withTaskCancellationHandler {
      await load([])
      // Only visible expanded paths are listed, never descendants of a collapsed folder.
      let folders = visibleFiles.filter { $0.isDirectory && expanded.contains($0.components) }
      for folder in folders {
        guard ticket == statusTicket, !Task.isCancelled else { return }
        if expanded.contains(folder.components) { await load(folder.components) }
      }
      let next = await git.value
      guard ticket == statusTicket, !Task.isCancelled else { return }
      statusTask = nil
      if let next, status != next { status = next }
    } onCancel: {
      git.cancel()
    }
  }

  public var visibleFiles: [WorkspaceFile] {
    var result: [WorkspaceFile] = []
    var pending = Array((children[[]] ?? []).reversed())
    while let next = pending.popLast() {
      result.append(next)
      if next.isDirectory, expanded.contains(next.components), let descendants = children[next.components] {
        pending.append(contentsOf: descendants.reversed())
      }
    }
    return result
  }

  public func search(_ query: String) async -> [WorkspaceFile] {
    guard let service, !query.isEmpty else { return [] }
    let ticket = generation
    let remote = (try? await service.transport.search(query)) ?? []
    guard ticket == generation, !Task.isCancelled else { return [] }
    let local = visibleFiles.filter { !$0.isDirectory }.map { $0.components.joined(separator: "/") }
    var seen = Set<String>()
    return (remote + local).compactMap { value -> (Int, WorkspaceFile)? in
      guard seen.insert(value).inserted, let score = FuzzySearch.score(query, in: value) else { return nil }
      let path = value.components(separatedBy: "/")
      guard path.allSatisfy(OrcaFileClient.valid), !path.contains(".git") else { return nil }
      return (score, WorkspaceFile(components: path, isDirectory: false, canOpen: true))
    }.sorted { $0.0 > $1.0 }.prefix(32).map(\.1)
  }

  /// Watch the active file only. Background checks do not replace a dirty editor or move
  /// the cursor when disk metadata changes without changing content.
  public func observeDocument(
    pollInterval: Duration? = nil, tolerance: Duration? = nil
  ) async {
    guard let service, let document else { return }
    let ticket = generation
    let delay = pollInterval ?? (service.transport is SSHFileTransport ? .seconds(10) : .seconds(4))
    let jitter =
      tolerance ?? (service.transport is SSHFileTransport ? .seconds(1) : .milliseconds(500))
    var revision = document.revision
    while !Task.isCancelled, ticket == generation, self.document?.id == document.id {
      do { try await Task.sleep(for: delay, tolerance: jitter) } catch { return }
      guard !Task.isCancelled, ticket == generation, self.document?.id == document.id else { return }
      if let current = self.document?.revision, !dirty, !saving {
        revision = current
      }
      guard !saving, !dirty else { continue }
      guard let next = try? await service.transport.stat(document.path), next.revision != revision else {
        continue
      }
      guard !Task.isCancelled, ticket == generation, self.document?.id == document.id else { return }
      guard !dirty, !saving else { continue }
      let metadata = try? await service.transport.status()
      guard !Task.isCancelled, ticket == generation, self.document?.id == document.id else { return }
      guard !dirty, !saving else { continue }
      if let metadata, metadata != status { status = metadata }
      await open(document.path, updating: true)
      if issue == nil, !dirty, !saving { revision = self.document?.revision ?? next.revision }
    }
  }

  private func load(_ path: [String]) async {
    guard let service else { return }
    let ticket = UUID()
    requests[path] = ticket
    listingTasks[path]?.cancel()
    let read = Task { try await service.children(at: path) }
    listingTasks[path] = read
    defer {
      if requests[path] == ticket {
        requests[path] = nil
        listingTasks[path] = nil
      }
    }
    do {
      let list = try await withTaskCancellationHandler {
        try await read.value
      } onCancel: {
        read.cancel()
      }
      guard requests[path] == ticket, !Task.isCancelled else { return }
      if list != children[path] { children[path] = list }
    } catch {
      guard requests[path] == ticket, !Task.isCancelled else { return }
      issue = "Couldn’t load folder"
    }
  }

  public func select(_ file: WorkspaceFile) async {
    if file.isDirectory {
      if !expanded.insert(file.components).inserted {
        expanded.remove(file.components)
        for key in listingTasks.keys where key.starts(with: file.components) {
          requests[key] = nil
          listingTasks.removeValue(forKey: key)?.cancel()
        }
      } else {
        await load(file.components)
      }
    } else if file.canOpen {
      await open(file.components, updating: false)
    }
  }

  public func binaryURL(for id: UUID) async -> URL? {
    guard let service, let document, document.id == id, document.content == .binary else { return nil }
    let ticket = selection
    let url = try? await service.binaryURL(document)
    guard selection == ticket, self.document?.id == id, !Task.isCancelled else { return nil }
    return url
  }

  private func open(_ path: [String], updating: Bool) async {
    guard let service, !dirty, !saving else { return }
    if updating && fileTask != nil { return }
    let id = UUID()
    selection = id
    fileTask?.cancel()
    let mark = status[path.joined(separator: "/")]
    let read = Task { try await service.read(path, status: mark) }
    fileTask = read
    defer { if id == selection { fileTask = nil } }
    do {
      let next = try await withTaskCancellationHandler {
        try await read.value
      } onCancel: {
        read.cancel()
      }
      guard id == selection, !Task.isCancelled, !dirty else { return }
      if !updating || next.content != document?.content
        || (next.text == nil && (next.url != document?.url || next.revision != document?.revision))
      {
        location = "Ln 1, Col 1"
        document = next
      }
      issue = nil
    } catch {
      guard id == selection, !Task.isCancelled else { return }
      issue = (error as? OrcaFileProblem)?.errorDescription ?? "Couldn’t open file"
    }
  }
  public func close() {
    guard !saving else { return }
    fileTask?.cancel()
    fileTask = nil
    selection = UUID()
    if document != nil { document = nil }
    if dirty { dirty = false }
    if issue != nil { issue = nil }
  }

  @discardableResult
  public func save(id: UUID, text: String) async -> Bool {
    guard let service, let document, id == document.id, !saving else { return false }
    let started = editRevision
    saving = true
    let ticket = generation
    defer { if generation == ticket { saving = false } }
    do {
      let saved = try await service.save(
        document, text: text, status: status[document.path.joined(separator: "/")])
      guard self.document?.id == id else { return false }
      self.document = saved
      dirty = started != editRevision
      issue = nil
      let next = try? await service.transport.status()
      if self.document?.id == id, let next { status = next }
      return true
    } catch {
      if self.document?.id == id {
        issue = (error as? OrcaFileProblem)?.errorDescription ?? "Couldn’t save file"
      }
      return false
    }
  }
}
