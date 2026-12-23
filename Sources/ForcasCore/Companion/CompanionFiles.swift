import Foundation
import OrcaProtocol

/// The files in the drawer as things to move between two computers.
extension CompanionStore {
  /// An upload needs a server that checks which computer a write is meant for. Older ones do not.
  public var fileAccess: FileAccess {
    if files.isOnThisMac { return .mac }
    guard let place = files.place else { return .lookOnly }
    return .server(
      canUpload: server(of: place)?.connection.capabilities?.has(.fileMutations) == true)
  }

  /// - Parameter file: Nil for the space below the rows.
  public func fileMenu(for file: WorkspaceFile?) -> [FileAction] {
    fileAccess.menu(
      for: file, isPackage: file.map { $0.isDirectory && files.isPackage($0.components) } ?? false)
  }

  /// Every transfer with the server whose files are open, also those of another chat or project.
  public var fileTransfers: [FileTransfer] { files.place.map { transfers.rows(on: $0.host) } ?? [] }

  /// Starts one row for everything that was chosen or dropped together.
  /// - Parameter folder: From the root of the files on screen.
  public func upload(_ urls: [URL], to folder: [String] = []) { uploader(to: folder)?(urls) }

  /// - Returns: Nil when these files can't be fetched.
  @discardableResult
  public func download(
    _ file: WorkspaceFile, to destination: DownloadDestination = .downloads
  ) -> FileTransfer? {
    downloader(of: file)?(destination)
  }

  /// An upload that waits for a panel. It stays with these files, whatever is on screen by then.
  public func uploader(to folder: [String]) -> (@MainActor @Sendable ([URL]) -> Void)? {
    guard fileAccess.takesDrops(), let place = files.place else { return nil }
    return { [transfers] urls in
      if !urls.isEmpty { transfers.upload(urls, to: folder, in: place) }
    }
  }

  /// A download that waits for a panel or for the end of a drag. It stays with this file.
  public func downloader(
    of file: WorkspaceFile
  ) -> (@MainActor @Sendable (DownloadDestination) -> FileTransfer)? {
    guard let place = files.place else { return nil }
    return { [transfers] destination in
      transfers.download(file.components, isFolder: file.isDirectory, from: place, to: destination)
    }
  }

  /// Deletes the copies this Mac keeps of files on servers. Unsaved edits are not among them.
  public func clearFileCache() async { await RemoteFileCache.shared.removeAll() }

  private func server(of place: TransferPlace) -> ForcasStore? {
    directory.sources.first { $0.session.transferHost == place.host }?.session
  }

  /// The menus ask what a server can do as soon as its files are on screen.
  func readFileAccess(to place: TransferPlace?) async {
    guard let place else { return }
    _ = try? await server(of: place)?.connection.readCapabilities()
  }

  /// Hidden files that an upload could not delete when the server left. Now it can.
  func cleanTransfers(on session: ForcasStore) async {
    guard let host = session.transferHost, let dial = session.transferDial() else { return }
    await transfers.clean(host, dial: dial)
  }

  func uploadArrived(in place: TransferPlace) {
    guard let open = files.place, open.host == place.host, open.workspace == place.workspace else { return }
    Task { await files.refresh() }
  }
}
