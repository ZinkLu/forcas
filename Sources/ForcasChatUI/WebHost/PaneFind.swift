import AppKit
import SwiftUI
import WebKit

public extension EnvironmentValues {
  /// Scoped to the active middle pane or one standalone preview window.
  @Entry var paneFind: PaneFind?
}

/// The native field owns the query. Only the mounted page may update its counter.
@MainActor @Observable
public final class PaneFind {
  public private(set) var isOpen = false
  public private(set) var focus = 0
  public fileprivate(set) var position = 0
  public fileprivate(set) var count = 0
  @ObservationIgnored fileprivate weak var page: WebFindPage?
  @ObservationIgnored private weak var previous: NSView?

  public init() {}

  public var query = "" {
    didSet {
      guard oldValue != query else { return }
      position = 0
      count = 0
      page?.send(query)
    }
  }

  public func open() {
    if !isOpen { previous = NSApp.keyWindow?.firstResponder as? NSView }
    isOpen = true
    focus += 1
  }

  public func step(backwards: Bool) {
    guard isOpen, !query.isEmpty else { return }
    page?.send(query, step: backwards ? -1 : 1)
  }

  public func close(restoreFocus: Bool = true) {
    guard isOpen else { return }
    isOpen = false
    query = ""
    if restoreFocus, let previous, let window = previous.window, window.isKeyWindow {
      window.makeFirstResponder(previous)
    }
    previous = nil
  }
}

/// One endpoint per WebView. DOM search runs in an isolated world, including inside the opaque
/// sandbox. Only the bundled CodeMirror editor needs access to its own page's JavaScript objects.
@MainActor
public final class WebFindPage: NSObject, WKScriptMessageHandler {
  public enum Kind { case canvas, editor, preview }
  private let kind: Kind
  private var world: WKContentWorld { kind == .editor ? .page : .defaultClient }
  private weak var owner: PaneFind?
  private weak var view: WKWebView?
  private var frame: WKFrameInfo?
  private var revision = 0
  private var pending: Task<Void, Never>?

  private static let script: String? = {
    guard let url = CanvasPage.url?.deletingLastPathComponent().appending(path: "find.js") else {
      return nil
    }
    return try? String(contentsOf: url, encoding: .utf8)
  }()

  public init(_ kind: Kind) { self.kind = kind }

  public func install(in configuration: WKWebViewConfiguration) {
    let controller = configuration.userContentController
    controller.add(self, contentWorld: world, name: "forcasFind")
    if kind != .editor, let script = Self.script {
      controller.addUserScript(
        WKUserScript(
          source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: kind == .canvas, in: world))
    }
  }

  public func bind(_ find: PaneFind?) {
    guard owner !== find else { return }
    if let old = owner, old.page === self {
      if !old.query.isEmpty { send("") }
      old.page = nil
    }
    owner = find
    guard let find else { return }
    find.page?.bind(nil)
    find.page = self
    if !find.query.isEmpty { send(find.query) }
  }

  fileprivate func send(_ query: String, step: Int = 0) {
    revision += 1
    pending?.cancel()
    guard view != nil else { return }
    if query.isEmpty || step != 0 {
      invoke(query, step: step)
      return
    }
    // Coalesce typing before scanning a large document. A tab switch can also detach the page
    // during this turn. Never scroll the next cached chat to an outgoing query.
    pending = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
      guard !Task.isCancelled else { return }
      self?.invoke(query, step: 0)
    }
  }

  private func invoke(_ query: String, step: Int) {
    view?.callAsyncJavaScript(
      "window.forcasFind(query, step, revision);",
      arguments: ["query": query, "step": step, "revision": revision],
      in: frame, in: world, completionHandler: nil)
  }

  public func userContentController(
    _ controller: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard let web = message.webView, message.frameInfo.isMainFrame == (kind != .preview) else { return }
    if message.body as? String == "ready" {
      // A fresh page or a new editor document can finish loading after the user started typing.
      view = web
      frame = kind == .preview ? message.frameInfo : nil
      if let owner, !owner.query.isEmpty { send(owner.query) }
      return
    }
    guard web === view, let owner, owner.page === self, !owner.query.isEmpty,
      let result = message.body as? [Int], result.count == 3, result[0] == revision,
      result[1] >= 0, result[1] <= result[2]
    else { return }
    owner.position = result[1]
    owner.count = result[2]
  }
}
