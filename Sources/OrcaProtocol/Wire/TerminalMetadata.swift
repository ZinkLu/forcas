import Foundation

/// Both SnapshotStart and Metadata carry optional fields. An empty value explicitly clears
/// a field while an absent value has no effect (e.g. a geometry-only recovery snapshot).
public struct TerminalMetadata: Equatable, Sendable {
  public struct Link: Equatable, Sendable {
    public let row: Int
    public let columns: Range<Int>
    public let uri: String

    fileprivate init?(_ value: JSONValue) {
      guard let row = value["row"]?.intValue, (0...Int(UInt32.max)).contains(row),
        let left = value["startCol"]?.intValue, let right = value["endCol"]?.intValue,
        left >= 0, right > left, right <= 1024,
        let uri = value["uri"]?.stringValue, (1...8192).contains(uri.utf8.count),
        uri.rangeOfCharacter(from: .controlCharacters) == nil
      else { return nil }
      self.row = row
      columns = left..<right
      self.uri = uri
    }
  }

  public let workingDirectory: String?
  public let lastTitle: String?
  public let links: [Link]

  public init(_ value: JSONValue, retaining prior: Self? = nil) {
    workingDirectory = Self.field(value["cwd"]) ?? prior?.workingDirectory
    lastTitle = Self.field(value["lastTitle"]) ?? prior?.lastTitle
    links = value["oscLinks"]?.arrayValue?.compactMap(Link.init) ?? []
  }

  private static func field(_ value: JSONValue?) -> String? {
    if value == .null { return "" }
    guard let text = value?.stringValue, text.utf8.count <= 4096,
      text.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    return text
  }
}
