import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI
import UniformTypeIdentifiers

/// A file on a server that Finder gets once it was dropped. Nothing is asked for before that.
final class FilePromise: NSObject, NSFilePromiseProviderDelegate, Sendable {
  private let name: String
  let write: @MainActor @Sendable (URL) async throws -> Void
  /// Finder waits here, so the window stays free.
  private let queue = OperationQueue()

  init(name: String, write: @escaping @MainActor @Sendable (URL) async throws -> Void) {
    self.name = name
    self.write = write
    super.init()
    queue.qualityOfService = .userInitiated
  }

  /// Nil when these files can't be fetched.
  @MainActor convenience init?(_ file: WorkspaceFile, in store: CompanionStore) {
    guard let download = store.downloader(of: file) else { return nil }
    self.init(name: Self.fileName(file.name)) { url in
      // Finder has already picked a free name. The transfer never replaces what is there all the same.
      _ = try await download(.file(url, replacing: false)).finished()
    }
  }

  /// A colon is what Finder shows as a slash.
  static func fileName(_ name: String) -> String {
    let clean = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    return ["", ".", ".."].contains(clean) ? "untitled" : clean
  }

  /// A promise has to be for data or for a folder.
  static func contentType(of file: WorkspaceFile) -> UTType {
    guard !file.isDirectory else { return .folder }
    let type = UTType(filenameExtension: (file.name as NSString).pathExtension)
    return type.flatMap { $0.isDynamic || !$0.conforms(to: .data) ? nil : $0 } ?? .data
  }

  /// The provider keeps its delegate only weakly, and it is asked after the drag is over.
  @MainActor func provider(for file: WorkspaceFile) -> NSFilePromiseProvider {
    let provider = NSFilePromiseProvider(fileType: Self.contentType(of: file).identifier, delegate: self)
    provider.userInfo = self
    return provider
  }

  nonisolated func filePromiseProvider(
    _ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String
  ) -> String {
    name
  }

  nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }

  nonisolated func filePromiseProvider(
    _ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL
  ) async throws {
    try await write(url)
  }
}

/// Lies over a row of a server's files. SwiftUI can't start a drag with a promise.
struct FileDragSource: NSViewRepresentable {
  let file: WorkspaceFile
  let promise: () -> FilePromise?
  let click: () -> Void
  let dragging: (Bool) -> Void
  @Environment(\.colorScheme) private var scheme

  func makeNSView(context: Context) -> FileDragView { FileDragView() }

  func updateNSView(_ view: FileDragView, context: Context) {
    let (file, promise, scheme) = (self.file, self.promise, self.scheme)
    view.click = click
    view.dragging = dragging
    view.item = { promise()?.provider(for: file) }
    view.image = { FileDragView.image(of: file, scheme: scheme) }
  }
}

final class FileDragView: NSView, NSDraggingSource {
  /// Less movement than this is a click.
  static let slack: CGFloat = 5

  var click: () -> Void = {}
  var dragging: (Bool) -> Void = { _ in }
  var item: () -> NSFilePromiseProvider? = { nil }
  var image: () -> NSImage? = { nil }
  private var press: NSEvent?

  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  /// Only a press of the main button. Hovering, scrolling and VoiceOver go to the row below.
  override func hitTest(_ point: NSPoint) -> NSView? {
    NSApp.currentEvent?.type == .leftMouseDown ? super.hitTest(point) : nil
  }

  override func mouseDown(with event: NSEvent) { press = event }

  override func mouseDragged(with event: NSEvent) {
    guard let press else { return }
    let (start, now) = (press.locationInWindow, event.locationInWindow)
    guard hypot(now.x - start.x, now.y - start.y) > Self.slack else { return }
    self.press = nil
    guard let provider = item() else { return }
    let content = NSDraggingItem(pasteboardWriter: provider)
    let picture = image()
    let size = picture?.size ?? bounds.size
    let point = convert(start, from: nil)
    content.setDraggingFrame(
      CGRect(x: point.x - 24, y: point.y - size.height / 2, width: size.width, height: size.height),
      contents: picture)
    dragging(true)
    beginDraggingSession(with: [content], event: press, source: self)
  }

  override func mouseUp(with event: NSEvent) {
    guard press != nil else { return }
    press = nil
    if bounds.contains(convert(event.locationInWindow, from: nil)) { click() }
  }

  func draggingSession(
    _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
  ) -> NSDragOperation {
    context == .outsideApplication ? .copy : []
  }

  func draggingSession(
    _ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation
  ) {
    dragging(false)
  }

  // elyx: blocks/right-drawer-tree.elyx#treeFileDragging
  static func image(of file: WorkspaceFile, scheme: ColorScheme) -> NSImage? {
    let renderer = ImageRenderer(content: FileDragImage(file: file).environment(\.colorScheme, scheme))
    renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
    return renderer.nsImage
  }
}

private struct FileDragImage: View {
  let file: WorkspaceFile
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 6) {
      FileIcon(file)
      Text(verbatim: file.name).font(CompanionType.caption.regular).foregroundStyle(glass.primary)
        .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
    }.padding(.horizontal, 8).frame(width: 128, height: 24)
      .background { LiftedSurface() }.padding(12)
  }
}
