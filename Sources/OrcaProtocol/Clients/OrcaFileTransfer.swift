import Foundation

/// Why bytes did not arrive.
public enum OrcaTransferProblem: Error, Equatable, Sendable {
  case disconnected
  /// The file changed while it was being copied.
  case changed
  case missing
  case folderMissing
  case noPermission
  case noSpace
  case tooLarge
  case unsupportedDrive
  case nameTaken
  /// The host has too many uploads. Wait for a free place.
  case busy
  /// The host lacks a safe way to take files.
  case needsUpdate
  /// `detail` is the host's own sentence.
  case other(detail: String?)

  public init(_ error: any Error) {
    if let known = error as? Self {
      self = known
      return
    }
    guard let rpc = error as? OrcaRpcError else {
      let code = (error as? CocoaError)?.code
      self =
        switch code {
        case .fileWriteOutOfSpace?: .noSpace
        case .fileReadNoPermission?, .fileWriteNoPermission?: .noPermission
        case .fileNoSuchFile?, .fileReadNoSuchFile?: .missing
        default: .other(detail: nil)
        }
      return
    }
    guard let message = rpc.hostMessage else {
      self = rpc.leavesOutcomeUnknown || rpc.code == nil ? .disconnected : .other(detail: nil)
      return
    }
    // Every reason comes back as `runtime_error`, so only the sentence tells them apart.
    let text = message.lowercased()
    func says(_ parts: String...) -> Bool { parts.contains { text.contains($0) } }
    if says("staged_save_limit") {
      self = .busy
    } else if says("already exists in this location", "eexist") {
      self = .nameTaken
    } else if says("no longer exists") {
      self = .folderMissing
    } else if says("create files safely") {
      self = .unsupportedDrive
    } else if says("permission denied", "access denied", "eacces", "eperm") {
      self = .noPermission
    } else if says("enoent", "no such file", "file not found") {
      self = .missing
    } else if says("require a newer orca client") || rpc.code == "method_not_found" {
      self = .needsUpdate
    } else {
      self = .other(detail: message)
    }
  }

  public var canRetry: Bool {
    switch self {
    case .disconnected, .changed, .noSpace, .other: true
    case .missing, .folderMissing, .noPermission, .tooLarge, .unsupportedDrive, .nameTaken, .busy,
      .needsUpdate:
      false
    }
  }

  /// One short line. The host's sentence goes into the tooltip.
  public func text(uploading: Bool) -> String {
    switch self {
    case .disconnected: "Connection lost"
    case .changed: "File changed"
    case .missing: "File not found"
    case .folderMissing: "Folder not found"
    case .noPermission: "No permission"
    case .noSpace: "Not enough space"
    case .tooLarge: "Over 2 GB"
    case .unsupportedDrive: "Drive not supported"
    case .needsUpdate: "Update Orca"
    case .nameTaken, .busy, .other: uploading ? "Upload failed" : "Download failed"
    }
  }
}

/// How many bytes to send at once. A slow line gets small pieces, because one write that takes over eight
/// seconds closes the whole connection.
public struct OrcaUploadPace: Equatable, Sendable {
  public static let least = 65_536
  public static let most = 393_216
  public private(set) var bytes = least

  public init() {}

  public mutating func record(_ time: Duration) {
    if time < .seconds(1) {
      bytes = min(Self.most, bytes * 2)
    } else if time > .seconds(3) {
      bytes = max(Self.least, bytes / 2)
    }
  }
}

/// A file on this Mac that is being uploaded.
public protocol OrcaUploadSource: Sendable {
  var size: Int64 { get }
  /// Throws `OrcaTransferProblem.changed` once the file is not the one that was measured.
  func read(from offset: Int64, count: Int) async throws -> Data
}

public struct OrcaRemoteItem: Equatable, Sendable {
  public let size: Int64
  public let isFolder: Bool
}

/// Moves whole files between this Mac and one workspace of a host.
///
/// Give it a connection of its own. A staged upload lives on the connection that began it, and one slow
/// write would take a chat's connection down with it.
public struct OrcaFileTransfer: Sendable {
  public static let downloadPiece = 524_288
  /// Larger files are written beside their final name and then moved, because Orca stages no more than this.
  public static let stagedLimit: Int64 = 50 * 1024 * 1024
  public static let temporaryPrefix = ".forcas-upload-"

  private let client: any OrcaUnaryRpcTransport
  private let workspace: OrcaWorkspace.Key
  private let capabilities: OrcaHostCapabilities

  public init(
    _ client: any OrcaUnaryRpcTransport, workspace: OrcaWorkspace.Key, capabilities: OrcaHostCapabilities
  ) {
    self.client = client
    self.workspace = workspace
    self.capabilities = capabilities
  }

  /// An older host ignores which computer a write is meant for, so it gets none.
  public var canWrite: Bool { capabilities.has(.fileMutations) }

  // MARK: - Looking

  public func item(at path: [String]) async throws -> OrcaRemoteItem {
    let result = try await call("files.stat", try place(path))
    guard let size = result["size"]?.doubleValue, size >= 0, let folder = result["isDirectory"]?.boolValue
    else { throw OrcaTransferProblem.other(detail: nil) }
    return OrcaRemoteItem(size: Int64(size), isFolder: folder)
  }

  public func list(_ folder: [String]) async throws -> [OrcaFileEntry] {
    do { return try await OrcaFileClient(client, workspace: workspace).list(folder) } catch {
      throw Self.problem(error)
    }
  }

  /// Whether each path is taken. One that can't be checked counts as taken.
  public func taken(_ paths: [[String]]) async throws -> [Bool] {
    var answers: [Bool] = []
    for start in stride(from: 0, to: paths.count, by: 128) {
      let batch = paths[start..<min(start + 128, paths.count)]
      let names = try batch.map { JSONValue.string(try Self.join($0)) }
      let result = try await call("files.pathsExist", ["worktree": selector, "relativePaths": .array(names)])
      guard let rows = result.arrayValue, rows.count == batch.count else {
        throw OrcaTransferProblem.other(detail: nil)
      }
      answers += rows.map { $0["exists"] != false }
    }
    return answers
  }

  // MARK: - Folders and names

  /// - Parameter exclusive: Refuse a name that is taken. The folder above it has to exist.
  public func makeFolder(_ path: [String], exclusive: Bool = true) async throws {
    _ = try await write(exclusive ? "files.createDirNoClobber" : "files.createDir", try place(path))
  }

  public func rename(_ path: [String], to next: [String]) async throws {
    _ = try await write(
      "files.rename",
      [
        "worktree": selector, "oldRelativePath": .string(try Self.join(path)),
        "newRelativePath": .string(try Self.join(next))
      ])
  }

  public func copy(_ path: [String], to next: [String]) async throws {
    _ = try await write(
      "files.copy",
      [
        "worktree": selector, "sourceRelativePath": .string(try Self.join(path)),
        "destinationRelativePath": .string(try Self.join(next))
      ])
  }

  public func delete(_ path: [String], recursive: Bool = false) async throws {
    var params = try place(path)
    if recursive { params["recursive"] = true }
    _ = try await write("files.delete", params)
  }

  // MARK: - Reading

  struct Piece: Sendable {
    let data: Data
    let size: Int64
    /// Changes with the file.
    let stamp: String
  }

  func read(_ path: [String], from offset: Int64, count: Int) async throws -> Piece {
    var data = Data()
    var stamp: String?
    while true {
      try Task.checkCancellation()
      var params = try place(path)
      params["offset"] = .int(offset + Int64(data.count))
      params["length"] = .int(Int64(count - data.count))
      let result = try await call("files.readChunk", params, timeout: 30)
      guard let bytes = result["contentBase64"]?.stringValue.flatMap({ Data(base64Encoded: $0) }),
        bytes.count == result["bytesRead"]?.intValue, data.count + bytes.count <= count,
        let size = result["size"]?.doubleValue
      else { throw OrcaTransferProblem.other(detail: nil) }
      let now = "\(size):\(result["mtime"]?.doubleValue ?? 0):\(result["ctime"]?.doubleValue ?? 0)"
      guard stamp == nil || stamp == now else { throw OrcaTransferProblem.changed }
      stamp = now
      data.append(bytes)
      if data.count == count { return Piece(data: data, size: Int64(size), stamp: now) }
      // The file ended before the size it had when it was measured.
      guard !bytes.isEmpty, result["eof"] != true else { throw OrcaTransferProblem.changed }
    }
  }

  // MARK: - Writing

  /// Uploads one file under a name nobody uses. Orca never replaces a file here.
  /// - Parameters:
  ///   - temporary: The hidden file a large upload writes first, from `temporary(beside:)`. When this
  ///     throws, it can still be there: the caller deletes it, after a reconnect if it has to.
  ///   - progress: Bytes the host has confirmed.
  /// - Throws: `OrcaUploadUnconfirmed` when only the answer to the last step was lost.
  public func upload(
    _ source: any OrcaUploadSource, to path: [String], temporary: [String],
    progress: @escaping @Sendable (Int64) -> Void
  ) async throws {
    guard canWrite else { throw OrcaTransferProblem.needsUpdate }
    if stages(source.size) {
      try await stage(source, to: path, progress: progress)
    } else {
      try await writeDirectly(source, to: path, temporary: temporary, progress: progress)
    }
  }

  /// Whether the host keeps the bytes to itself until the file is complete.
  public func stages(_ size: Int64) -> Bool { size <= Self.stagedLimit && capabilities.has(.stagedUploads) }

  public static func temporary(beside path: [String]) -> [String] {
    path.dropLast() + [temporaryPrefix + UUID().uuidString.lowercased()]
  }

  private func stage(
    _ source: any OrcaUploadSource, to path: [String], progress: @escaping @Sendable (Int64) -> Void
  ) async throws {
    var params = try place(path)
    params["totalBytes"] = .int(source.size)
    let begun = try await write("files.uploadBegin", params, timeout: 15)
    guard let id = begun.nonemptyString("saveId") else { throw OrcaTransferProblem.other(detail: nil) }
    let save: [String: JSONValue] = ["saveId": .string(id)]
    do {
      // The host takes one piece at a time, in order.
      try await send(source, progress: progress) { offset, data in
        var piece = save
        piece["offset"] = .int(offset)
        piece["contentBase64"] = .string(data.base64EncodedString())
        _ = try await call("files.saveChunk", piece, timeout: 30)
      }
      try Task.checkCancellation()
    } catch {
      // A cancelled task can't wait for its own cleanup.
      await Task { [client] in
        _ = try? await client.call(method: "files.saveAbort", params: save, timeoutSeconds: 3)
      }.value
      throw error
    }
    try await commit("files.uploadCommit", save)
  }

  /// The host does not check offsets here. After any failure the temporary file can't be trusted.
  private func writeDirectly(
    _ source: any OrcaUploadSource, to path: [String], temporary: [String],
    progress: @escaping @Sendable (Int64) -> Void
  ) async throws {
    let target = try place(temporary)
    func append(_ data: Data, isFirst: Bool) async throws {
      var piece = target
      piece["contentBase64"] = .string(data.base64EncodedString())
      piece["append"] = .bool(!isFirst)
      _ = try await write("files.writeBase64Chunk", piece, timeout: 30)
    }
    if source.size == 0 { try await append(Data(), isFirst: true) }
    try await send(source, progress: progress) { offset, data in
      try await append(data, isFirst: offset == 0)
    }
    try Task.checkCancellation()
    try await commit(
      "files.commitUpload",
      [
        "worktree": selector, "tempRelativePath": .string(try Self.join(temporary)),
        "finalRelativePath": .string(try Self.join(path)), "expectedExecutionHostId": .string(workspace.host)
      ])
  }

  private func send(
    _ source: any OrcaUploadSource, progress: @Sendable (Int64) -> Void,
    piece: (Int64, Data) async throws -> Void
  ) async throws {
    var pace = OrcaUploadPace()
    var offset: Int64 = 0
    while offset < source.size {
      try Task.checkCancellation()
      let count = Int(min(Int64(pace.bytes), source.size - offset))
      let data = try await source.read(from: offset, count: count)
      guard data.count == count else { throw OrcaTransferProblem.changed }
      let start = ContinuousClock.now
      try await piece(offset, data)
      pace.record(start.duration(to: .now))
      offset += Int64(count)
      progress(offset)
    }
  }

  private func commit(_ method: String, _ params: [String: JSONValue]) async throws {
    do {
      // The host finishes a commit it has begun, so cancelling now would only hide the result.
      _ = try await Task { [client] in
        try await client.call(method: method, params: params, timeoutSeconds: 60)
      }.value
    } catch let error as OrcaRpcError where error.leavesOutcomeUnknown {
      throw OrcaUploadUnconfirmed()
    } catch { throw Self.problem(error) }
  }

  /// Looks for a file whose upload lost its last answer. Uploading again at once would leave two.
  public func arrived(_ path: [String], size: Int64, pause: Duration = .seconds(2)) async throws -> Bool {
    for attempt in 0...1 {
      if attempt > 0 { try await Task.sleep(for: pause) }
      do {
        let item = try await item(at: path)
        return !item.isFolder && item.size == size
      } catch OrcaTransferProblem.missing { continue }
    }
    return false
  }

  // MARK: - Calls

  private var selector: JSONValue { .string(workspace.selector) }

  private static func join(_ path: [String]) throws -> String {
    guard !path.isEmpty, path.allSatisfy(OrcaFileClient.valid) else {
      throw OrcaTransferProblem.other(detail: nil)
    }
    return path.joined(separator: "/")
  }

  private func place(_ path: [String]) throws -> [String: JSONValue] {
    ["worktree": selector, "relativePath": .string(try Self.join(path))]
  }

  private func write(_ method: String, _ params: [String: JSONValue], timeout: TimeInterval = 15) async throws
    -> JSONValue
  {
    guard canWrite else { throw OrcaTransferProblem.needsUpdate }
    var params = params
    params["expectedExecutionHostId"] = .string(workspace.host)
    return try await call(method, params, timeout: timeout)
  }

  private func call(_ method: String, _ params: [String: JSONValue], timeout: TimeInterval = 15) async throws
    -> JSONValue
  {
    do { return try await client.call(method: method, params: params, timeoutSeconds: timeout) } catch {
      throw Self.problem(error)
    }
  }

  private static func problem(_ error: any Error) -> any Error {
    error is CancellationError ? error : OrcaTransferProblem(error)
  }
}

/// The last step of an upload was sent and its answer never came. The file may be there.
public struct OrcaUploadUnconfirmed: Error, Equatable, Sendable {
  public init() {}
}

/// One file on its way to this Mac. Keep it, and `run` it again on a new connection to go on.
public actor OrcaDownload {
  public nonisolated let path: [String]
  public private(set) var size: Int64?
  private var stamp: String?
  private var done = Set<Int64>()

  public init(_ path: [String]) { self.path = path }

  /// Fetches what is still missing, two pieces at a time.
  /// - Parameters:
  ///   - write: Gets each piece with its place in the file. The pieces come in any order.
  ///   - progress: Bytes written so far and the size of the file.
  public func run(
    with transfer: OrcaFileTransfer, write: @escaping @Sendable (Data, Int64) async throws -> Void,
    progress: @escaping @Sendable (Int64, Int64) -> Void
  ) async throws {
    let item = try await transfer.item(at: path)
    guard !item.isFolder else { throw OrcaTransferProblem.other(detail: nil) }
    guard size == nil || size == item.size else { throw OrcaTransferProblem.changed }
    size = item.size
    let length = Int64(OrcaFileTransfer.downloadPiece)
    var waiting = stride(from: 0, to: item.size, by: Int(length)).filter { !done.contains($0) }.makeIterator()
    progress(received(of: item.size), item.size)
    try await withThrowingTaskGroup(of: Void.self) { group in
      func next() {
        guard let offset = waiting.next() else { return }
        let count = Int(min(length, item.size - offset))
        group.addTask {
          let piece = try await transfer.read(self.path, from: offset, count: count)
          try await self.check(piece, size: item.size)
          try await write(piece.data, offset)
          progress(await self.finish(offset, of: item.size), item.size)
        }
      }
      next()
      next()
      while try await group.next() != nil { next() }
    }
  }

  private func check(_ piece: OrcaFileTransfer.Piece, size: Int64) throws {
    guard piece.size == size, stamp == nil || stamp == piece.stamp else { throw OrcaTransferProblem.changed }
    stamp = piece.stamp
  }

  private func finish(_ offset: Int64, of size: Int64) -> Int64 {
    done.insert(offset)
    return received(of: size)
  }

  private func received(of size: Int64) -> Int64 {
    done.reduce(0) { $0 + min(Int64(OrcaFileTransfer.downloadPiece), size - $1) }
  }
}
