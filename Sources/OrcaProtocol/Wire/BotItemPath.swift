import Foundation

/// A file a Bot linked, as it wrote the path. Only files in the Bot's own folder open.
public enum BotItemPath: Equatable, Sendable {
  /// From the Bot's folder.
  case inside([String])
  /// Only the host can tell whether this lies in the folder. `~` is the host's home, not this Mac's.
  case ask(String)
  case outside

  public init(_ text: String) {
    let path = Self.withoutPosition(text.trimmingCharacters(in: .whitespacesAndNewlines))
    guard !path.isEmpty, !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
      self = .outside
      return
    }
    let parts = path.unicodeScalars.split { $0 == "/" || $0 == "\\" }.map(String.init)
    guard !parts.contains("..") else {
      self = .outside
      return
    }
    if OrcaHostPath.isAbsolute(path) || path.hasPrefix("~/") || path.hasPrefix("~\\") {
      self = .ask(path)
      return
    }
    let bytes = Array(path.utf8.prefix(2))
    let hasDrive = bytes.count == 2 && bytes[1] == UInt8(ascii: ":") && (65...90).contains(bytes[0] & ~0x20)
    let names = parts.filter { $0 != "." }
    guard !path.hasPrefix("~"), !path.hasPrefix("\\"), !hasDrive, !names.isEmpty else {
      self = .outside
      return
    }
    self = .inside(names)
  }

  /// `notes.md:12` and `notes.md:12:3` name a place in the file.
  private static func withoutPosition(_ text: String) -> String {
    var rest = text[...]
    for _ in 0..<2 {
      guard let colon = rest.lastIndex(of: ":"), colon > rest.startIndex else { break }
      let digits = rest[rest.index(after: colon)...]
      guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }) else { break }
      rest = rest[..<colon]
    }
    return String(rest)
  }
}

public enum OrcaDeepLink {
  /// Opens one item of a Bot in Orca. Nil for an id Orca would refuse.
  public static func item(_ number: Int, bot id: String) -> URL? {
    guard (1...128).contains(id.utf8.count), id != "access-request", number > 0, number < 10_000_000_000,
      id.utf8.allSatisfy({ byte in
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
          || byte == 95
      })
    else { return nil }
    return URL(string: "orca://bot/\(id)?botItem=\(number)")
  }
}
