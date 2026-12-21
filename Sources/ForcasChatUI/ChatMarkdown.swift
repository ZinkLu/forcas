import Foundation
import OrcaProtocol

public enum ChatMarkdown: Equatable, Sendable {
  public enum Alignment: Sendable { case leading, center, trailing }
  case prose(String)
  case heading(Int, String)
  case quote(String)
  case callout(String, String)
  case math(String)
  case list(String, String)
  case divider
  case code(language: String, text: String)
  case table([String], [Alignment], [[String]])
  case visual(file: String, title: String?)
  case webhook(String)

  private static let visual = "::orca-visual{"
  private static let webhook = "::orca-webhook{"

  /// This is a strict, whole-line host directive, never an HTML or Markdown link.
  public static func directive(_ line: String) -> Self? {
    guard let (marker, attrs) = attributes(line), marker != "::orca-idea{" else { return nil }
    if marker == webhook {
      guard let hook = attrs["hook"], hook.hasPrefix("wh_"), hook.count == 19,
        hook.dropFirst(3).allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
      else { return nil }
      return .webhook(hook)
    }
    let title = attrs["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard title.utf16.count <= 120, let file = attrs["file"], validVisualFile(file) else { return nil }
    return .visual(file: file, title: title.isEmpty ? nil : title)
  }

  private static func attributes(_ line: String) -> (String, [String: String])? {
    var line = line[...]
    if line.last?.isNewline == true { line.removeLast() }
    guard line.utf16.count <= 512, line.prefix(while: { $0 == " " }).count <= 3 else { return nil }
    line = line.drop(while: { $0 == " " })
    guard let marker = [visual, webhook, "::orca-idea{"].first(where: { line.hasPrefix($0) }) else {
      return nil
    }
    while line.last == " " || line.last == "\t" { line.removeLast() }
    guard line.hasPrefix(marker), line.last == "}" else { return nil }
    line = line.dropFirst(marker.count).dropLast().drop(while: { $0 == " " || $0 == "\t" })
    var attrs: [String: String] = [:]
    while !line.isEmpty {
      let key = String(line.prefix(while: { $0.isASCII && $0.isLowercase }))
      line = line.dropFirst(key.count)
      guard !key.isEmpty, attrs[key] == nil, line.hasPrefix("=\"") else { return nil }
      line = line.dropFirst(2)
      guard let end = line.firstIndex(of: "\"") else { return nil }
      let value = line[..<end]
      guard !value.utf8.contains(where: { $0 < 32 || $0 == 127 || $0 == 92 }) else { return nil }
      attrs[key] = String(value)
      line = line[line.index(after: end)...]
      guard line.isEmpty || line.first == " " || line.first == "\t" else { return nil }
      line = line.drop(while: { $0 == " " || $0 == "\t" })
    }
    return (marker, attrs)
  }

  public static func validVisualFile(_ file: String) -> Bool {
    guard file.utf8.count <= 128, let first = file.first, first.isLetter || first.isNumber,
      file.hasSuffix(".html"), !file.contains(".."),
      file.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) })
    else { return false }
    let base = file.prefix(while: { $0 != "." }).lowercased()
    if ["con", "aux", "prn", "nul"].contains(base) { return false }
    return
      !(base.count == 4 && (base.hasPrefix("com") || base.hasPrefix("lpt")) && base.last?.isNumber == true)
  }

  private static func cells(_ row: String) -> [String] {
    var line = row.trimmingCharacters(in: .whitespaces)[...]
    guard line.contains("|") else { return [] }
    if line.first == "|" { line.removeFirst() }
    var result: [String] = []
    var current = ""
    var escaped = false
    for char in line {
      if char == "|", !escaped {
        result.append(current.trimmingCharacters(in: .whitespaces))
        current = ""
      } else {
        if escaped, char == "|" { current.removeLast() }
        current.append(char)
      }
      escaped = !escaped && char == "\\"
    }
    if !current.isEmpty { result.append(current.trimmingCharacters(in: .whitespaces)) }
    return result
  }

  private static func align(_ line: String) -> [Alignment]? {
    let cells = cells(line)
    guard !cells.isEmpty, cells.count <= 48 else { return nil }
    var result: [Alignment] = []
    for cell in cells {
      let a = cell.hasPrefix(":")
      let b = cell.hasSuffix(":")
      let body = cell.dropFirst(a ? 1 : 0).dropLast(b ? 1 : 0)
      guard !body.isEmpty, body.allSatisfy({ $0 == "-" }) else { return nil }
      result.append(b ? (a ? .center : .trailing) : .leading)
    }
    return result
  }

  private static func fence(_ line: String) -> (marker: Substring, info: String)? {
    let indent = line.prefix(while: { $0 == " " }).count
    guard indent <= 3 else { return nil }
    let bare = line.dropFirst(indent)
    guard let first = bare.first, first == "`" || first == "~" else { return nil }
    let marker = bare.prefix(while: { $0 == first })
    guard marker.count >= 3 else { return nil }
    let info = bare.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
    guard first != "`" || !info.contains(first) else { return nil }
    return (marker, info)
  }

  public static func parse(
    _ markdown: String, assistant: Bool = true, streaming: Bool = false, directiveLimit: Int = 8
  ) -> [Self] {
    let key = ChatRenderCache.MarkdownKey(
      text: markdown, assistant: assistant, streaming: streaming, directiveLimit: directiveLimit)
    if let cached = ChatRenderCache.markdown.get(key) {
      return cached
    }
    let blocks = ForcasSignposts.measure("markdown.parse") {
      parseUncached(markdown, assistant: assistant, streaming: streaming, directiveLimit: directiveLimit)
    }
    // Cache settled messages and bounded streaming snapshots to avoid repeat work on scroll/redraw.
    if !streaming || markdown.utf8.count <= 16_384 {
      ChatRenderCache.markdown.set(blocks, for: key, cost: max(64, markdown.utf8.count))
    }
    return blocks
  }

  static func parseUncached(
    _ markdown: String, assistant: Bool, streaming: Bool, directiveLimit: Int
  ) -> [Self] {
    var blocks: [Self] = []
    var prose: [String] = []
    var visuals = 0
    let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    func flush() {
      if !prose.isEmpty {
        blocks.append(.prose(prose.joined(separator: "\n")))
        prose = []
      }
    }
    var i = 0
    while i < lines.count {
      let line = lines[i]
      let bare = line.trimmingCharacters(in: .whitespaces)
      i += 1
      if bare.isEmpty {
        flush()
        continue
      }
      if let start = fence(line) {
        flush()
        let from = i
        while i < lines.count {
          if let end = fence(lines[i]), end.marker.first == start.marker.first,
            end.marker.count >= start.marker.count, end.info.isEmpty
          {
            break
          }
          i += 1
        }
        let language = String(start.info.prefix(while: { !$0.isWhitespace }))
        blocks.append(.code(language: language, text: lines[from..<i].joined(separator: "\n")))
        if i < lines.count { i += 1 }
        continue
      }
      if assistant, line.contains(":"), line.utf16.count <= 512 {
        if streaming, i == lines.count, line.prefix(while: { $0 == " " }).count <= 3,
          [visual, webhook].contains(where: { $0.hasPrefix(bare) || bare.hasPrefix($0) })
        {
          continue
        }
        if let (marker, attrs) = attributes(line), marker == "::orca-idea{",
          let idea = attrs["text"]?.trimmingCharacters(in: .whitespacesAndNewlines), !idea.isEmpty
        {
          flush()
          blocks.append(.list("•", idea))
          continue
        }
        if let node = directive(line) {
          visuals += 1
          if visuals <= min(8, directiveLimit) {
            flush()
            blocks.append(node)
            continue
          }
        }
      }
      if line.contains("|"), i < lines.count, let alignment = align(lines[i]) {
        let headers = cells(line)
        if alignment.count == headers.count {
          flush()
          i += 1
          var rows: [[String]] = []
          while i < lines.count, lines[i].contains("|"), fence(lines[i]) == nil {
            let columns = cells(lines[i])
            rows.append(headers.indices.map { $0 < columns.count ? columns[$0] : "" })
            i += 1
          }
          blocks.append(.table(headers, alignment, rows))
          continue
        }
      }
      if let first = bare.first, bare.count >= 3, "*-_".contains(first),
        bare.allSatisfy({ $0 == first || $0 == " " })
      {
        flush()
        blocks.append(.divider)
        continue
      }
      let hashes = bare.prefix(while: { $0 == "#" }).count
      if (1...6).contains(hashes), bare.dropFirst(hashes).first == " " {
        flush()
        blocks.append(.heading(hashes, String(bare.dropFirst(hashes + 1))))
        continue
      }
      if bare.hasPrefix("$$") || bare.hasPrefix("\\[") {
        let finish = bare.hasPrefix("$$") ? "$$" : "\\]"
        if bare.count > 4 && bare.hasSuffix(finish) {
          flush()
          blocks.append(.math(String(bare.dropFirst(2).dropLast(2))))
          continue
        } else if bare.count == 2,
          let end = lines[i...].firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces) == finish || fence($0) != nil
          }), lines[end].trimmingCharacters(in: .whitespaces) == finish
        {
          flush()
          blocks.append(.math(lines[i..<end].joined(separator: "\n")))
          i = end + 1
          continue
        }
      }
      if bare.hasPrefix(">") {
        flush()
        let first = bare.dropFirst().trimmingCharacters(in: .whitespaces)
        if first.hasPrefix("[!"), let close = first.firstIndex(of: "]") {
          let kind = String(first[..<close].dropFirst(2)).uppercased()
          if ["NOTE", "TIP", "IMPORTANT", "WARNING", "CAUTION"].contains(kind) {
            var content = [first[first.index(after: close)...].trimmingCharacters(in: .whitespaces)]
            while i < lines.count {
              let next = lines[i].trimmingCharacters(in: .whitespaces)
              guard next.hasPrefix(">") else { break }
              content.append(next.dropFirst().trimmingCharacters(in: .whitespaces))
              i += 1
            }
            if content.first == "" { content.removeFirst() }
            blocks.append(.callout(kind, content.joined(separator: "\n")))
            continue
          }
        }
        blocks.append(.quote(bare.dropFirst().trimmingCharacters(in: .whitespaces)))
        continue
      }
      if let split = bare.firstIndex(of: " ") {
        let mark = bare[..<split]
        let ordered =
          mark.count > 1 && mark.count < 11 && (mark.last == "." || mark.last == ")")
          && mark.dropLast().allSatisfy(\.isNumber)
        if ordered || ["*", "+", "-"].contains(mark) {
          flush()
          var rest = bare[bare.index(after: split)...]
          var symbol = ordered ? String(mark) : "•"
          if rest.hasPrefix("[ ] ") || rest.lowercased().hasPrefix("[x] ") {
            symbol = rest.hasPrefix("[ ] ") ? "□" : "☑"
            rest = rest.dropFirst(4)
          }
          blocks.append(.list(symbol, String(rest)))
          continue
        }
      }
      prose.append(line)
    }
    flush()
    return blocks
  }

  static func copyText(_ source: String) -> String {
    guard source.contains(visual) || source.contains(webhook) else { return source }
    var kept: [String] = []
    var skipBlank = false
    var active: Substring?
    for line in source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
      let blank = line.trimmingCharacters(in: .whitespaces).isEmpty
      if blank && skipBlank {
        skipBlank = false
        continue
      }
      skipBlank = false
      if let marker = fence(line) {
        if let start = active {
          if marker.marker.hasPrefix(start), marker.info.isEmpty { active = nil }
        } else {
          active = marker.marker
        }
      } else if active == nil, directive(line) != nil {
        skipBlank = kept.last?.trimmingCharacters(in: .whitespaces).isEmpty ?? true
        continue
      }
      kept.append(line)
    }
    return kept.joined(separator: "\n").replacingOccurrences(
      of: #"^(?:[ \t]*\n)+|(?:\n[ \t]*)+$"#, with: "", options: .regularExpression)
  }

  static func mountedCount(_ source: String) -> Int {
    guard source.contains(visual) || source.contains(webhook) else { return 0 }
    return parse(source).filter {
      switch $0 {
      case .visual, .webhook: true
      default: false
      }
    }.count
  }
}
