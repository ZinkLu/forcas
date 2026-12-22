import Foundation
import OrcaProtocol

@testable import ForcasCore

/// A server with files in memory. It checks what Orca checks, and any connection to it can break.
actor RemoteDisk {
  enum Fault: Sendable {
    case refuse(String)
    /// The connection breaks before the request arrives.
    case lose
    /// The host does the work, and then the connection breaks.
    case loseAnswer
    /// Something else happens first.
    case first(@Sendable (isolated RemoteDisk) -> Void)
  }

  struct Save {
    let line: Int
    let path: String
    let total: Int
    var data = Data()
  }

  private(set) var files: [String: Data]
  private(set) var folders: Set<String> = [""]
  private(set) var links = Set<String>()
  private(set) var calls: [(method: String, params: [String: JSONValue])] = []
  /// How many connections were ever opened, to which addresses, and which are open now.
  private(set) var dialed = 0
  private(set) var addresses: [String] = []
  private(set) var open = Set<Int>()
  private(set) var mostSaves = 0
  private var saves: [String: Save] = [:]
  private var stamps: [String: Int64] = [:]
  private var faults: [String: [(skip: Int, fault: Fault)]] = [:]
  private var held = Set<String>()
  private var waiting: [String: Int] = [:]
  private var isDown = false
  private var ignoresCase = false
  private var announced: [String: Int64] = [:]
  private var features: [OrcaHostCapabilities.Feature] = [.fileMutations, .stagedUploads]

  init(_ files: [String: Data] = [:], folders: Set<String> = [], links: Set<String> = []) {
    self.files = files
    self.folders.formUnion(folders)
    self.links = links
  }

  // MARK: - What a test decides

  func fail(_ method: String, _ fault: Fault, after skip: Int = 0) {
    faults[method, default: []].append((skip, fault))
  }
  /// Calls wait until `release`, or until their connection breaks.
  func hold(_ method: String) { held.insert(method) }
  func release(_ method: String) { held.remove(method) }
  func setFeatures(_ next: [OrcaHostCapabilities.Feature]) { features = next }
  func ignoreCase() { ignoresCase = true }
  func addFolder(_ path: String) { folders.insert(path) }
  /// The size it names before anything is read.
  func announce(_ size: Int64, for path: String) { announced[path] = size }
  func write(_ data: Data?, to path: String) {
    files[path] = data
    stamps[path, default: 1] += 1
  }
  /// Every connection breaks. New ones are refused until `comeBack`.
  func leave() {
    isDown = true
    for line in open { hangUp(line) }
  }
  func comeBack() { isDown = false }

  func count(_ method: String) -> Int { calls.filter { $0.method == method }.count }
  func paths(_ method: String, _ key: String = "relativePath") -> [String] {
    calls.filter { $0.method == method }.compactMap { $0.params[key]?.stringValue }
  }
  /// Calls that a `hold` keeps back.
  func waits(_ method: String) -> Int { waiting[method, default: 0] }
  var hidden: [String] { files.keys.filter { $0.contains(OrcaFileTransfer.temporaryPrefix) } }

  // MARK: - Connections

  func dial(_ address: String) throws -> Int {
    guard !isDown else { throw OrcaRpcError.closed }
    dialed += 1
    addresses.append(address)
    open.insert(dialed)
    return dialed
  }

  /// Orca forgets what a connection has staged when it ends.
  func hangUp(_ line: Int) {
    open.remove(line)
    saves = saves.filter { $0.value.line != line }
  }

  func call(_ method: String, _ params: [String: JSONValue], on line: Int) async throws -> JSONValue {
    guard open.contains(line) else { throw OrcaRpcError.closed }
    calls.append((method, params))
    var fault: Fault?
    if let first = faults[method]?.first {
      if first.skip > 0 { faults[method]?[0].skip -= 1 } else { fault = faults[method]?.removeFirst().fault }
    }
    if held.contains(method) {
      waiting[method, default: 0] += 1
      defer { waiting[method, default: 0] -= 1 }
      while held.contains(method) {
        try await Task.sleep(for: .milliseconds(2))
        guard open.contains(line) else { throw OrcaRpcError.closed }
      }
    }
    switch fault {
    case .refuse(let text)?: throw refusal(text)
    case .lose?:
      hangUp(line)
      throw OrcaRpcError.closed
    case .loseAnswer?:
      _ = try answer(method, params, on: line)
      hangUp(line)
      throw OrcaRpcError.closed
    case .first(let work)?: work(self)
    case nil: break
    }
    guard open.contains(line) else { throw OrcaRpcError.closed }
    return try answer(method, params, on: line)
  }

  // MARK: - Answers

  private func refusal(_ text: String) -> OrcaRpcError { .rpcError(code: "runtime_error", message: text) }

  private func isTaken(_ path: String) -> Bool {
    let all = folders.union(links).union(files.keys)
    return ignoresCase ? all.contains { $0.lowercased() == path.lowercased() } : all.contains(path)
  }

  private func requireFree(_ path: String) throws {
    let parts = path.split(separator: "/")
    guard folders.contains(parts.dropLast().joined(separator: "/")) else {
      throw refusal("The folder to upload into no longer exists")
    }
    guard !isTaken(path) else {
      throw refusal("A file or folder named '\(parts.last ?? "")' already exists in this location")
    }
  }

  private func requireOwner(_ params: [String: JSONValue]) throws {
    guard params["expectedExecutionHostId"] == "local" else { throw refusal("No owner was named") }
  }

  private func answer(_ method: String, _ params: [String: JSONValue], on line: Int) throws -> JSONValue {
    let path = params["relativePath"]?.stringValue ?? ""
    let bytes = params["contentBase64"]?.stringValue.flatMap { Data(base64Encoded: $0) }
    switch method {
    case "status.get": return ["capabilities": .array(features.map { .string($0.rawValue) })]
    case "files.stat":
      if folders.contains(path) { return ["size": 0, "isDirectory": true, "mtime": 1] }
      guard let file = files[path] else { throw refusal("ENOENT: no such file or directory, stat") }
      let size = announced[path] ?? Int64(file.count)
      return ["size": .int(size), "isDirectory": false, "mtime": .int(stamps[path] ?? 1)]
    case "files.readDir": return ["entries": .array(entries(of: path)), "hasMore": false]
    case "files.readChunk": return try chunk(path, params)
    case "files.pathsExist":
      let names = params["relativePaths"]?.stringArrayValue ?? []
      return .array(names.map { ["exists": .bool(isTaken($0))] })
    case "files.createDirNoClobber":
      try requireOwner(params)
      try requireFree(path)
      folders.insert(path)
    case "files.delete":
      try requireOwner(params)
      files[path] = nil
    case "files.uploadBegin":
      try requireOwner(params)
      try requireFree(path)
      guard saves.values.filter({ $0.line == line }).count < 2 else { throw refusal("staged_save_limit") }
      let id = UUID().uuidString
      saves[id] = Save(line: line, path: path, total: params["totalBytes"]?.intValue ?? 0)
      mostSaves = max(mostSaves, saves.count)
      return ["saveId": .string(id)]
    case "files.saveChunk":
      guard let id = params["saveId"]?.stringValue, let save = saves[id], save.line == line, let bytes,
        params["offset"]?.intValue == save.data.count
      else { throw refusal("staged_save_out_of_order") }
      saves[id]?.data.append(bytes)
    case "files.uploadCommit":
      guard let save = saves.removeValue(forKey: params["saveId"]?.stringValue ?? "") else {
        throw refusal("staged_save_unknown")
      }
      guard save.data.count == save.total else { throw refusal("staged_save_incomplete") }
      try requireFree(save.path)
      files[save.path] = save.data
    case "files.saveAbort": saves[params["saveId"]?.stringValue ?? ""] = nil
    case "files.writeBase64Chunk":
      try requireOwner(params)
      if params["append"] == true {
        files[path]?.append(bytes ?? Data())
      } else {
        try requireFree(path)
        files[path] = bytes
      }
    case "files.commitUpload":
      try requireOwner(params)
      let final = params["finalRelativePath"]?.stringValue ?? ""
      try requireFree(final)
      guard let data = files.removeValue(forKey: params["tempRelativePath"]?.stringValue ?? "") else {
        throw refusal("ENOENT: no such file or directory, rename")
      }
      files[final] = data
    default: throw refusal("Unexpected \(method)")
    }
    return ["ok": true]
  }

  private func entries(of folder: String) -> [JSONValue] {
    func inside(_ path: String) -> String? {
      guard !path.isEmpty else { return nil }
      let parts = path.split(separator: "/")
      return parts.dropLast().joined(separator: "/") == folder ? parts.last.map(String.init) : nil
    }
    func row(_ name: String, isFolder: Bool = false, isLink: Bool = false) -> JSONValue {
      ["name": .string(name), "isDirectory": .bool(isFolder), "isSymlink": .bool(isLink)]
    }
    return folders.compactMap(inside).sorted().map { row($0, isFolder: true) }
      + files.keys.compactMap(inside).sorted().map { row($0) }
      + links.compactMap(inside).sorted().map { row($0, isLink: true) }
  }

  private func chunk(_ path: String, _ params: [String: JSONValue]) throws -> JSONValue {
    guard let file = files[path] else { throw refusal("ENOENT: no such file or directory, open") }
    let start = min(params["offset"]?.intValue ?? 0, file.count)
    let part = file[start..<min(start + (params["length"]?.intValue ?? 0), file.count)]
    return [
      "contentBase64": .string(part.base64EncodedString()), "bytesRead": .int(Int64(part.count)),
      "eof": .bool(start + part.count >= file.count), "size": .int(Int64(file.count)),
      "mtime": .int(stamps[path] ?? 1), "ctime": 1
    ]
  }
}

/// One connection to that server.
actor RemoteLine: OrcaStreamingRpcTransport {
  private let disk: RemoteDisk
  private let address: String
  private var number: Int?
  init(_ disk: RemoteDisk, address: String = "") {
    self.disk = disk
    self.address = address
  }

  func setStateHandler(_ handler: @escaping @Sendable (OrcaRpcTransportState) -> Void) {}
  func connect() async throws { number = try await disk.dial(address) }
  func disconnect(failureReason: String?) async {
    guard let number else { return }
    self.number = nil
    await disk.hangUp(number)
  }
  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) async throws
    -> JSONValue
  {
    guard let number else { throw OrcaRpcError.closed }
    return try await disk.call(method, params ?? [:], on: number)
  }
  func subscribe(
    method: String, params: [String: JSONValue]?,
    onFrame: @escaping @Sendable (OrcaRpcStreamFrame) -> Void
  ) throws -> String { throw OrcaRpcError.invalidResponse }
  func cancelLocalStream(requestId: String) {}
}
