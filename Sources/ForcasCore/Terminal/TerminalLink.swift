import Foundation

public struct TerminalLink: Equatable, Sendable {
  public let url: URL
  public let range: TerminalSelection
  public let reveal: Bool
}

struct TerminalLinkCandidate: Sendable {
  let text: String
  let range: TerminalSelection
  let explicit: Bool

  /// Only ordinary web links are portable across hosts. Never send terminal text to
  /// a shell or allow an arbitrary OSC 8 scheme to launch a local application.
  func resolve(local: Bool, directory: String?) -> TerminalLink? {
    guard !text.isEmpty, text.utf8.count <= 8192, text.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    let string = text.lowercased().hasPrefix("www.") ? "https://" + text : text
    if let parts = URLComponents(string: string), let scheme = parts.scheme?.lowercased(),
      scheme == "http" || scheme == "https"
    {
      guard let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
        let url = parts.url
      else { return nil }
      return TerminalLink(url: url, range: range, reveal: false)
    }
    guard local else { return nil }
    var path = text
    if path.lowercased().hasPrefix("file:") {
      guard let parts = URLComponents(string: path), Self.localHost(parts.host),
        parts.user == nil, parts.password == nil, parts.path.hasPrefix("/")
      else { return nil }
      path = parts.path
    } else {
      guard !explicit || path.hasPrefix("/") || path.hasPrefix("~/") || path.hasPrefix("./") else {
        return nil
      }
      path = path.replacingOccurrences(of: "\\ ", with: " ")
      path = path.replacingOccurrences(of: #":\d+(?::\d+)?$"#, with: "", options: .regularExpression)
    }
    guard !path.isEmpty, !path.hasPrefix("//"), path.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    let absolute: URL
    if path.hasPrefix("/") {
      absolute = URL(fileURLWithPath: path)
    } else if path.hasPrefix("~/") {
      absolute = FileManager.default.homeDirectoryForCurrentUser.appending(path: String(path.dropFirst(2)))
    } else {
      guard let directory, directory.hasPrefix("/"), !directory.hasPrefix("//"),
        !path.contains("://")
      else { return nil }
      absolute = URL(fileURLWithPath: directory, isDirectory: true).appending(path: path)
    }
    let url = absolute.standardizedFileURL.resolvingSymlinksInPath()
    guard
      let resource = try? url.resourceValues(
        forKeys: [.isRegularFileKey, .isDirectoryKey, .isPackageKey, .isExecutableKey]),
      resource.isRegularFile == true || resource.isDirectory == true
    else { return nil }
    let reveal =
      resource.isPackage == true
      || (resource.isRegularFile == true && resource.isExecutable == true)
      || ["app", "command", "workflow", "pkg", "dmg", "webloc", "scpt", "terminal"].contains(
        url.pathExtension.lowercased())
    return TerminalLink(url: url, range: range, reveal: reveal)
  }

  static func localHost(_ host: String?) -> Bool {
    guard let host, !host.isEmpty else { return true }
    let machine = ProcessInfo.processInfo.hostName.lowercased()
    return ["localhost", "127.0.0.1", "::1", machine, String(machine.prefix(while: { $0 != "." }))].contains(
      host.lowercased())
  }
}

struct TerminalLinkLine {
  private var text = ""
  private var cells: [TerminalSelection] = []

  mutating func append(_ fragment: String, start: TerminalCell, end: TerminalCell) {
    text.append(fragment)
    cells.append(contentsOf: repeatElement(.init(start, end), count: fragment.utf16.count))
  }

  private static let patterns = [
    #"(?i)(?:https?://|www\.|file:/)[^\s<>"'\x60]+"#,
    #""([^"]+)"|'([^']+)'"#,
    #"(?:\\ |[^\s"'<>|()\[\]{}\x60])+"#
  ].compactMap { try? NSRegularExpression(pattern: $0) }

  func candidate(at cell: TerminalCell) -> TerminalLinkCandidate? {
    guard let index = cells.firstIndex(where: { $0.start <= cell && cell <= $0.end }) else { return nil }
    let string = text as NSString
    for pattern in Self.patterns {
      for match in pattern.matches(in: text, range: .init(location: 0, length: string.length)) {
        let span =
          (1..<match.numberOfRanges).map { match.range(at: $0) }
          .first(where: { $0.location != NSNotFound }) ?? match.range
        guard NSLocationInRange(index, span) else { continue }
        var raw = string.substring(with: span)
        if match.numberOfRanges == 1 {
          while let last = raw.last, ".,;:!?".contains(last) { raw.removeLast() }
          for (open, close) in [(Character("("), Character(")")), ("[", "]"), ("{", "}")] {
            guard raw.last == close else { continue }
            var excess = raw.reduce(0) { $0 + ($1 == close ? 1 : $1 == open ? -1 : 0) }
            while excess > 0, raw.last == close {
              raw.removeLast()
              excess -= 1
            }
          }
        }
        let end = span.location + raw.utf16.count - 1
        guard end >= index, !raw.isEmpty else { continue }
        return .init(text: raw, range: .init(cells[span.location].start, cells[end].end), explicit: false)
      }
    }
    return nil
  }
}
