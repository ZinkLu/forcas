import Foundation

/// Both SnapshotStart and Metadata carry optional fields. An empty value explicitly clears
/// a field while an absent value has no effect (e.g. a geometry-only recovery snapshot).
public struct TerminalMetadata: Equatable, Sendable {
  public let workingDirectory: String?
  public let lastTitle: String?

  public init(_ value: JSONValue) {
    workingDirectory = Self.field(value["cwd"])
    lastTitle = Self.field(value["lastTitle"])
  }

  private static func field(_ value: JSONValue?) -> String? {
    if value == .null { return "" }
    guard let text = value?.stringValue, text.utf8.count <= 4096,
      text.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    return text
  }
}
