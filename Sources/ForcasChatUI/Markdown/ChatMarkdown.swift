import Foundation

/// Strict whole-line host directive parsing (`::orca-visual`, `::orca-webhook`, `::orca-idea`)
/// and visual basename validation shared between projection, security boundaries, and previews.
public enum ChatMarkdown: Equatable, Sendable {
  case visual(file: String, title: String?)
  case webhook(String)

  private static let visual = "::orca-visual{"
  private static let webhook = "::orca-webhook{"
  private static let ideaMarker = "::orca-idea{"

  /// This is a strict, whole-line host directive, never an HTML or Markdown link.
  public static func directive(_ line: String) -> Self? {
    guard let (marker, attrs) = attributes(line), marker != ideaMarker else { return nil }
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

  /// Extracts a standalone `::orca-idea{text="..."}` bullet payload, or `nil` if malformed.
  public static func idea(_ line: String) -> String? {
    guard let (marker, attrs) = attributes(line), marker == ideaMarker,
      let text = attrs["text"]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
    else { return nil }
    return text
  }

  private static func attributes(_ line: String) -> (String, [String: String])? {
    var line = line[...]
    if line.last?.isNewline == true { line.removeLast() }
    guard line.utf16.count <= 512, line.prefix(while: { $0 == " " }).count <= 3 else { return nil }
    line = line.drop(while: { $0 == " " })
    guard let marker = [visual, webhook, ideaMarker].first(where: { line.hasPrefix($0) }) else {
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

  /// Counts up to 8 standalone visual or webhook directives outside fenced code blocks.
  static func mountedCount(_ source: String) -> Int {
    guard source.contains(visual) || source.contains(webhook) else { return 0 }
    var count = 0
    var activeFence: Substring?
    for line in source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
      if let marker = fence(line) {
        if let open = activeFence {
          if marker.marker.first == open.first, marker.marker.count >= open.count, marker.info.isEmpty {
            activeFence = nil
          }
        } else {
          activeFence = marker.marker
        }
        continue
      }
      if activeFence == nil, directive(line) != nil {
        count += 1
        if count >= 8 { return 8 }
      }
    }
    return count
  }
}
