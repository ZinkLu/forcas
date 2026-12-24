import Foundation
import OrcaProtocol

/// Everything the menus of the files offer, besides opening one here.
public enum FileAction: Hashable, Sendable {
  case reveal
  case openInFinder
  case download
  case downloadTo
  case upload
  case copyPath
  case clearCache

  public var title: String {
    switch self {
    case .reveal: "Reveal in Finder"
    case .openInFinder: "Open in Finder"
    case .download: "Download"
    case .downloadTo: "Download to…"
    case .upload: "Upload Files…"
    case .copyPath: "Copy Path"
    case .clearCache: "Clear Cache"
    }
  }
}

/// Where the files on screen lie. That decides what can be done with them.
public enum FileAccess: Equatable, Sendable {
  /// On this Mac. Finder does the rest.
  case mac
  /// On a paired server. Its paths mean nothing to Finder.
  case server(canUpload: Bool)
  /// On a server that only lets them be looked at, such as one that is reached through SSH alone.
  case lookOnly

  /// The icon in the header. It stands for the root folder, which a search covers.
  public func header(searching: Bool = false) -> FileAction? {
    guard !searching else { return nil }
    switch self {
    case .mac: return .openInFinder
    case .server(let canUpload): return canUpload ? .upload : nil
    case .lookOnly: return nil
    }
  }

  /// Whether files from Finder can be dropped on the tree.
  public func takesDrops(searching: Bool = false) -> Bool { header(searching: searching) == .upload }

  /// - Parameters:
  ///   - file: Nil for the space below the rows, which stands for the root folder.
  ///   - isPackage: A folder that Finder shows as one thing. Opening an app would start it.
  public func menu(for file: WorkspaceFile?, isPackage: Bool = false) -> [FileAction] {
    let isFolder = file?.isDirectory ?? true
    switch self {
    case .mac: return [isFolder && !isPackage ? .openInFinder : .reveal, .copyPath]
    case .server(let canUpload):
      var actions: [FileAction] = file == nil ? [] : [.download, .downloadTo]
      if isFolder, canUpload { actions.append(.upload) }
      actions.append(.copyPath)
      if file == nil { actions.append(.clearCache) }
      return actions
    case .lookOnly: return file == nil ? [.copyPath, .clearCache] : [.copyPath]
    }
  }
}

/// What Finder should do with something on this Mac.
public enum FinderTarget: Equatable, Sendable {
  /// A plain folder to open.
  case folder(URL)
  /// Something to select. Opening it could start a program.
  case item(URL)
}

extension FileScope {
  /// `.app` and the like are folders too.
  func isPackage(_ path: [String]) -> Bool {
    guard let localRoot, path.allSatisfy(OrcaFileClient.valid) else { return false }
    return Self.isPackage(
      path.reduce(URL(fileURLWithPath: localRoot, isDirectory: true)) { $0.appendingPathComponent($1) })
  }

  private static func isPackage(_ url: URL) -> Bool {
    url.pathExtension.lowercased() == "app"
      || (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
  }

  /// Looks at a path once more, right before Finder gets it. It has to lie in the folder on screen, with
  /// no link on the way. Hidden files and programs are fine here, because Finder only shows them.
  /// - Throws: `WorkspaceFileError`
  func finderTarget(_ path: [String]) async throws -> FinderTarget {
    guard let localRoot else { throw WorkspaceFileError.remote }
    guard path.allSatisfy(OrcaFileClient.valid), !localRoot.split(separator: "/").contains("..") else {
      throw WorkspaceFileError.unsafe
    }
    var url = URL(fileURLWithPath: localRoot, isDirectory: true).resolvingSymlinksInPath()
    guard url.path != "/" else { throw WorkspaceFileError.unsafe }
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
    do {
      var values = try url.resourceValues(forKeys: keys)
      for name in path {
        url = url.appendingPathComponent(name)
        values = try url.resourceValues(forKeys: keys)
        guard values.isSymbolicLink == false else { throw WorkspaceFileError.unsafe }
      }
      return values.isDirectory == true && !Self.isPackage(url) ? .folder(url) : .item(url)
    } catch let error as WorkspaceFileError {
      throw error
    } catch CocoaError.fileReadNoPermission {
      throw WorkspaceFileError.denied
    } catch {
      throw WorkspaceFileError.unavailable
    }
  }
}
