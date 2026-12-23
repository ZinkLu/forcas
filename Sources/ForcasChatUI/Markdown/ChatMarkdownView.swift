import Foundation
import SwiftUI

struct ChatMarkdownView: View, Equatable {
  let text: String
  let assistant: Bool
  let streaming: Bool
  let callbacks: ChatCallbacks
  var append: InkAppend?
  var directiveLimit = 8
  private let callbackBox: ChatCallbackBox?
  /// The last block keeps its identity until its caret has faded.
  @State private var isSettling = false
  @Environment(\.glassPalette) private var glass

  init(
    text: String, assistant: Bool, streaming: Bool, callbacks: ChatCallbacks,
    append: InkAppend? = nil, directiveLimit: Int = 8, callbackBox: ChatCallbackBox? = nil
  ) {
    self.text = text
    self.assistant = assistant
    self.streaming = streaming
    self.callbacks = callbacks
    self.append = append
    self.directiveLimit = directiveLimit
    self.callbackBox = callbackBox
  }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.text == rhs.text, lhs.assistant == rhs.assistant, lhs.streaming == rhs.streaming,
      lhs.append == rhs.append, lhs.directiveLimit == rhs.directiveLimit
    else { return false }
    if let leftBox = lhs.callbackBox, let rightBox = rhs.callbackBox {
      return leftBox === rightBox
    }
    return lhs.callbackBox == nil && rhs.callbackBox == nil
  }

  private struct BlockEntry: Identifiable {
    let id: String
    let node: ChatMarkdown
    let live: Bool
  }

  private var activeCallbacks: ChatCallbacks {
    callbackBox?.current ?? callbacks
  }

  var body: some View {
    let parsed = ChatMarkdown.parse(
      text, assistant: assistant, streaming: streaming, directiveLimit: directiveLimit)
    let entries = Self.identify(parsed, streaming: streaming || isSettling)
    let resolvedCallbacks = activeCallbacks
    VStack(alignment: .leading, spacing: 8) {
      ForEach(entries) { entry in
        block(entry.node, live: entry.live, glass: glass, callbacks: resolvedCallbacks)
      }
      if streaming && parsed.isEmpty { InkText(text: "", streaming: true) }
    }.font(.chat(13)).foregroundStyle(glass.primary).tint(glass.secondary)
      .task(id: streaming) {
        if streaming {
          isSettling = true
        } else if isSettling {
          try? await Task.sleep(for: .milliseconds(260))
          if !Task.isCancelled { isSettling = false }
        }
      }
      .environment(
        \.openURL,
        OpenURLAction { url in
          let raw = url.absoluteString
          if let number = CanvasAction.itemNumber(raw) {
            activeCallbacks.openItem?(number)
            return .handled
          }
          if CanvasAction.opensCustom(raw) {
            activeCallbacks.openCustomLink?(url)
            return .handled
          }
          guard let scheme = url.scheme?.lowercased(), ["https", "http", "mailto"].contains(scheme) else {
            guard let open = activeCallbacks.openPath, let path = CanvasAction.path(raw) else {
              return .discarded
            }
            open(path)
            return .handled
          }
          guard let open = activeCallbacks.openURL else { return .systemAction }
          open(url)
          return .handled
        })
  }

  /// Stable block identifiers: settled blocks combine kind, content hash, and occurrence count;
  /// the live streaming tail preserves index identity so `InkText` keeps its reveal ledger.
  private static func identify(_ blocks: [ChatMarkdown], streaming: Bool) -> [BlockEntry] {
    var counts: [Int: Int] = [:]
    return blocks.enumerated().map { index, node in
      let live = streaming && index == blocks.count - 1
      let id: String
      if live {
        id = "live:\(node.kindTag):\(index)"
      } else {
        var hasher = Hasher()
        hasher.combine(node.kindTag)
        node.hashContent(into: &hasher)
        let signature = hasher.finalize()
        let occurrence = counts[signature, default: 0]
        counts[signature] = occurrence + 1
        id = "settled:\(node.kindTag):\(signature):\(occurrence)"
      }
      return BlockEntry(id: id, node: node, live: live)
    }
  }

  @ViewBuilder
  private func block(_ node: ChatMarkdown, live: Bool, glass: Glass, callbacks: ChatCallbacks) -> some View {
    let isWritten = live && streaming
    switch node {
    case .prose(let text):
      if !live, let math = MathFragments.parse(text) {
        RenderedBlock.math(math, display: false, dark: glass.dark).equatable()
      } else {
        InkText(text: text, streaming: isWritten, append: live ? append : nil, reserveCaret: assistant)
          .modifier(LinkPeek(text: text, callbacks: callbacks))
      }
    case .math(let formula):
      RenderedBlock.math([.formula(formula)], display: true, dark: glass.dark).equatable()
    case .callout(let kind, let text):
      Callout(kind: kind, text: text, callbacks: callbacks)
    case .heading(let n, let text):
      InkText(text: text, streaming: isWritten, append: live ? append : nil).font(
        .chat(n == 1 ? 16 : 14, medium: true))
    case .quote(let text):
      InkText(text: text, streaming: isWritten, append: live ? append : nil).foregroundStyle(glass.secondary)
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Capsule().fill(glass.strong).frame(width: 2) }
    case .list(let mark, let text):
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(mark).foregroundStyle(glass.secondary)
        InkText(text: text, streaming: isWritten, append: live ? append : nil)
      }
    case .divider: Rectangle().fill(glass.strong).frame(height: 0.5)
    case .code(let language, let source):
      ChatCode(language: language, source: source, callbacks: callbacks, live: live)
    case .table(let heads, let align, let rows):
      ChatTable(headers: heads, alignment: align, rows: rows)
    case .visual(let file, let title):
      ChatVisual(file: file, title: title, callbacks: callbacks)
    case .webhook:
      HStack(spacing: 8) {
        Image(systemName: "link")
        Text("Webhook").fontWeight(.medium)
        Spacer()
        OpenInOrca(action: callbacks.openOrca)
      }.font(.chat(12)).foregroundStyle(glass.secondary).padding(.horizontal, 12).frame(height: 32)
        .glassBox(glass.card)
    }
  }
}

func inline(_ text: String) -> AttributedString {
  if let cached = ChatRenderCache.inline.get(text) {
    return cached
  }
  let parsed =
    (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
    ?? AttributedString(text)
  if text.utf8.count <= 16_384 {
    ChatRenderCache.inline.set(parsed, for: text, cost: max(32, text.utf8.count))
  }
  return parsed
}

private extension ChatMarkdown {
  var kindTag: Int {
    switch self {
    case .prose: 0
    case .heading: 1
    case .quote: 2
    case .callout: 3
    case .math: 4
    case .list: 5
    case .divider: 6
    case .code: 7
    case .table: 8
    case .visual: 9
    case .webhook: 10
    }
  }

  func hashContent(into hasher: inout Hasher) {
    switch self {
    case .prose(let text): hasher.combine(text)
    case .heading(let level, let text):
      hasher.combine(level)
      hasher.combine(text)
    case .quote(let text): hasher.combine(text)
    case .callout(let kind, let text):
      hasher.combine(kind)
      hasher.combine(text)
    case .math(let formula): hasher.combine(formula)
    case .list(let mark, let text):
      hasher.combine(mark)
      hasher.combine(text)
    case .divider: break
    case .code(let language, let text):
      hasher.combine(language)
      hasher.combine(text)
    case .table(let headers, _, let rows):
      hasher.combine(headers)
      hasher.combine(rows)
    case .visual(let file, let title):
      hasher.combine(file)
      hasher.combine(title)
    case .webhook(let hook): hasher.combine(hook)
    }
  }
}

private struct ChatTable: View {
  let headers: [String]
  let alignment: [ChatMarkdown.Alignment]
  let rows: [[String]]
  @Environment(\.glassPalette) private var glass
  var body: some View {
    ScrollView(.horizontal) {
      Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
        GridRow {
          ForEach(headers.indices, id: \.self) { i in
            Text(inline(headers[i])).fontWeight(.medium).padding(.horizontal, 12).frame(height: 32)
              .gridColumnAlignment(
                alignment[i] == .trailing ? .trailing : alignment[i] == .center ? .center : .leading)
          }
        }
        ForEach(rows.indices, id: \.self) { r in
          Rectangle().fill(glass.subtle).frame(height: 0.5).gridCellUnsizedAxes(.horizontal)
          GridRow {
            ForEach(headers.indices, id: \.self) { i in
              Text(inline(rows[r][i])).frame(maxWidth: 280, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12).padding(.vertical, 8)
            }
          }
        }
      }.font(.chat(12)).textSelection(.enabled)
        .background(alignment: .top) { Rectangle().fill(glass.hover).frame(height: 32) }
        .clipShape(.rect(cornerRadius: 8, style: .continuous)).glassBox(glass.card, stroke: glass.subtle)
    }.scrollIndicators(.never, axes: [.vertical, .horizontal])
  }
}

struct ChatCode: View {
  let language: String
  let source: String
  let callbacks: ChatCallbacks
  var live = false
  @State private var copied = false
  @State private var preview: Bool?
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let syntax = language.lowercased()
    let diagram = syntax == "mermaid"
    let previewable =
      (diagram && !live && source.utf8.count <= 49_152)
      || (["html", "htm"].contains(syntax) && source.utf8.count <= 524_288)
    let showing = previewable && (preview ?? diagram)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text(verbatim: language).font(.chat(10)).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 0)
        if showing, let open = callbacks.openContent {
          Button("Open in Window") { open(diagram ? .diagram(source) : .page(source)) }
            .glassControl().font(.chat(10, medium: true))
        }
        if previewable {
          Button(showing ? "Code" : "Preview") { preview = !showing }
            .glassControl().font(.chat(10, medium: true))
        }
        Button {
          callbacks.copy(source)
          copied = true
        } label: {
          Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 24, height: 24)
        }.glassControl().accessibilityLabel("Copy code")
          .task(id: copied) {
            if copied {
              try? await Task.sleep(for: .milliseconds(1250))
              if !Task.isCancelled { copied = false }
            }
          }
      }.font(.chat(11)).foregroundStyle(glass.secondary).frame(height: 28).padding(.horizontal, 8)
      Rectangle().fill(glass.subtle).frame(height: 0.5)
      if showing {
        if diagram {
          RenderedBlock.diagram(source, dark: glass.dark).equatable()
        } else {
          VisualFrame(html: source, openLink: callbacks.openURL).frame(height: 300)
        }
      } else {
        ScrollView(.horizontal) {
          Text(CodeColors.highlighted(source, language: syntax, glass: glass))
            .font(.chatMono(11)).lineSpacing(3)
            .textSelection(.enabled).fixedSize().padding(.vertical, 8).padding(.horizontal, 12)
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
      }
    }.clipShape(.rect(cornerRadius: 8, style: .continuous)).glassBox(glass.code, stroke: glass.subtle)
  }
}
