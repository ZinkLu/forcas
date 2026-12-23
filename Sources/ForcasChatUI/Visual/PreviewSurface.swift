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

/// Draws the content as large as its place. Pages and diagrams run in the same sandbox as in a chat.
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
    case .page, .diagram:
      VisualFrame(
        html: content.html(isDark: glass.dark) ?? "", zooms: true, ready: { isReady = true },
        openLink: callbacks.openURL
      )
      .opacity(isReady ? 1 : 0)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isReady)
    case .markdown(let text):
      ScrollView {
        ChatMarkdownView(text: text, assistant: false, streaming: false, callbacks: callbacks)
          .frame(maxWidth: 720, alignment: .leading).padding(24).frame(maxWidth: .infinity)
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
    case .pictures(let images, let index):
      if images.indices.contains(index) {
        ImageLightbox(images: images, callbacks: callbacks, fillsWindow: true, index: index)
      }
    }
  }
}
