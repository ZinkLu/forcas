import AppKit
import ForcasChatUI
import ForcasCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The folder that files from Finder would land in while they are held over the tree.
@MainActor
@Observable
final class FileDropTarget {
  /// More at once is almost always a mistake, and Orca takes no more either.
  static let limit = 256

  /// From the root of the tree, which is empty itself. Nil while nothing is held here.
  private(set) var folder: [String]?
  @ObservationIgnored private let pause: Duration
  @ObservationIgnored private var waiting: (folder: [String], task: Task<Void, Never>)?
  /// What opened only because files were held over it, the outermost first.
  @ObservationIgnored private var opened: [[String]] = []

  init(pause: Duration = .milliseconds(500)) { self.pause = pause }

  /// - Parameters:
  ///   - closed: The folder under the pointer, if it could still open.
  ///   - toggle: Opens or closes a folder of the tree.
  func move(to next: [String], closed: Bool, toggle: @escaping @MainActor ([String]) -> Void) {
    if folder != next { folder = next }
    close(except: next, toggle)
    guard closed else { return stopWaiting() }
    guard waiting?.folder != next else { return }
    stopWaiting()
    let task = Task { [weak self, pause] in
      do { try await Task.sleep(for: pause) } catch { return }
      guard let self, self.folder == next else { return }
      waiting = nil
      opened.append(next)
      toggle(next)
    }
    waiting = (next, task)
  }

  func leave(_ toggle: @MainActor ([String]) -> Void) {
    stopWaiting()
    folder = nil
    close(except: nil, toggle)
  }

  /// The folder that got the files stays open.
  /// - Returns: Nil when nothing was held here.
  func drop(_ toggle: @MainActor ([String]) -> Void) -> [String]? {
    stopWaiting()
    let target = folder
    folder = nil
    close(except: target, toggle)
    opened = []
    return target
  }

  private func stopWaiting() {
    waiting?.task.cancel()
    waiting = nil
  }

  private func close(except target: [String]?, _ toggle: @MainActor ([String]) -> Void) {
    while let last = opened.last, target?.starts(with: last) != true {
      opened.removeLast()
      toggle(last)
    }
  }
}

/// Takes files from Finder. Rows dragged out of the tree are promises without a file, so they never fit.
struct FileDrop: DropDelegate {
  let target: FileDropTarget
  let rows: FileRows
  let isAllowed: Bool
  let isOpen: ([String]) -> Bool
  let toggle: @MainActor ([String]) -> Void
  let upload: ([URL], [String]) -> Void

  /// Read at once, in the order Finder lists them. Item providers would hand them over one by one, later.
  static func files(on board: NSPasteboard = NSPasteboard(name: .drag)) -> [URL] {
    board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
  }

  func validateDrop(info: DropInfo) -> Bool {
    isAllowed && info.hasItemsConforming(to: [.fileURL])
      && info.itemProviders(for: [.fileURL]).count <= FileDropTarget.limit
  }

  func dropEntered(info: DropInfo) { move(to: info.location.y) }

  func dropUpdated(info: DropInfo) -> DropProposal? {
    move(to: info.location.y)
    return DropProposal(operation: .copy)
  }

  func dropExited(info: DropInfo) { target.leave(toggle) }

  func performDrop(info: DropInfo) -> Bool {
    move(to: info.location.y)
    let files = Self.files()
    guard let folder = target.drop(toggle), !files.isEmpty else { return false }
    upload(files, folder)
    return true
  }

  func move(to y: CGFloat) {
    let row = rows.index(at: y).map { rows.files[$0] }
    let folder = rows.folder(at: y)
    target.move(to: folder, closed: row?.isDirectory == true && !isOpen(folder), toggle: toggle)
  }
}

/// Names the landing folder, also when its row has scrolled away.
// elyx: blocks/right-drawer-tree.elyx#dropHint
struct DropHint: View {
  let folder: String
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      Glyph("folder-up")
      Text(verbatim: "Upload to " + folder).font(CompanionType.caption.medium)
        .lineLimit(1).truncationMode(.middle)
    }.foregroundStyle(glass.primary).padding(.horizontal, 12).frame(height: 28)
      .glassSurface(.control, in: Capsule()).padding(.horizontal, 8)
      .allowsHitTesting(false)
  }
}
