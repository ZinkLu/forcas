import Foundation

/// One repository or folder registered with a host.
public struct OrcaRepository: Identifiable, Equatable, Sendable {
  public let id: String
  /// The host's own spelling. It can differ from what was typed: a subfolder becomes its repository.
  public let path: String
  public let name: String
  public let isFolder: Bool
  /// `local`, or the SSH target this Orca reaches it through.
  public let host: String

  public init?(_ raw: JSONValue?) {
    guard let raw, let id = raw.nonemptyString("id"), let path = raw.nonemptyString("path") else {
      return nil
    }
    self.id = id
    self.path = path
    name = raw.nonemptyString("displayName") ?? OrcaHostPath.name(path)
    isFolder = raw["kind"] == "folder"
    host =
      raw.nonemptyString("executionHostId") ?? raw.nonemptyString("connectionId").map { "ssh:" + $0 }
      ?? "local"
  }
}

/// A folder on a host, for picking or checking a path.
public struct OrcaServerFolder: Equatable, Sendable {
  public struct Entry: Equatable, Sendable {
    public let name: String
    public let isFolder: Bool
    public let isRepository: Bool
  }

  /// The full path. The host writes out `~` here, and nowhere else.
  public let path: String
  public let isRepository: Bool
  public let entries: [Entry]

  init?(_ raw: JSONValue) {
    guard let path = raw.nonemptyString("resolvedPath"), OrcaHostPath.isAbsolute(path) else { return nil }
    self.path = path
    isRepository = raw["isGitRepo"] == true
    entries = raw.entries("entries") { row in
      row.nonemptyString("name").map {
        Entry(name: $0, isFolder: row["isDirectory"] == true, isRepository: row["isGitRepo"] == true)
      }
    }
  }
}

/// Where a clone would go, checked before it starts.
public struct OrcaCloneTarget: Equatable, Sendable {
  public enum Conflict: String, Sendable {
    case otherRepository = "other-repository"
    case notEmpty = "not-empty"
  }

  public let folderName: String
  /// Nil when the folder is free, or already holds this same repository.
  public let conflict: Conflict?
  public let suggestion: String?
  /// The host can't cancel a clone into a folder that is already there.
  public let exists: Bool

  init?(_ raw: JSONValue?) {
    guard let raw, let folder = raw.nonemptyString("folderName") else { return nil }
    folderName = folder
    conflict =
      raw["status"] == "taken" ? raw["reason"]?.stringValue.flatMap(Conflict.init) ?? .notEmpty : nil
    suggestion = raw.nonemptyString("suggestedFolderName")
    exists = raw["existingDirectory"] == true
  }
}

public enum OrcaCloneResult: Equatable, Sendable {
  case added(OrcaRepository)
  case cancelled
}

public enum OrcaCloneCancellation: String, Sendable { case cancelled, finished, unconfirmed }

/// Adds projects to the host this connection reaches. A request can't name another host: Orca reads any
/// other host as itself, and would clone onto the wrong computer without an error.
public struct ProjectClient: Sendable {
  private let client: any OrcaUnaryRpcTransport
  private let capabilities: OrcaHostCapabilities
  /// Only a paired connection has the identity a cancel needs.
  private let isPaired: Bool

  public init(_ client: any OrcaUnaryRpcTransport, capabilities: OrcaHostCapabilities, isPaired: Bool) {
    self.client = client
    self.capabilities = capabilities
    self.isPaired = isPaired
  }

  public func hasGit() async throws -> Bool {
    try await client.call(method: "repo.gitAvailable")["available"] != false
  }

  /// The folder a clone goes into unless the person picks another.
  public func defaultParent() async throws -> String {
    do {
      let result = try await client.call(method: "repo.defaultCreateParent")
      guard let path = result.nonemptyString("parentPath") else { throw OrcaRpcError.invalidResponse }
      return path
    } catch let error as OrcaRpcError where error.code == "method_not_found" {
      let home = try await browse("").path
      return OrcaHostPath.join(OrcaHostPath.join(home, "orca"), "projects")
    }
  }

  /// - Parameter path: May start with `~`. Empty is the home folder.
  public func browse(_ path: String) async throws -> OrcaServerFolder {
    let result = try await client.call(
      method: "files.browseServerDir", params: ["path": .string(path), "markGitRepos": true])
    guard let folder = OrcaServerFolder(result) else { throw OrcaRpcError.invalidResponse }
    return folder
  }

  /// - Returns: Nil when an older host can't check. The clone itself still reports a taken folder.
  public func checkClone(_ url: String, into parent: String, folder: String? = nil) async throws
    -> OrcaCloneTarget?
  {
    do {
      let result = try await client.call(
        method: "repo.checkCloneTarget", params: try Self.fields(url, parent, folder))
      guard let target = OrcaCloneTarget(result["target"]) else { throw OrcaRpcError.invalidResponse }
      return target
    } catch let error as OrcaRpcError where error.code == "method_not_found" { return nil }
  }

  /// Whether this clone can be stopped once it runs.
  public func canCancel(_ target: OrcaCloneTarget?) -> Bool {
    isPaired && capabilities.has(.cancellableClone) && target?.exists == false
  }

  /// - Parameter operation: Names this clone for `cancelClone`. Pass it only when `canCancel` allows.
  public func clone(_ url: String, into parent: String, folder: String?, operation: UUID? = nil) async throws
    -> OrcaCloneResult
  {
    var params = try Self.fields(url, parent, folder)
    if let operation { params["operationId"] = .string(operation.uuidString.lowercased()) }
    let result = try await client.call(
      method: operation == nil ? "repo.clone" : "repo.cloneCancellable", params: params,
      timeoutSeconds: OrcaRpcTimeout.clone)
    if result["cancelled"] == true { return .cancelled }
    guard let repository = OrcaRepository(result["repo"]) else { throw OrcaRpcError.invalidResponse }
    return .added(repository)
  }

  public func cancelClone(_ operation: UUID) async throws -> OrcaCloneCancellation {
    let result = try await client.call(
      method: "repo.cloneCancel", params: ["operationId": .string(operation.uuidString.lowercased())])
    return result["outcome"]?.stringValue.flatMap(OrcaCloneCancellation.init)
      ?? (result["cancelled"] == true ? .cancelled : .unconfirmed)
  }

  /// Adds a folder that is already on the host.
  /// - Parameter isRepository: From `browse`. Without it Orca expects a repository and refuses a folder.
  public func add(_ path: String, isRepository: Bool, name: String? = nil) async throws -> OrcaRepository {
    guard Self.isUsable(path) else { throw OrcaProjectProblem.relativePath }
    var params: [String: JSONValue] = ["path": .string(path), "kind": isRepository ? "git" : "folder"]
    if let name = name?.nonEmpty { params["displayName"] = .string(name) }
    let result = try await client.call(
      method: "repo.add", params: params, timeoutSeconds: OrcaRpcTimeout.addProject)
    if let reason = result.nonemptyString("error") {
      throw OrcaRpcError.rpcError(code: "runtime_error", message: reason)
    }
    guard let repository = OrcaRepository(result["repo"]) else { throw OrcaRpcError.invalidResponse }
    return repository
  }

  public func repositories() async throws -> [OrcaRepository] {
    let result = try await client.call(method: "repo.list")
    guard result["repos"]?.arrayValue != nil else { throw OrcaRpcError.invalidResponse }
    return result.entries("repos") { OrcaRepository($0) }
  }

  /// A full path, as every call but `browse` needs. Orca does not write out `~`.
  public static func isUsable(_ path: String) -> Bool {
    OrcaHostPath.isAbsolute(path) && !path.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
  }

  /// A URL Git reads as an address. A leading `-` would be an option.
  public static func isCloneURL(_ url: String) -> Bool {
    !url.isEmpty && !url.hasPrefix("-") && url.utf8.count <= 4096
      && !url.unicodeScalars.contains { $0.properties.isWhitespace || $0.value < 32 || $0.value == 127 }
  }

  private static func fields(_ url: String, _ parent: String, _ folder: String?) throws -> [String: JSONValue]
  {
    guard isCloneURL(url) else { throw OrcaProjectProblem.badURL }
    guard isUsable(parent) else { throw OrcaProjectProblem.relativePath }
    var params: [String: JSONValue] = ["url": .string(url), "destination": .string(parent)]
    if let folder = folder?.nonEmpty { params["folderName"] = .string(folder) }
    return params
  }
}

/// What is wrong with a form, found before anything is sent.
public enum OrcaProjectProblem: Error, Equatable, LocalizedError, Sendable {
  case relativePath
  case badURL

  public var errorDescription: String? {
    switch self {
    case .relativePath: "Enter a full path, like /home/me/projects."
    case .badURL: "Enter a Git URL."
    }
  }
}
