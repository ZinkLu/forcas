import Foundation

/// Offline Mermaid support for sandboxed visual pages and standalone diagram exports.
/// Standalone diagram source enters the page as escaped text.
enum ChatDocumentHTML {
  static func escaped(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
  }

  private static func style(_ dark: Bool) -> String {
    """
    <!doctype html><meta charset="utf-8">
    <style>:root{color-scheme:\(dark ? "dark" : "light")}
    body {margin:0; color:\(dark ? "#f5f7fb" : "#14161a");
    font:13px/1.45 -apple-system; white-space:pre-wrap; overflow-wrap:anywhere}
    pre{margin:0;white-space:pre-wrap}
    svg {display:block; margin:auto; max-width:100%; height:auto; max-height:246px}</style>
    """
  }

  private static let wide = """
    <style>body {padding:24px}
    svg {width:100%; max-width:none!important; height:calc(100vh - 48px); max-height:none}</style>
    """

  private static func mermaid(dark: Bool) -> String {
    """
    <script>\(ChatRenderScripts.mermaid)</script>
    <script data-theme="\(dark ? "dark" : "light")">\(ChatRenderScripts.mermaidHost)</script>
    """
  }

  /// Only the opaque child frame gets the library. Keep ordinary pages and browser exports unchanged.
  static func page(_ html: String, dark: Bool) -> String {
    guard html.contains("mermaid") else { return html }
    return """
      <style>:root{color-scheme:\(dark ? "dark" : "light")}
      :is(.mermaid,pre.language-mermaid,pre > code.language-mermaid) > svg{
        display:block;max-width:100%;height:auto
      }</style>
      """ + mermaid(dark: dark) + html
  }

  /// `fills`: the diagram is as large as its window.
  static func diagram(_ source: String, dark: Bool, fills: Bool = false) -> String {
    style(dark) + (fills ? wide : "") + "<pre id=chart class=mermaid>" + escaped(source) + "</pre>"
      + mermaid(dark: dark)
  }
}
