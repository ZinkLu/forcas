import OrcaProtocol
import SwiftUI

/// What a window of its own can show without asking a host for it.
public enum PreviewContent: Equatable, Sendable {
  case page(String)
  case diagram(String)
  case markdown(String)
  /// The pictures of a message, and the one to begin with.
  case pictures([OrcaChatImage], Int)

  /// The same thing as a page that any browser can open.
  public func html(isDark: Bool) -> String? {
    switch self {
    case .page(let html): html
    case .diagram(let source): ChatDocumentHTML.diagram(source, dark: isDark, fills: true)
    case .markdown, .pictures: nil
    }
  }
}

/// Draws the content as large as its place. Pages and diagrams run in the same sandbox as in a chat,
/// and Markdown documents reuse the React WebView Canvas in an isolated per-window pool.
public struct PreviewSurface: View {
  private let content: PreviewContent
  private let callbacks: ChatCallbacks
  @State private var isReady = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  public init(_ content: PreviewContent, callbacks: ChatCallbacks) {
    self.content = content
    self.callbacks = callbacks
  }

  public var body: some View {
    switch content {
    case .page(let html):
      frame(ChatDocumentHTML.page(html, dark: glass.dark))
    case .diagram:
      frame(content.html(isDark: glass.dark) ?? "")
    case .markdown(let text):
      MarkdownCanvasPreview(text: text, callbacks: callbacks)
    case .pictures(let images, let index):
      if images.indices.contains(index) {
        ImageLightbox(images: images, callbacks: callbacks, fillsWindow: true, index: index)
      }
    }
  }

  private func frame(_ html: String) -> some View {
    VisualFrame(html: html, zooms: true, ready: { isReady = true }, openLink: callbacks.openURL)
      .opacity(isReady ? 1 : 0)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isReady)
  }
}

/// Dedicated 1-slot WebView canvas for standalone Markdown file previews so they never share or disturb
/// the main companion's `CanvasPagePool.shared`.
private struct MarkdownCanvasPreview: View {
  let text: String
  let callbacks: ChatCallbacks
  @State private var pool = CanvasPagePool(capacity: 1)
  @State private var details = WorkerPanelPresenter()
  @State private var visuals = VisualPresenter()

  private var source: CanvasProjection.Source {
    let item = OrcaChatItem(
      itemId: "\u{1f}preview-markdown", sequence: 0, observedAt: 0,
      kind: .assistantMessage(text: text, isStreaming: false))
    var turn = ChatTurnIndicator(working: false)
    turn.suppressBotMarkers = false
    return CanvasProjection.Source(
      segments: [.item(item)], rows: [ChatRow(item: item)], turn: turn, heads: [:],
      queue: QueuePresentation([], transcript: true), queueActions: .init(), callbacks: callbacks)
  }

  var body: some View {
    let key = "preview-markdown"
    let entry = pool.entry(forKey: key)
    ChatCanvas(
      source: source, session: key, isLoaded: true,
      insets: CanvasBridge.Insets(top: 16, bottom: 24), isCompact: false, isActive: true,
      entry: entry, details: details
    )
    .environment(\.canvasPagePool, pool)
    .modifier(VisualOverlays(presenter: visuals))
    .onDisappear { pool.evictAll() }
  }
}
