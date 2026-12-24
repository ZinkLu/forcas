import Foundation

/// Standalone Mermaid diagram HTML for the opaque, network-denied preview window and browser export.
/// Treat all author text as HTML text nodes, never as script source or attributes.
enum ChatDocumentHTML {
  static func escaped(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
  }

  private static func style(_ dark: Bool) -> String {
    """
    <!doctype html><meta charset="utf-8">
    <style>body {margin:0; color-scheme:\(dark ? "dark" : "light"); color:\(dark ? "#f5f7fb" : "#14161a");
    font:13px/1.45 -apple-system; white-space:pre-wrap; overflow-wrap:anywhere}
    pre{margin:0;white-space:pre-wrap}
    svg {display:block; margin:auto; max-width:100%; height:auto; max-height:246px}</style>
    """
  }

  private static let wide = """
    <style>body {padding:24px}
    svg {width:100%; max-width:none!important; height:calc(100vh - 48px); max-height:none}</style>
    """

  /// `fills`: the diagram is as large as its window.
  static func diagram(_ source: String, dark: Bool, fills: Bool = false) -> String {
    style(dark) + (fills ? wide : "") + "<pre id=chart>" + escaped(source) + "</pre>" + """
      <script>\(ChatRenderScripts.mermaid)</script>
      <script>
      mermaid.initialize({startOnLoad:false, securityLevel:"strict",maxTextSize:49152,
        suppressErrorRendering:true,theme:"\(dark ? "dark" : "neutral")",htmlLabels:false});
      const el = document.querySelector("#chart");
      mermaid.render("diagram",el.textContent).then(result=>{el.innerHTML=result.svg})
        .catch(()=>{el.style.fontSize="11px"});
      </script>
      """
  }
}
