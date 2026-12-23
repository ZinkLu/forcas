import AppKit

/// Where text and links of a chat or a preview go.
@MainActor
enum ExternalLink {
  /// Only the schemes of a web page and of mail leave the app.
  static func open(_ url: URL) {
    guard let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) else { return }
    NSWorkspace.shared.open(url)
  }

  static func copy(_ text: String) {
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(text, forType: .string)
  }
}
