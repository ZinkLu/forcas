import Foundation
import SwiftUI

struct ChatMarkdownView: View {
  let text: String
  let assistant: Bool
  let streaming: Bool
  let callbacks: ChatCallbacks
  var append: InkAppend?
  var directiveLimit = 8
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    let blocks = ChatMarkdown.parse(
      text, assistant: assistant, streaming: streaming, directiveLimit: directiveLimit)
    VStack(alignment: .leading, spacing: 8) {
      ForEach(blocks.indices, id: \.self) { i in
        block(blocks[i], live: streaming && i == blocks.count - 1, glass: glass)
      }
      if streaming && blocks.isEmpty { InkText(text: "", streaming: true) }
    }.font(.chat(13)).foregroundStyle(glass.primary).tint(glass.secondary)
      .environment(
        \.openURL,
        OpenURLAction { url in
          guard let scheme = url.scheme?.lowercased(), ["https", "http", "mailto"].contains(scheme) else {
            return .discarded
          }
          guard let open = callbacks.openURL else { return .systemAction }
          open(url)
          return .handled
        })
  }

  @ViewBuilder
  private func block(_ node: ChatMarkdown, live: Bool, glass: Glass) -> some View {
    switch node {
    case .prose(let text):
      if !live, let math = MathFragments.parse(text) {
        RenderedBlock.math(math, display: false, dark: glass.dark).equatable()
      } else {
        InkText(text: text, streaming: live, append: live ? append : nil, reserveCaret: assistant)
          .modifier(LinkPeek(text: text, callbacks: callbacks))
      }
    case .math(let formula):
      RenderedBlock.math([.formula(formula)], display: true, dark: glass.dark).equatable()
    case .callout(let kind, let text):
      Callout(kind: kind, text: text, callbacks: callbacks)
    case .heading(let n, let text):
      InkText(text: text, streaming: live, append: live ? append : nil).font(
        .chat(n == 1 ? 16 : 14, medium: true))
    case .quote(let text):
      InkText(text: text, streaming: live, append: live ? append : nil).foregroundStyle(glass.secondary)
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Capsule().fill(glass.strong).frame(width: 2) }
    case .list(let mark, let text):
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(mark).foregroundStyle(glass.secondary)
        InkText(text: text, streaming: live, append: live ? append : nil)
      }
    case .divider: Rectangle().fill(glass.strong).frame(height: 0.5)
    case .code(let language, let source):
      ChatCode(language: language, source: source, callbacks: callbacks, live: live)
    case .table(let heads, let align, let rows):
      ChatTable(headers: heads, alignment: align, rows: rows)
    case .visual(let file, let title):
      ChatVisual(file: file, title: title, callbacks: callbacks)
    case .webhook:
      Button(action: callbacks.openOrca) {
        HStack(spacing: 8) {
          Image(systemName: "link")
          Text("Webhook").fontWeight(.medium)
          Spacer()
          Text("Open in Orca")
          Image(systemName: "arrow.up.forward.square")
        }.font(.chat(11)).foregroundStyle(glass.secondary).padding(12).glassBox(
          glass.card, radius: 12, stroke: glass.subtle)
      }.glassControl()
    }
  }
}

func inline(_ text: String) -> AttributedString {
  (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
    ?? AttributedString(text)
}

private struct ChatTable: View {
  let headers: [String]
  let alignment: [ChatMarkdown.Alignment]
  let rows: [[String]]
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let glass = Glass(scheme)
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
        .clipShape(.rect(cornerRadius: 8)).glassBox(glass.card, stroke: glass.subtle)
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
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    let syntax = language.lowercased()
    let diagram = syntax == "mermaid"
    let previewable =
      (diagram && !live && source.utf8.count <= 49_152)
      || (["html", "htm"].contains(syntax) && source.utf8.count <= 524_288)
    let showing = previewable && (preview ?? diagram)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Text(verbatim: language).font(.chatMono(10)).lineLimit(1)
        Spacer(minLength: 0)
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
          VisualFrame(html: source).frame(height: 300)
        }
      } else {
        ScrollView(.horizontal) {
          Text(CodeColors.highlighted(source, language: syntax, glass: glass))
            .font(.chatMono(11)).lineSpacing(3)
            .textSelection(.enabled).fixedSize().padding(.vertical, 8).padding(.horizontal, 12)
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
      }
    }.clipShape(.rect(cornerRadius: 8)).glassBox(glass.code, stroke: glass.subtle)
  }
}
