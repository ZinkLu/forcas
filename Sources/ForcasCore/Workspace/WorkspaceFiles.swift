import Foundation
import OrcaProtocol

public struct FileScope: Equatable, Sendable, Hashable {
  public let workspace: OrcaWorkspace.Key
  public let localRoot: String?

  public init(workspace: OrcaWorkspace, runtimeIsLocal: Bool) {
    self.workspace = workspace.id
    if runtimeIsLocal, workspace.id.host == "local", let path = workspace.path, path.hasPrefix("/") {
      localRoot = path
    } else {
      localRoot = nil
    }
  }
}

public struct WorkspaceFile: Identifiable, Equatable, Sendable {
  public var id: [String] { components }
  public var name: String { components.last ?? "" }
  public let components: [String]
  public let isDirectory: Bool
  public let canOpen: Bool
}

public enum WorkspaceFileError: Error, Equatable, LocalizedError {
  case remote
  case unsafe
  case unavailable
  case denied
  case openFailed

  public var errorDescription: String? {
    switch self {
    case .remote: return "Remote files aren’t available on this Mac."
    case .unsafe: return "Only regular documents inside this workspace can be opened."
    case .denied: return "No permission to read this folder."
    case .unavailable: return "Folder or file is unavailable."
    case .openFailed: return "The default app couldn’t open this file."
    }
  }
}

public actor WorkspaceFileReader {
  public init() {}

  private static let keys: Set<URLResourceKey> = [
    .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .isAliasFileKey,
    .isReadableKey, .isExecutableKey
  ]

  /// A file selected in the explorer may have no built-in renderer. It must still be
  /// an ordinary, readable, non-executable document under the selected local root.
  func previewURL(scope: FileScope, path: [String]) throws -> URL {
    guard !path.isEmpty else { throw WorkspaceFileError.unsafe }
    return try resolve(scope, components: path)
  }

  private static func isOrdinary(_ values: URLResourceValues?) -> Bool {
    values?.isSymbolicLink == false && values?.isAliasFile != true && values?.isPackage != true
  }

  private func resolve(_ scope: FileScope, components: [String]) throws -> URL {
    guard let path = scope.localRoot else { throw WorkspaceFileError.remote }
    guard !path.contains("\0"), !path.split(separator: "/").contains("..") else {
      throw WorkspaceFileError.unsafe
    }
    let declared = URL(fileURLWithPath: path, isDirectory: true)
    let root = declared.standardizedFileURL.resolvingSymlinksInPath()
    guard root.path != "/" else { throw WorkspaceFileError.unsafe }
    var url = root
    do {
      guard try declared.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
        throw WorkspaceFileError.unsafe
      }
      let base = try root.resourceValues(forKeys: Self.keys)
      guard base.isDirectory == true, base.isPackage != true else { throw WorkspaceFileError.unsafe }
      guard base.isReadable == true else { throw WorkspaceFileError.denied }
      for (offset, name) in components.enumerated() {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\0") else {
          throw WorkspaceFileError.unsafe
        }
        url = url.appendingPathComponent(name)
        let values = try url.resourceValues(forKeys: Self.keys)
        guard Self.isOrdinary(values), url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else {
          throw WorkspaceFileError.unsafe
        }
        if offset != components.count - 1 {
          guard values.isDirectory == true else { throw WorkspaceFileError.unsafe }
          guard values.isReadable == true else { throw WorkspaceFileError.denied }
        } else {
          guard values.isRegularFile == true, values.isReadable == true, values.isExecutable == false else {
            throw WorkspaceFileError.unsafe
          }
        }
      }
      return url
    } catch let error as WorkspaceFileError {
      throw error
    } catch CocoaError.fileReadNoPermission {
      throw WorkspaceFileError.denied
    } catch {
      throw WorkspaceFileError.unavailable
    }
  }
}
