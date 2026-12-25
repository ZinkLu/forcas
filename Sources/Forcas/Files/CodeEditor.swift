import AppKit
import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI
import WebKit

struct CodeEditor: NSViewRepresentable {
  let document: WorkspaceDocument
  let explorer: WorkspaceExplorer
  let saveRequest: Int
  var wrapLines: Bool = false
  @Environment(\.colorScheme) private var scheme

  final class EditorView: WKWebView {
    override func menu(for event: NSEvent) -> NSMenu? { nil }

    override func layout() {
      super.layout()
      enclosingScrollView?.hideFileScrollers()
      for case let scroll as NSScrollView in subviews { scroll.hideFileScrollers() }
    }
  }
  func makeCoordinator() -> EditorBridge { EditorBridge(explorer: explorer) }
  func makeNSView(context: Context) -> WKWebView {
    context.coordinator.makeView()
  }
  func updateNSView(_ view: WKWebView, context: Context) {
    view.underPageBackgroundColor = NSColor(context.environment.glassPalette.syntaxBg)
    context.coordinator.findPage.bind(
      context.environment.isCanvasSlotActive ? context.environment.paneFind : nil)
    context.coordinator.update(
      document, dark: scheme == .dark, saveRequest: saveRequest, wrapLines: wrapLines)
  }
  static func dismantleNSView(_ view: WKWebView, coordinator: EditorBridge) {
    coordinator.findPage.bind(nil)
    view.stopLoading()
    view.configuration.userContentController.removeScriptMessageHandler(forName: "forcas")
    view.navigationDelegate = nil
  }
}

@MainActor
final class EditorBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
  let findPage = WebFindPage(.editor)
  private weak var webView: WKWebView?
  private weak var explorer: WorkspaceExplorer?
  private var source: URL?
  private var document: WorkspaceDocument?
  private var loaded: UUID?
  private var wrapLines = false
  private var dark = false
  private var requested: Int?
  private(set) var ready = false
  private(set) var presented: UUID?

  init(explorer: WorkspaceExplorer) {
    self.explorer = explorer
  }

  func makeView() -> WKWebView {
    let configuration = WebHost.makeConfiguration()
    findPage.install(in: configuration)
    configuration.userContentController.add(self, name: "forcas")
    let view = CodeEditor.EditorView(frame: .zero, configuration: configuration)
    webView = view
    view.navigationDelegate = self
    WebHost.configure(view)
    if let page = AppResources.url("index", extension: "html", folder: "Editor") {
      source = page.standardizedFileURL
      view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }
    return view
  }

  func update(_ next: WorkspaceDocument, dark: Bool, saveRequest: Int, wrapLines: Bool = false) {
    let switchScheme = dark != self.dark
    let switchWrap = wrapLines != self.wrapLines
    self.dark = dark
    self.wrapLines = wrapLines
    let save = requested != nil && requested != saveRequest && document?.id == next.id
    requested = saveRequest
    document = next
    guard source != nil else {
      failure(next.id)
      return
    }
    if ready {
      if loaded != next.id {
        install()
      } else {
        if switchScheme {
          invoke("window.setScheme(dark);", arguments: ["dark": dark], for: next.id)
        }
        if switchWrap {
          invoke("window.setLineWrap(enabled);", arguments: ["enabled": wrapLines], for: next.id)
        }
      }
      if save, loaded == next.id, !next.isReadOnly {
        invoke("window.requestSave();", for: next.id)
      }
    }
  }

  private func failure(_ id: UUID) {
    Task { @MainActor [weak self] in self?.explorer?.reportEditorFailure(id) }
  }

  private func invoke(
    _ body: String, arguments: [String: Any] = [:], for id: UUID, installing: Bool = false
  ) {
    // Enqueue synchronously on WebKit's IPC queue via the completion-handler overload so sequential
    // commands (e.g. setFile -> setLineWrap) never reorder behind subsequent JS evaluations.
    webView?.callAsyncJavaScript(
      body, arguments: arguments, in: nil, in: .page,
      completionHandler: { [weak self] result in
        guard let self, loaded == id else { return }
        switch result {
        case .success: if installing { presented = id }
        case .failure: failure(id)
        }
      })
  }

  static func markers(_ document: WorkspaceDocument) -> JSONValue {
    guard case .text(_, let marks) = document.content else { return .array([]) }
    return .array(
      marks.keys.sorted().compactMap { index in
        guard index > 0, let mark = marks[index], mark == "A" || mark == "M" else { return nil }
        return .array([.int(Int64(index)), .string(mark)])
      })
  }

  private func install() {
    guard let document, let text = document.text else { return }
    let payload: JSONValue = [
      "id": .string(document.id.uuidString), "text": .string(text), "markers": Self.markers(document),
      "name": .string(document.name), "suffix": .string(document.suffix),
      "dark": .bool(dark), "wrapLines": .bool(wrapLines), "writable": .bool(!document.isReadOnly)
    ]
    guard let value = try? payload.encodeToString() else {
      failure(document.id)
      return
    }
    loaded = document.id
    invoke(
      "window.setFile(JSON.parse(payload));",
      arguments: ["payload": value],
      for: document.id,
      installing: true)
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    let local =
      navigationAction.request.url?.standardizedFileURL == source
      && navigationAction.targetFrame?.isMainFrame == true
    decisionHandler(local ? .allow : .cancel)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard webView.url?.standardizedFileURL == source else { return }
    ready = true
    install()
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
    if let id = document?.id { failure(id) }
  }
  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
  ) {
    if let id = document?.id { failure(id) }
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    ready = false
    if let id = document?.id { failure(id) }
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard message.webView === webView, message.frameInfo.isMainFrame, message.name == "forcas",
      message.frameInfo.request.url?.standardizedFileURL == source,
      let string = message.body as? String, string.utf8.count <= 48 * 1_048_576,
      let data = try? JSONValue.decode(from: string), let id = loaded,
      data["id"]?.stringValue == id.uuidString,
      let explorer, explorer.document?.id == id
    else { return }
    switch data["action"]?.stringValue {
    case "cursor", "dirty":
      if let line = data["line"]?.intValue, let column = data["column"]?.intValue, line > 0, column > 0 {
        let next = "Ln \(line), Col \(column)"
        if next != explorer.location { explorer.location = next }
      }
      if let dirty = data["dirty"]?.boolValue { explorer.changed(dirty, in: id) }
    case "save":
      guard let text = data["text"]?.stringValue, !explorer.saving, explorer.document?.isReadOnly != true
      else { return }
      Task { @MainActor [weak self] in
        guard await explorer.save(id: id, text: text), let self, loaded == id,
          let saved = explorer.document, saved.id == id,
          let stripes = try? Self.markers(saved).encodeToString()
        else { return }
        invoke(
          "window.saved(id, text, JSON.parse(markers));",
          arguments: ["id": id.uuidString, "text": text, "markers": stripes],
          for: id)
      }
    default: break
    }
  }
}
