import Foundation
import SwiftUI

struct Callout: View {
  let kind: String
  let text: String
  let callbacks: ChatCallbacks
  @Environment(\.glassPalette) private var glass

  private var style: (String, Color) {
    switch kind {
    case "WARNING": return ("exclamationmark.triangle", glass.amber)
    case "CAUTION": return ("exclamationmark.octagon", glass.error)
    case "TIP": return ("lightbulb", glass.added)
    case "IMPORTANT": return ("exclamationmark.bubble", glass.ink(0x7450B0, 0xBCACFF))
    default: return ("info.circle", glass.ink(0x3762A7, 0x97B9F6))
    }
  }
  var body: some View {
    let (icon, color) = style
    VStack(alignment: .leading, spacing: 4) {
      Label(kind.capitalized, systemImage: icon)
        .foregroundStyle(color).font(.chat(11, medium: true))
      if !text.isEmpty {
        Text(inline(text)).textSelection(.enabled).modifier(LinkPeek(text: text, callbacks: callbacks))
          .font(.chat(12)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
      }
    }.padding(.horizontal, 12).padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .leading) { Capsule().fill(color.opacity(0.65)).frame(width: 2) }
      .glassBox(color.opacity(0.045), radius: 6)
  }
}

/// A local peek only. Hover and copy never make a request to a link's destination.
struct LinkPeek: ViewModifier {
  let text: String
  let callbacks: ChatCallbacks
  static func destinations(_ text: String) -> [String] {
    guard text.contains("](") || text.contains("://") else { return [] }
    var seen = Set<String>()
    return inline(text).runs.compactMap { run in
      guard let url = run.link, let scheme = url.scheme?.lowercased(),
        ["https", "http", "mailto"].contains(scheme), seen.insert(url.absoluteString).inserted
      else { return nil }
      return url.absoluteString
    }
  }
  func body(content: Content) -> some View {
    let urls = Self.destinations(text)
    if urls.isEmpty {
      content
    } else {
      content.help(urls.prefix(4).joined(separator: "\n"))
        .contextMenu {
          ForEach(Array(urls.prefix(8)), id: \.self) { url in
            Button("Copy \(url)") { callbacks.copy(url) }
          }
        }
    }
  }
}

enum MathFragments: Equatable, Hashable, Sendable {
  case words(String)
  case formula(String)

  static func parse(_ text: String) -> [Self]? {
    guard text.utf8.count <= 16_384, text.contains("$") || text.contains("\\(") else { return nil }
    var fragments: [Self] = []
    var start = text.startIndex
    var cursor = start
    while cursor < text.endIndex {
      let tail = text[cursor...]
      if tail.first == "\u{60}" {
        let ticks = tail.prefix(while: { $0 == "\u{60}" })
        guard let closing = text[ticks.endIndex...].range(of: ticks) else { break }
        cursor = closing.upperBound
        continue
      }
      let bracket = tail.hasPrefix("\\(")
      if !bracket && tail.first == "\\" {
        cursor = text.index(cursor, offsetBy: min(2, tail.prefix(2).count))
        continue
      }
      guard bracket || tail.first == "$" else {
        cursor = text.index(after: cursor)
        continue
      }
      let from = text.index(cursor, offsetBy: bracket ? 2 : 1)
      guard from < text.endIndex, !text[from].isWhitespace,
        let end = text[from...].range(of: bracket ? "\\)" : "$"), from < end.lowerBound,
        text[..<end.lowerBound].last?.isWhitespace == false,
        text[end.upperBound...].first?.isNumber != true
      else {
        cursor = from
        continue
      }
      if start < cursor { fragments.append(.words(String(text[start..<cursor]))) }
      fragments.append(.formula(String(text[from..<end.lowerBound])))
      cursor = end.upperBound
      start = cursor
    }
    guard !fragments.isEmpty else { return nil }
    if start < text.endIndex { fragments.append(.words(String(text[start...]))) }
    return fragments
  }
}

/// These documents share the opaque, network-denied visual frame. Treat all
/// author text as HTML text nodes, never as script source or attributes.
enum ChatDocumentHTML {
  static func escaped(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
  }
  private static func style(_ dark: Bool) -> String {
    """
    <!doctype html><meta charset="utf-8">
    <style>body {margin:0; color-scheme:\(dark ? "dark" : "light"); color:\(dark ? "#f5f7fb" : "#14161a");
    font:13px/1.45 -apple-system; white-space:pre-wrap; overflow-wrap:anywhere}
    math {font-size:1.16em} math[display=block]{margin:4px 0} pre{margin:0;white-space:pre-wrap}
    svg {display:block; margin:auto; max-width:100%; height:auto; max-height:246px}</style>
    """
  }
  private static let wide = """
    <style>body {padding:24px}
    svg {width:100%; max-width:none!important; height:calc(100vh - 48px); max-height:none}</style>
    """
  static func math(_ fragments: [MathFragments], display: Bool, dark: Bool) -> String {
    let content = fragments.map { fragment in
      switch fragment {
      case .words(let text): escaped(text)
      case .formula(let source): "<span class=math>" + escaped(source) + "</span>"
      }
    }.joined()
    return style(dark) + content + """
      <script>\(ChatRenderScripts.katex)</script>
      <script>
      for(const element of document.querySelectorAll(".math")){
        katex.render(element.textContent,element,{output:"mathml",trust:false,throwOnError:false,
          maxExpand:500,maxSize:12,displayMode:\(display ? "true" : "false")});
      }
      </script>
      """
  }
  /// `fills`: the diagram is as large as its window.
  static func diagram(_ source: String, dark: Bool, fills: Bool = false) -> String {
    style(dark) + (fills ? wide : "") + "<pre id=chart>" + escaped(source) + "</pre>" + """
      <script>\(ChatRenderScripts.mermaid)</script>
      <script>
      mermaid.initialize({startOnLoad:false, securityLevel:"strict",maxTextSize:49152,
        suppressErrorRendering:true,theme:"\(dark ? "dark" : "neutral")",htmlLabels:false});
      const el = document.querySelector("#chart");
      mermaid.render("diagram",el.textContent).then(result=>{el.innerHTML=result.svg})
        .catch(()=>{el.style.fontSize="11px"});
      </script>
      """
  }
}

/// Renders settled equations and Mermaid diagrams via the shared headless WebKit snapshot cache
/// so scroll recycling and multi-chart transcripts do not spawn a `WKWebView` per block.
/// Falls back to `VisualFrame` if offscreen snapshotting fails.
enum RenderedBlock: View, Equatable {
  case math([MathFragments], display: Bool, dark: Bool)
  case diagram(String, dark: Bool)

  private var fallbackHeight: CGFloat {
    switch self {
    case .math(_, let display, _): display ? 74 : 40
    case .diagram: 250
    }
  }

  private var snapshotKind: VisualSnapshotKey.Kind {
    switch self {
    case .math(let fragments, let display, _): .math(fragments: fragments, display: display)
    case .diagram(let source, _): .diagram(source)
    }
  }

  private var dark: Bool {
    switch self {
    case .math(_, _, let dark): dark
    case .diagram(_, let dark): dark
    }
  }

  private var fallbackHTML: String {
    switch self {
    case .math(let fragments, let display, let dark):
      ChatDocumentHTML.math(fragments, display: display, dark: dark)
    case .diagram(let source, let dark):
      ChatDocumentHTML.diagram(source, dark: dark)
    }
  }

  var body: some View {
    CachedVisualSnapshotView(
      kind: snapshotKind,
      dark: dark,
      fallbackHeight: fallbackHeight,
      fallbackHTML: { fallbackHTML }
    )
  }
}

private struct CachedVisualSnapshotView: View {
  let kind: VisualSnapshotKey.Kind
  let dark: Bool
  let fallbackHeight: CGFloat
  let fallbackHTML: () -> String

  @State private var width: CGFloat = 512
  @State private var snapshot: RenderedVisualSnapshot?
  @State private var failed = false

  private var key: VisualSnapshotKey {
    VisualSnapshotKey(kind: kind, dark: dark, width: width)
  }

  var body: some View {
    let resolved = snapshot ?? ChatVisualRenderer.shared.cachedSnapshot(for: key)
    Group {
      if let resolved {
        Image(decorative: resolved.image, scale: resolved.scale)
          .resizable()
          .interpolation(.high)
          .aspectRatio(contentMode: .fit)
          .frame(maxWidth: .infinity, alignment: .leading)
          .frame(height: resolved.size.height)
      } else if failed {
        VisualFrame(html: fallbackHTML()).frame(height: fallbackHeight)
      } else {
        Color.clear
          .frame(maxWidth: .infinity)
          .frame(height: fallbackHeight)
      }
    }
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { measured in
      guard measured > 40, abs(measured - width) >= 16 else { return }
      width = measured
    }
    .task(id: key) {
      if let hit = ChatVisualRenderer.shared.cachedSnapshot(for: key) {
        snapshot = hit
        failed = false
        return
      }
      failed = false
      let rendered = await ChatVisualRenderer.shared.render(key)
      guard !Task.isCancelled else { return }
      if let rendered {
        snapshot = rendered
      } else {
        failed = true
      }
    }
  }
}

enum CodeColors {
  private static let tokens = try? NSRegularExpression(
    pattern: #""(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'|//[^\n]*|#[^\n]*|\b(?:\d+(?:\.\d+)?|[a-zA-Z_]\w*)\b"#)
  private static let keywords: Set<String> = [
    "let", "var", "const", "func", "function", "fn", "def", "struct", "class", "interface", "actor", "type",
    "enum",
    "extension", "protocol", "impl", "import", "from", "export", "public", "static", "private", "mut",
    "return",
    "true", "false", "nil", "null", "self", "throws", "new", "in", "as", "for", "do", "try", "throw", "catch",
    "while",
    "if", "guard", "else", "async", "await", "switch", "case", "default", "break", "continue", "match"
  ]
  static func highlighted(_ source: String, language: String, glass: Glass) -> AttributedString {
    guard source.utf8.count <= 65_536, !["", "text", "txt", "plain"].contains(language), let tokens else {
      return AttributedString(source)
    }
    let key = ChatRenderCache.CodeKey(source: source, language: language, dark: glass.dark)
    if let cached = ChatRenderCache.code.get(key) {
      return cached
    }
    let result = highlightUncached(source, tokens: tokens, glass: glass)
    ChatRenderCache.code.set(result, for: key, cost: max(64, source.utf8.count))
    return result
  }

  static func highlightUncached(
    _ source: String, tokens: NSRegularExpression, glass: Glass
  ) -> AttributedString {
    let ns = source as NSString
    var output = AttributedString()
    var index = 0
    for match in tokens.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
      let word = ns.substring(with: match.range)
      guard let first = word.first else { continue }
      let color: Color
      if first == "#" || first == "/" {
        color = glass.tertiary
      } else if first == "\"" || first == "'" || first.isNumber
        || ["true", "false", "null", "nil"].contains(word)
      {
        color = glass.ink(0x176652, 0x89DDB3)
      } else if keywords.contains(word) {
        color = glass.ink(0x8451A0, 0xC8AAFB)
      } else if first.isUppercase {
        color = glass.ink(0x2D5E9E, 0x94BAFF)
      } else {
        continue
      }
      output.append(
        AttributedString(ns.substring(with: NSRange(location: index, length: match.range.location - index))))
      var token = AttributedString(word)
      token.foregroundColor = color
      output.append(token)
      index = NSMaxRange(match.range)
    }
    output.append(AttributedString(ns.substring(from: index)))
    return output
  }
}
