import Foundation

public enum OrcaFileProblem: Error, LocalizedError, Equatable, Sendable {
  case invalidPath, large, changed, unavailable, unsupported
  public var errorDescription: String? {
    switch self {
    case .invalidPath: "Invalid file path"
    case .large: "File exceeds the preview limit"
    case .changed: "File changed on disk"
    case .unavailable: "File unavailable"
    case .unsupported: "Unsupported file type"
    }
  }
}

public struct OrcaFileInfo: Equatable, Sendable {
  public let size: Int
  public let revision: String
  public init(_ raw: JSONValue) throws {
    guard let bytes = raw["size"]?.intValue, bytes >= 0, raw["isDirectory"]?.boolValue == false,
      let modified = raw["mtime"]?.doubleValue
    else { throw OrcaFileProblem.unavailable }
    size = bytes
    let sha = raw["sha"]?.stringValue ?? ""
    revision = "\(modified):\(raw["ctime"]?.doubleValue ?? 0):\(bytes):\(sha)"
  }
}

public struct OrcaFileEntry: Equatable, Sendable {
  public let name: String
  public let directory: Bool
  public let symlink: Bool
  public init?(_ raw: JSONValue) {
    guard let name = raw["name"]?.stringValue, OrcaFileClient.valid(name),
      let directory = raw["isDirectory"]?.boolValue
    else { return nil }
    self.name = name
    self.directory = directory
    symlink = raw["isSymlink"]?.boolValue ?? false
  }
}

public protocol WorkspaceFileTransport: Sendable {
  func list(_ path: [String]) async throws -> [OrcaFileEntry]
  func stat(_ path: [String]) async throws -> OrcaFileInfo
  func data(_ path: [String], size: Int) async throws -> Data
  func status() async throws -> [String: String]
  func original(_ path: [String]) async throws -> String?
  func save(_ path: [String], baseline: String, content: String) async throws
  func search(_ query: String) async throws -> [String]
}

public extension WorkspaceFileTransport {
  func search(_ query: String) async throws -> [String] { [] }
}

public struct OrcaFileClient: WorkspaceFileTransport {
  private let transport: any OrcaUnaryRpcTransport
  private let workspace: OrcaWorkspace.Key

  public init(_ transport: any OrcaUnaryRpcTransport, workspace: OrcaWorkspace.Key) {
    self.transport = transport
    self.workspace = workspace
  }

  public static func valid(_ part: String) -> Bool {
    !part.isEmpty && part != "." && part != ".." && !part.contains("/") && !part.contains("\0")
      && !part.contains("\\") && part.utf8.count <= 4096
  }

  private var selector: JSONValue {
    .string(workspace.worktree.hasPrefix("folder:") ? workspace.worktree : "id:" + workspace.worktree)
  }
  private func parameters(_ path: [String], root: Bool = false) throws -> [String: JSONValue] {
    guard root || !path.isEmpty, path.allSatisfy(Self.valid) else { throw OrcaFileProblem.invalidPath }
    return [
      "worktree": selector, "relativePath": .string(path.joined(separator: "/")), "followSymlinks": false
    ]
  }

  public func list(_ path: [String]) async throws -> [OrcaFileEntry] {
    var params = try parameters(path, root: true)
    params["limit"] = 512
    var entries: [OrcaFileEntry] = []
    var seen = Set<String>()
    while true {
      try Task.checkCancellation()
      let value = try await transport.call(method: "files.readDir", params: params)
      guard let rows = value["entries"]?.arrayValue ?? value.arrayValue else {
        throw OrcaRpcError.invalidResponse
      }
      let previous = entries.count
      for row in rows {
        if let file = OrcaFileEntry(row), seen.insert(file.name).inserted { entries.append(file) }
      }
      guard value["hasMore"]?.boolValue == true else { return entries }
      guard entries.count > previous, let last = rows.last, let name = last["name"],
        let directory = last["isDirectory"]
      else { throw OrcaRpcError.invalidResponse }
      params["after"] = ["name": name, "isDirectory": directory]
    }
  }

  public func stat(_ path: [String]) async throws -> OrcaFileInfo {
    try await OrcaFileInfo(transport.call(method: "files.stat", params: parameters(path)))
  }

  public func search(_ query: String) async throws -> [String] {
    let result = try await transport.call(
      method: "files.searchPaths",
      params: [
        "worktree": selector, "mode": "quick-open", "query": .string(String(query.prefix(256))), "limit": 32,
        "includeIgnored": false, "followSymlinks": false
      ])
    return (result["files"]?.arrayValue ?? []).compactMap { $0["relativePath"]?.stringValue }
  }

  /// The path from this folder, of a file the host knows by an absolute path. Nil when it lies elsewhere.
  /// The host only says where it is. It gives no access to it.
  public func locate(_ path: String) async throws -> [String]? {
    let place = try await transport.call(
      method: "files.resolveTerminalPath",
      params: [
        "worktree": selector, "pathText": .string(path), "crossWorkspace": true, "existenceOnly": true
      ], timeoutSeconds: 10)
    func bare(_ id: String) -> Substring { id.hasPrefix("folder:") ? id.dropFirst(7) : id[...] }
    guard let folder = place["worktree"]?.stringValue, let relative = place.nonemptyString("relativePath"),
      bare(folder) == bare(workspace.worktree)
    else { return nil }
    guard place["exists"] == true, place["isDirectory"] != true else { throw OrcaFileProblem.unavailable }
    let parts = OrcaHostPath.parts(relative)
    guard !parts.isEmpty, parts.allSatisfy(Self.valid) else { return nil }
    return parts
  }

  public func data(_ path: [String], size: Int) async throws -> Data {
    guard (0...268_435_456).contains(size) else { throw OrcaFileProblem.large }
    var result = Data()
    var params = try parameters(path)
    while result.count < size {
      try Task.checkCancellation()
      let length = min(size - result.count, 524_288)
      params["offset"] = .int(Int64(result.count))
      params["length"] = .int(Int64(length))
      let chunk = try await transport.call(method: "files.readChunk", params: params, timeoutSeconds: 20)
      guard let base64 = chunk["contentBase64"]?.stringValue,
        let bytes = Data(base64Encoded: base64), !bytes.isEmpty,
        bytes.count == chunk["bytesRead"]?.intValue, bytes.count <= length
      else { throw OrcaFileProblem.changed }
      result.append(bytes)
      if chunk["eof"]?.boolValue == true && result.count != size { throw OrcaFileProblem.changed }
    }
    return result
  }

  public func status() async throws -> [String: String] {
    let response = try await transport.call(
      method: "git.status", params: ["worktree": selector, "includeLineStats": false])
    var result: [String: String] = [:]
    for row in response["entries"]?.arrayValue ?? [] {
      guard let path = row["path"]?.stringValue, let status = row["status"]?.stringValue else { continue }
      if ["added", "untracked", "copied"].contains(status) {
        result[path] = "A"
      } else if ["modified", "renamed"].contains(status), result[path] == nil {
        result[path] = "M"
      }
    }
    return result
  }

  public func original(_ path: [String]) async throws -> String? {
    let params = try parameters(path)
    let raw = try await transport.call(
      method: "git.diff",
      params: [
        "worktree": selector,
        "filePath": params["relativePath"] ?? "", "staged": false, "compareAgainstHead": true
      ])
    return raw["kind"]?.stringValue == "text" ? raw["originalContent"]?.stringValue : nil
  }

  /// Mirrors shared/file-write/disk-baseline-signature.ts over UTF-16 code units.
  public static func signature(_ value: String) -> String {
    var first: UInt32 = 2166136261
    var second: UInt32 = 84696351
    for scalar in value.utf16 {
      first = (first ^ UInt32(scalar)) &* 16777619
      second = (second ^ UInt32(scalar)) &* 1099511627
    }
    return [String(first, radix: 16), String(second, radix: 16), String(value.utf16.count, radix: 16)].joined(
      separator: "-")
  }

  public func save(_ path: [String], baseline: String, content: String) async throws {
    var params = try parameters(path)
    params["content"] = .string(content)
    params["expectedExecutionHostId"] = .string(workspace.host)
    params["diskPrecondition"] = [
      "expectedSignature": .string(Self.signature(baseline)), "requireLosslessUtf8": true
    ]
    let value = try await transport.call(method: "files.writeIfUnchanged", params: params)
    guard value["ok"]?.boolValue == true else { throw OrcaFileProblem.changed }
  }
}
