/// What a host answered when a page that the Agent drew was read.
public enum OrcaVisualPage: Equatable, Sendable {
  /// Orca sends no page above this size.
  public static let limit = 524_288

  case page(String)
  /// The file or its chat is gone, so there is nothing to try again.
  case missing
  case tooLarge
  /// The host gave no answer about the file.
  case failed

  public init(_ answer: JSONValue?) {
    if answer?["ok"] == true, let html = answer?["html"]?.stringValue {
      self = html.utf8.count <= Self.limit ? .page(html) : .tooLarge
      return
    }
    switch answer?["error"]?.stringValue {
    case "not_found", "not_a_file", "outside_folder", "session_not_found": self = .missing
    case "too_large": self = .tooLarge
    default: self = .failed
    }
  }

  public var html: String? {
    if case .page(let html) = self { html } else { nil }
  }
}
