import Foundation

/// A deliberately small block parser for chat. Unfinished fenced code keeps the same
/// block identity as the closed block. Inline spans are parsed only for changed blocks.
public struct ChatDocument: Sendable, Equatable {
  /// Parse only tables with a real delimiter row. Pipes in code or escaped
  /// inside a cell are text. Malformed and partial lines remain a paragraph.
  public struct Table: Sendable, Equatable {
    public enum Alignment: Sendable { case leading, center, trailing }
    public let columns: [Alignment]
    public let rows: [[AttributedString]]

    fileprivate static func cells(_ line: Substring) -> [String]? {
      guard line.contains("|") else { return nil }
      let clean = line.trimmingCharacters(in: .whitespaces)
      var parts: [String] = []
      var cell = ""
      var escaped = false
      var literal = false
      for ch in clean {
        if escaped {
          if ch != "|" { cell.append("\\") }
          cell.append(ch)
          escaped = false
        } else if ch == "\\" {
          escaped = true
        } else if ch == "`" {
          literal.toggle()
          cell.append(ch)
        } else if ch == "|" && !literal {
          parts.append(cell.trimmingCharacters(in: .whitespaces))
          cell = ""
        } else {
          cell.append(ch)
        }
      }
      if escaped { cell.append("\\") }
      parts.append(cell.trimmingCharacters(in: .whitespaces))
      if clean.first == "|" && parts.first == "" { parts.removeFirst() }
      if clean.last == "|" && parts.last == "" { parts.removeLast() }
      return (2...16).contains(parts.count) ? parts : nil
    }
    fileprivate static func alignments(_ line: Substring) -> [Alignment]? {
      guard let cells = cells(line) else { return nil }
      var result: [Alignment] = []
      for cell in cells {
        let left = cell.first == ":"
        let right = cell.last == ":"
        let middle = cell.dropFirst(left ? 1 : 0).dropLast(right ? 1 : 0)
        guard !middle.isEmpty, middle.allSatisfy({ $0 == "-" }) else { return nil }
        result.append(right ? (left ? .center : .trailing) : .leading)
      }
      return result
    }
    fileprivate init(columns: [Alignment], rows: [[String]]) {
      self.columns = columns
      self.rows = rows.map { row in
        row.map { text in
          (try? AttributedString(
            markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        }
      }
    }
  }

  public struct Block: Sendable, Equatable, Identifiable {
    public enum Style: Sendable, Equatable {
      case body
      case title(Int)
      case list(String)
      case quote
      case table(Table)
      case code(String)
    }
    public let id: Int
    public let style: Style
    public let source: String
    public let indent: Int
    public let text: AttributedString
  }

  public private(set) var blocks: [Block] = []
  public init() {}

  public static func render(_ source: String, live: Bool, previous: ChatDocument = .init()) async
    -> ChatDocument
  {
    parse(source, live: live, previous: previous)
  }

  /// A newly mounted short reply can be painted in its first layout pass.
  /// Larger or revised Markdown stays on the asynchronous rendering path.
  public static func initial(_ source: String, live: Bool) -> ChatDocument {
    guard source.utf8.count <= 2048 else { return ChatDocument() }
    return parse(source, live: live, previous: ChatDocument())
  }

  private static func parse(_ source: String, live: Bool, previous: ChatDocument) -> ChatDocument {
    var result = ChatDocument()
    var paragraph: [String] = []
    var code: [String] = []
    var fence: (marker: String, language: String)?
    let lines = source.split(separator: "\n", omittingEmptySubsequences: false)

    func add(_ style: Block.Style, _ raw: String, indent: Int = 0) {
      let id = result.blocks.count
      if previous.blocks.indices.contains(id), live || id != previous.blocks.count - 1,
        previous.blocks[id].source == raw, previous.blocks[id].indent == indent,
        previous.blocks[id].style == style
      {
        result.blocks.append(previous.blocks[id])
        return
      }
      let inline = live ? presenting(raw) : raw
      let formatted: AttributedString
      if case .table = style {
        formatted = AttributedString()
      } else if case .code = style {
        formatted = AttributedString(raw)
      } else if raw.contains(where: { "*_~[`\u{005c}".contains($0) }) {
        formatted =
          (try? AttributedString(
            markdown: inline,
            options: .init(
              interpretedSyntax: .inlineOnlyPreservingWhitespace,
              failurePolicy: .returnPartiallyParsedIfPossible)))
          ?? AttributedString(raw)
      } else {
        formatted = AttributedString(raw)
      }
      result.blocks.append(Block(id: id, style: style, source: raw, indent: indent, text: formatted))
    }

    func flush() {
      guard !paragraph.isEmpty else { return }
      add(.body, paragraph.joined(separator: "\n"))
      paragraph.removeAll(keepingCapacity: true)
    }

    var skipUntil = 0
    for (number, slice) in lines.enumerated() {
      if number < skipUntil { continue }
      if Task.isCancelled { return previous }
      let line = String(slice)
      let start = line.drop(while: { $0 == " " })
      if let active = fence {
        let run = start.prefix(while: { $0 == active.marker.first })
        if run.count >= active.marker.count && start.dropFirst(run.count).allSatisfy(\.isWhitespace) {
          add(.code(active.language), code.joined(separator: "\n"))
          code.removeAll(keepingCapacity: true)
          fence = nil
        } else if !(live && number == lines.count - 1 && active.marker.hasPrefix(line)) {
          code.append(line)
        }
        continue
      }
      if slice.contains("|"), lines.indices.contains(number + 1),
        let columns = Table.alignments(lines[number + 1]), let header = Table.cells(slice),
        header.count == columns.count
      {
        flush()
        var rows = [header]
        var next = number + 2
        while lines.indices.contains(next), let cells = Table.cells(lines[next]), cells.count == columns.count
        {
          if Task.isCancelled { return previous }
          rows.append(cells)
          next += 1
        }
        let raw = lines[number..<next].joined(separator: "\n")
        if previous.blocks.indices.contains(result.blocks.count),
          case .table = previous.blocks[result.blocks.count].style,
          previous.blocks[result.blocks.count].source == raw
        {
          result.blocks.append(previous.blocks[result.blocks.count])
        } else {
          add(.table(Table(columns: columns, rows: rows)), raw)
        }
        skipUntil = next
        continue
      }
      let indent = min(4, line.prefix(while: { $0 == " " }).count / 2)
      if start.hasPrefix("```") || start.hasPrefix("~~~") {
        flush()
        let marker = start.prefix(while: { $0 == start.first })
        let language = start.dropFirst(marker.count).prefix(while: { !$0.isWhitespace })
        fence = (String(marker), String(language.prefix(32)))
      } else if start.isEmpty {
        flush()
      } else if let prefix = start.first, "-*+".contains(prefix), start.dropFirst().first == " " {
        flush()
        add(.list("•"), String(start.dropFirst(2)), indent: indent)
      } else if start.first?.isNumber == true,
        let marker = start.firstIndex(where: { !$0.isNumber }), [".", ")"].contains(start[marker]),
        start[start.index(after: marker)...].first == " ", start[..<marker].count < 7
      {
        flush()
        add(
          .list(String(start[...marker])), String(start[start.index(after: marker)...].dropFirst()),
          indent: indent)
      } else if start.first == "#", start.prefix(while: { $0 == "#" }).count <= 6,
        let index = start.firstIndex(where: { $0 != "#" }), start[index] == " "
      {
        flush()
        add(.title(start[..<index].count), String(start[index...].dropFirst()))
      } else if start.hasPrefix("> ") {
        flush()
        add(.quote, String(start.dropFirst(2)))
      } else if !(live && number == lines.count - 1 && ["`", "``", "~~"].contains(line)) {
        paragraph.append(line)
      }
    }
    flush()
    if let fence { add(.code(fence.language), code.joined(separator: "\n")) }
    return result
  }

  /// Balance only presentation markup at the unfinished end. The wire and copy
  /// value are untouched. A completed turn is always parsed exactly as supplied.
  private static func presenting(_ text: String) -> String {
    var value = text
    if let start = value.range(of: "](", options: .backwards),
      !value[start.upperBound...].contains(")"), let label = value[..<start.lowerBound].lastIndex(of: "[")
    {
      value = String(value[..<label]) + String(value[value.index(after: label)..<start.lowerBound])
    }
    for marker in ["**", "__", "`"] where value.contains(marker) {
      let parts = value.components(separatedBy: marker)
      guard parts.count.isMultiple(of: 2), let end = parts.last else { continue }
      let before = parts[parts.count - 2].last
      if before == nil || before?.isWhitespace == true || marker == "`" {
        if end.isEmpty {
          value.removeLast(marker.count)
        } else if end.first?.isWhitespace == false {
          value += marker
        }
      }
    }
    return value
  }

  /// Do not attach a reveal to characters which predate a closing emphasis or link delimiter.
  public func revealedCount(after previous: ChatDocument, limit: Int) -> Int {
    guard limit > 0, let last = blocks.last else { return 0 }
    let end = last.text.characters
    guard let old = previous.blocks.last, old.id == last.id else { return end.suffix(limit).count }
    let prefix = old.text.characters
    guard end.starts(with: prefix) else { return 0 }
    return min(limit, end.count - prefix.count)
  }

  public static func canOpen(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
      let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
    else { return false }
    return true
  }
}
