import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

/// What a right click in the drawer opened.
struct FileMenuPlace: Equatable {
  /// Nil for the space below the rows, which stands for the root folder.
  let file: WorkspaceFile?
  /// The clicked row in the window. The menu hangs below it.
  let row: CGRect?
  let point: CGPoint
  let actions: [FileAction]
}

// elyx: blocks/right-drawer-tree.elyx#fileMenu
struct FileMenu: View {
  let ui: CompanionUI
  let place: FileMenuPlace

  static let width: CGFloat = 192

  static func height(rows: Int) -> CGFloat { 16 + 28 * CGFloat(rows) + 4 * CGFloat(max(0, rows - 1)) }

  /// 4 pt below its row, or above it where the window ends.
  static func origin(_ place: FileMenuPlace, in size: CGSize) -> CGPoint {
    let height = height(rows: place.actions.count)
    let x = min(place.point.x, size.width - 8 - width)
    guard let row = place.row else { return CGPoint(x: x, y: min(place.point.y, size.height - 8 - height)) }
    let below = row.maxY + 4
    return CGPoint(x: x, y: below + height > size.height - 8 ? max(8, row.minY - 4 - height) : below)
  }

  var body: some View {
    VStack(spacing: 4) {
      ForEach(place.actions, id: \.self) { action in
        ContextRow(title: action.title, icon: action.icon) { ui.perform(action, on: place.file) }
      }
    }.padding(8).frame(width: Self.width).panelSurface()
  }
}

extension FileAction {
  var icon: String {
    switch self {
    case .reveal, .openInFinder: "folder-open"
    case .download: "download"
    case .downloadTo: "folder-down"
    case .upload: "folder-up"
    case .copyPath: "copy"
    case .clearCache: "refresh"
    }
  }
}

extension CompanionUI {
  /// - Parameter point: In the window. Nil where there are no files.
  func fileMenu(at point: CGPoint) -> FileMenuPlace? {
    guard let rows = fileRows, let list = anchors["fileList"], list.contains(point),
      let content = anchors["fileRows"]
    else { return nil }
    return fileMenu(for: rows.index(at: point.y - content.minY), at: point)
  }

  /// - Parameter index: Of a row. Nil for the root folder.
  func fileMenu(for index: Int?, at point: CGPoint? = nil) -> FileMenuPlace? {
    guard let rows = fileRows, let content = anchors["fileRows"], store.files.isBound else { return nil }
    let file = index.map { rows.files[$0] }
    let row = index.map { index in
      CGRect(
        x: content.minX + FileRows.inset,
        y: content.minY + FileRows.inset + CGFloat(index) * FileRows.height,
        width: content.width - 2 * FileRows.inset, height: FileRows.height)
    }
    let start = row.map { CGPoint(x: $0.minX, y: $0.maxY) } ?? content.origin
    return FileMenuPlace(file: file, row: row, point: point ?? start, actions: store.fileMenu(for: file))
  }

  /// - Parameter file: Nil for the root folder.
  func perform(_ action: FileAction, on file: WorkspaceFile? = nil) {
    show(nil)
    let path = file?.components ?? []
    switch action {
    case .reveal, .openInFinder:
      Task {
        do {
          showInFinder(try await store.files.finderTarget(path))
        } catch {
          store.error =
            (error as? WorkspaceFileError) == .unsafe
            ? "This file is outside the folder" : error.localizedDescription
        }
      }
    case .copyPath: if let path = store.files.fullPath(of: path) { ExternalLink.copy(path) }
    case .download: if let file { store.download(file) }
    case .downloadTo: if let file { chooseDestination(of: file) }
    case .upload: chooseUploads(to: path)
    case .clearCache: Task { await store.clearFileCache() }
    }
  }

  /// A file gets a name and a folder, a folder only the folder it goes into.
  private func chooseDestination(of file: WorkspaceFile) {
    guard let download = store.downloader(of: file) else { return }
    if file.isDirectory {
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.canCreateDirectories = true
      panel.allowsMultipleSelection = false
      panel.prompt = "Download"
      // The expanded companion floats above document windows. Never open the panel behind it.
      panel.level = .modalPanel
      panel.begin { reply in
        if reply == .OK, let url = panel.url { _ = download(.folder(url)) }
      }
    } else {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = file.name.replacingOccurrences(of: ":", with: "-")
      panel.canCreateDirectories = true
      panel.isExtensionHidden = false
      panel.prompt = "Download"
      panel.level = .modalPanel
      panel.begin { reply in
        // The panel has asked before it lets an existing file be replaced.
        if reply == .OK, let url = panel.url { _ = download(.file(url, replacing: true)) }
      }
    }
  }

  private func chooseUploads(to folder: [String]) {
    guard let upload = store.uploader(to: folder) else { return }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = true
    panel.allowsMultipleSelection = true
    panel.prompt = "Upload"
    panel.level = .modalPanel
    panel.begin { reply in
      if reply == .OK { upload(panel.urls) }
    }
  }
}

extension FinderTarget {
  /// Finder opens plain folders. Everything else is only selected, because opening it could start a program.
  @MainActor static func show(_ target: FinderTarget) {
    switch target {
    case .folder(let url): NSWorkspace.shared.open(url)
    case .item(let url): NSWorkspace.shared.activateFileViewerSelecting([url])
    }
  }
}
