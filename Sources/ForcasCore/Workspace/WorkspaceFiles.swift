import Combine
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

public protocol WorkspaceFileReading: Sendable {
  func list(scope: FileScope, folder: [String]) async throws -> [WorkspaceFile]
  func validatedURL(scope: FileScope, file: WorkspaceFile) async throws -> URL
}

public actor WorkspaceFileReader: WorkspaceFileReading {
  public init() {}

  private static let safeExtensions: Set<String> = [
    "txt", "md", "markdown", "rst", "pdf", "csv", "tsv", "log", "rtf", "json", "jsonl", "xml",
    "yaml", "yml", "toml", "plist", "ini", "cfg", "conf", "swift", "c", "h", "cpp", "hpp", "m",
    "mm", "cc", "cs", "go", "rs", "java", "kt", "ts", "tsx", "jsx", "css", "scss", "sql",
    "vue", "svelte", "png", "jpg", "jpeg", "gif", "heic", "webp", "tif", "tiff", "avif",
    "wav", "mp3", "m4a", "mp4", "mov", "webm"
  ]
  private static let safeNames: Set<String> = [
    "readme", "license", "changelog", "authors", "notice", "version", "makefile", "dockerfile"
  ]
  private static let keys: Set<URLResourceKey> = [
    .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .isAliasFileKey,
    .isReadableKey, .isExecutableKey
  ]

  public func list(scope: FileScope, folder: [String]) throws -> [WorkspaceFile] {
    let base = try resolve(scope, components: folder, directory: true)
    let entries: [URL]
    do {
      entries = try FileManager.default.contentsOfDirectory(
        at: base, includingPropertiesForKeys: Array(Self.keys), options: [.skipsHiddenFiles]
      )
    } catch CocoaError.fileReadNoPermission {
      throw WorkspaceFileError.denied
    } catch {
      throw WorkspaceFileError.unavailable
    }
    var files: [WorkspaceFile] = []
    for entry in entries {
      try Task.checkCancellation()
      let values = try? entry.resourceValues(forKeys: Self.keys)
      let directory = values?.isDirectory == true && Self.isOrdinary(values)
      files.append(
        .init(
          components: folder + [entry.lastPathComponent], isDirectory: directory,
          canOpen: directory || Self.isDocument(entry, values: values)
        ))
    }
    return files.sorted { lhs, rhs in
      if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
  }

  public func validatedURL(scope: FileScope, file: WorkspaceFile) throws -> URL {
    guard !file.isDirectory, !file.components.isEmpty else { throw WorkspaceFileError.unsafe }
    return try resolve(scope, components: file.components, directory: false)
  }

  /// A file selected in the explorer may have no built-in renderer. It must still be
  /// an ordinary, readable, non-executable document under the selected local root.
  func previewURL(scope: FileScope, path: [String]) throws -> URL {
    guard !path.isEmpty else { throw WorkspaceFileError.unsafe }
    return try resolve(scope, components: path, directory: false, allowUnlistedDocument: true)
  }

  private static func isOrdinary(_ values: URLResourceValues?) -> Bool {
    values?.isSymbolicLink == false && values?.isAliasFile != true && values?.isPackage != true
  }

  private static func isDocument(_ url: URL, values: URLResourceValues?) -> Bool {
    isOrdinary(values) && values?.isRegularFile == true && values?.isExecutable == false
      && values?.isReadable == true
      && (safeExtensions.contains(url.pathExtension.lowercased())
        || safeNames.contains(url.lastPathComponent.lowercased()))
  }

  private func resolve(
    _ scope: FileScope, components: [String], directory: Bool, allowUnlistedDocument: Bool = false
  ) throws -> URL {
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
        if directory || offset != components.count - 1 {
          guard values.isDirectory == true else { throw WorkspaceFileError.unsafe }
          guard values.isReadable == true else { throw WorkspaceFileError.denied }
        } else if allowUnlistedDocument {
          guard values.isRegularFile == true, values.isReadable == true, values.isExecutable == false else {
            throw WorkspaceFileError.unsafe
          }
        } else if !Self.isDocument(url, values: values) {
          throw WorkspaceFileError.unsafe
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

@MainActor
public final class FileBrowser: ObservableObject {
  @Published public private(set) var files: [WorkspaceFile] = []
  @Published public private(set) var folder: [String] = []
  @Published public private(set) var error: WorkspaceFileError?
  @Published public private(set) var isLoading = false
  @Published public private(set) var lastOpened: WorkspaceFile?
  private var request = UUID()
  private let reader: any WorkspaceFileReading
  private var scope: FileScope?

  public init(reader: any WorkspaceFileReading = WorkspaceFileReader()) { self.reader = reader }

  public func load(_ next: FileScope?, folder path: [String] = []) async {
    let id = UUID()
    request = id
    scope = next
    folder = path
    files = []
    lastOpened = nil
    error = nil
    isLoading = next != nil
    guard let next else { return }
    defer { if request == id { isLoading = false } }
    do {
      let entries = try await reader.list(scope: next, folder: path)
      guard request == id, !Task.isCancelled else { return }
      files = entries
    } catch {
      guard request == id, !Task.isCancelled else { return }
      self.error = error as? WorkspaceFileError ?? .unavailable
    }
  }

  public func open(_ file: WorkspaceFile, in target: FileScope?, using open: @MainActor (URL) async -> Bool)
    async
  {
    guard let target, scope == target, files.contains(file), file.canOpen else { return }
    if file.isDirectory {
      await load(target, folder: file.components)
      return
    }
    let id = request
    do {
      let url = try await reader.validatedURL(scope: target, file: file)
      guard id == request, !Task.isCancelled else { return }
      let success = await open(url)
      guard id == request, !Task.isCancelled else { return }
      lastOpened = success ? file : nil
      error = success ? nil : .openFailed
    } catch {
      guard id == request, !Task.isCancelled else { return }
      lastOpened = nil
      self.error = error as? WorkspaceFileError ?? .unavailable
    }
  }
}
