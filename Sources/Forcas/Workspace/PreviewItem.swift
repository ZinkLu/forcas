import ForcasChatUI
import ForcasCore
import Foundation
import Observation
import OrcaProtocol

/// One thing that a preview window shows, and how to read it again.
@MainActor
struct PreviewItem {
  /// Two clicks on the same thing have the same key, so they share one window.
  enum Key: Hashable {
    case page(session: String, file: String)
    case text(String)
    case pictures([OrcaChatImage])
    case file(CompanionTarget?, [String])
  }

  enum Phase: Equatable {
    case loading
    case shown(PreviewContent)
    case file(WorkspaceDocument)
    /// The file or its chat is gone.
    case missing
    /// With its text, when a browser can still open it.
    case tooLarge(String?)
    case failed

    init(_ page: OrcaVisualPage) {
      switch page {
      case .page(let html): self = .shown(.page(html))
      case .missing: self = .missing
      case .tooLarge: self = .tooLarge(nil)
      case .failed: self = .failed
      }
    }

    /// Nil: the editor or the default app is the place for it.
    init?(_ document: WorkspaceDocument) {
      switch document.content {
      case .text(let text, _):
        switch document.suffix {
        case "html", "htm":
          self = text.utf8.count <= OrcaVisualPage.limit ? .shown(.page(text)) : .tooLarge(text)
        case "md", "markdown", "mdown": self = .shown(.markdown(text))
        case "mmd", "mermaid": self = .shown(.diagram(text))
        default: return nil
        }
      case .pdf, .image, .audio, .video: self = .file(document)
      case .binary: return nil
      }
    }
  }

  let key: Key
  let title: String
  /// What the bar says after the title, such as `HTML`.
  let kind: String
  /// The name of the copy that a browser opens.
  var fileName = "preview.html"
  /// Where the content comes from, for the words after a failure.
  var host = "Orca"
  var callbacks = ChatCallbacks()
  let read: @MainActor () async -> Phase

  /// A page that the Agent drew. Its window stays when another chat is shown.
  static func page(
    _ file: String, title: String, session: String, host: String, callbacks: ChatCallbacks,
    read: @escaping @MainActor () async -> OrcaVisualPage
  ) -> PreviewItem {
    PreviewItem(
      key: .page(session: session, file: file), title: title, kind: "HTML", fileName: file, host: host,
      callbacks: callbacks, read: { Phase(await read()) })
  }

  static func content(_ content: PreviewContent, callbacks: ChatCallbacks) -> PreviewItem {
    let words: (key: Key, title: String, kind: String) =
      switch content {
      case .page(let html): (.text(html), "Page", "HTML")
      case .diagram(let source): (.text(source), "Diagram", "Mermaid")
      case .markdown(let text): (.text(text), "Document", "Markdown")
      case .pictures(let images, let index):
        (.pictures(images), alt(of: index, in: images) ?? "Image", images.count > 1 ? "Images" : "Image")
      }
    return PreviewItem(
      key: words.key, title: words.title, kind: words.kind, callbacks: callbacks, read: { .shown(content) })
  }

  private static func alt(of index: Int, in images: [OrcaChatImage]) -> String? {
    guard images.indices.contains(index), let alt = images[index].alt, !alt.isEmpty else { return nil }
    return alt
  }

  /// The open file. Refresh shows its latest saved text, for as long as it stays open.
  static func document(
    _ document: WorkspaceDocument, of target: CompanionTarget?, in files: WorkspaceExplorer,
    callbacks: ChatCallbacks
  ) -> PreviewItem? {
    guard let first = Phase(document) else { return nil }
    let kind =
      switch first {
      case .shown(.markdown(_)): "Markdown"
      case .shown(.diagram(_)): "Mermaid"
      default: document.suffix == "htm" ? "HTML" : document.suffix.uppercased()
      }
    return PreviewItem(
      key: .file(target, document.path), title: document.name, kind: kind,
      fileName: document.name, callbacks: callbacks,
      read: { [weak files] in
        var phase = first
        if let latest = files?.document, latest.path == document.path { phase = Phase(latest) ?? first }
        guard case .shown(.page(let html)) = phase, let files else { return phase }
        return .shown(.page(await files.filled(html, at: document.path)))
      })
  }
}

/// What one preview window has read, and the copy it made for a browser.
@MainActor @Observable
final class PreviewModel {
  let find = PaneFind()
  var canFind: Bool {
    switch phase {
    case .shown(.page), .shown(.diagram), .shown(.markdown): true
    default: false
    }
  }
  private(set) var item: PreviewItem
  private(set) var phase = PreviewItem.Phase.loading
  /// Counts what was read, so pictures begin again with the one that was clicked.
  private(set) var revision = 0
  var isFullScreen = false
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var folder: URL?
  @ObservationIgnored private let root: URL
  @ObservationIgnored private let open: @MainActor (URL) -> Void
  @ObservationIgnored private let report: @MainActor (String) -> Void

  init(
    _ item: PreviewItem, root: URL, open: @escaping @MainActor (URL) -> Void,
    report: @escaping @MainActor (String) -> Void
  ) {
    self.item = item
    self.root = root
    self.open = open
    self.report = report
  }

  func show(_ next: PreviewItem) {
    item = next
    load()
  }

  /// What is on screen stays until the new content is there.
  func load() {
    task?.cancel()
    switch phase {
    case .shown, .file: break
    default: phase = .loading
    }
    let read = item.read
    task = Task { [weak self] in
      let next = await read()
      guard !Task.isCancelled, let self else { return }
      phase = next
      if !canFind { find.close(restoreFocus: false) }
      revision += 1
    }
  }

  func html(isDark: Bool) -> String? {
    switch phase {
    case .shown(let content): content.html(isDark: isDark)
    case .tooLarge(let html): html
    default: nil
    }
  }

  /// A browser needs a file. It lives in a folder of this window and goes with it.
  func openInBrowser(isDark: Bool) {
    guard let page = html(isDark: isDark) else { return }
    do {
      let place = folder ?? root.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(
        at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      folder = place
      let file = place.appending(path: Self.browserName(item.fileName))
      try Data(page.utf8).write(to: file, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
      open(file)
    } catch {
      report("Couldn’t open the browser")
    }
  }

  func close() {
    find.close(restoreFocus: false)
    task?.cancel()
    task = nil
    if let folder { try? FileManager.default.removeItem(at: folder) }
    folder = nil
  }

  /// Without the ending of a page, another app would open the file.
  static func browserName(_ name: String) -> String {
    let base = (name as NSString).lastPathComponent
    let isPage = ["html", "htm"].contains((base as NSString).pathExtension.lowercased())
    return isPage && !base.hasPrefix(".") ? base : "preview.html"
  }
}
