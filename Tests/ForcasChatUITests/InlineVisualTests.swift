import AppKit
import OrcaProtocol
import SwiftUI
import WebKit
import XCTest

@testable import ForcasChatUI

final class InlineVisualTests: XCTestCase {
  @MainActor
  func testRepeatedFilesAndEscapeHaveOneOwner() {
    let presenter = VisualPresenter()
    var callback: (@MainActor () -> Bool)?
    var callbacks = ChatCallbacks()
    callbacks.visualEscape = { callback = $0 }
    let one = VisualTarget(source: .page(file: "plot.html", title: "First"), callbacks: callbacks)
    let two = VisualTarget(source: .page(file: "plot.html", title: "Second"), callbacks: callbacks)
    presenter.open(two)
    presenter.open(one)
    XCTAssertEqual(presenter.popup?.id, two.id)
    XCTAssertEqual(callback?(), true)
    XCTAssertNil(callback)
    XCTAssertNil(presenter.popup)
  }

  @MainActor
  func testAHostWithWindowsGetsThePageInsteadOfThePopup() {
    let presenter = VisualPresenter()
    var opened: [String] = []
    var callbacks = ChatCallbacks()
    callbacks.openPreview = { opened = [$0, $1] }
    callbacks.visualEscape = { _ in XCTFail("The chat has nothing to close") }
    let target = VisualTarget(source: .page(file: "plot.html", title: "Plot"), callbacks: callbacks)
    presenter.open(target)
    XCTAssertEqual(opened, ["plot.html", "Plot"])
    XCTAssertNil(presenter.popup)
  }

  @MainActor
  func testOnlyPagesAndDiagramsHaveHTML() throws {
    XCTAssertEqual(PreviewContent.page("<p>").html(isDark: true), "<p>")
    XCTAssertEqual(ChatDocumentHTML.page("<p>Simple page</p>", dark: false), "<p>Simple page</p>")
    let page = "<div class=mermaid>flowchart LR; A-->B</div>"
    XCTAssertEqual(PreviewContent.page(page).html(isDark: false), page)
    let source = "flowchart LR\nA --> B"
    let diagram = try XCTUnwrap(PreviewContent.diagram(source).html(isDark: false))
    XCTAssertTrue(diagram.contains("A --&gt; B"))
    XCTAssertTrue(diagram.contains("max-height:none"))
    XCTAssertFalse(ChatDocumentHTML.diagram(source, dark: false).contains("max-height:none"))
    XCTAssertNil(PreviewContent.markdown("# A").html(isDark: false))
    XCTAssertNil(PreviewContent.pictures([], 0).html(isDark: false))
  }

  @MainActor
  func testMarkdownFileOpensDiagramInItsOwnOverlay() async throws {
    _ = NSApplication.shared
    let markdown = "```Mermaid\nflowchart LR\nA[Read] --> B[Run]\n```"
    let surface = PreviewSurface(.markdown(markdown), callbacks: .init())
    let host = NSHostingView(rootView: surface.frame(width: 540, height: 380))
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 540, height: 380), styleMask: .borderless, backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.alphaValue = 0
    window.orderFrontRegardless()
    defer { window.close() }
    func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
      if let match = view as? T { return match }
      for child in view.subviews {
        if let match = find(type, in: child) { return match }
      }
      return nil
    }
    for _ in 0..<200 {
      try await Task.sleep(for: .milliseconds(25))
      guard let canvas = find(CanvasWebView.self, in: host) else { continue }
      let clicked = try await canvas.evaluateJavaScript(
        "(() => { const b = document.querySelector('button[title=\"Open in Window\"]'); b?.click(); return !!b })()"
      )
      if clicked as? Bool == true { break }
    }
    for _ in 0..<150 {
      try await Task.sleep(for: .milliseconds(25))
      guard let frame = find(VisualWebView.self, in: host), !frame.isLoading else { continue }
      let hasDiagram = try await frame.evaluateJavaScript(
        "document.querySelector('iframe')?.srcdoc.includes('A[Read] --&gt; B[Run]')")
      if hasDiagram as? Bool == true {
        XCTAssertGreaterThan(frame.bounds.height, 100)
        return
      }
    }
    XCTFail("The Markdown file did not present its diagram")
  }

  @MainActor
  func testDocumentReadIsDeferredLocalAndSizeLimited() async {
    var requests: [String] = []
    var callbacks = ChatCallbacks()
    callbacks.readVisual = { file in
      requests.append(file)
      return String(repeating: "a", count: OrcaVisualImages.longestPage + 1)
    }
    let invalid = VisualTarget(source: .page(file: "../a.html", title: "Plot"), callbacks: callbacks)
    let bad = await invalid.load()
    XCTAssertNil(bad)
    let valid = VisualTarget(source: .page(file: "a.html", title: "Plot"), callbacks: callbacks)
    XCTAssertTrue(requests.isEmpty)
    let large = await valid.load()
    XCTAssertEqual(requests, ["a.html"])
    XCTAssertNil(large)
  }

  @MainActor
  private func load(
    _ html: String, policy: VisualFrame.Policy, scriptsOpenWindows: Bool = false
  ) async throws -> (view: VisualWebView, window: NSWindow) {
    _ = NSApplication.shared
    let configuration = VisualFrame.configuration()
    if scriptsOpenWindows { configuration.preferences.javaScriptCanOpenWindowsAutomatically = true }
    let frame = CGRect(x: 0, y: 0, width: 320, height: 240)
    let view = VisualWebView(frame: frame, configuration: configuration)
    view.navigationDelegate = policy
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    let check = "<script>onmessage=e=>{if(e.origin==='null')document.title=e.data}</script>"
    view.loadHTMLString(VisualFrame.sandbox(html) + check, baseURL: nil)
    try await wait(for: "ready", in: view)
    return (view, window)
  }

  @MainActor
  private func wait(for title: String, in view: WKWebView, line: UInt = #line) async throws {
    for _ in 0..<150 {
      if try await view.evaluateJavaScript("document.title") as? String == title { return }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTFail("The page never said \(title)", line: line)
  }

  @MainActor
  func testInlineHTMLRendersMermaidOfflineWithoutOpeningTheSandbox() async throws {
    let policy = VisualFrame.Policy()
    defer { withExtendedLifetime(policy) {} }
    for dark in [false, true] {
      let html = """
        <script>
        let blocked = false;
        addEventListener('securitypolicyviolation', e => {
          if (e.effectiveDirective.startsWith('script-src')) blocked = true;
        });
        </script>
        <script src="https://cdn.jsdelivr.net/npm/mermaid/dist/mermaid.min.js"></script>
        <script>mermaid.initialize({startOnLoad:true})</script>
        <pre class="mermaid">flowchart LR
          A[Read] --&gt; B[Run]</pre>
        <div class="mermaid" id="bad">invalid diagram</div>
        <div class="mermaid"><svg id="existing"></svg></div>
        <pre><code class="language-mermaid">graph TD; X--&gt;Y</code></pre>
        <pre><code class="language-js">ordinary code</code></pre>
        <script>
        const poll = setInterval(() => {
          const diagrams = document.querySelectorAll(':is(.mermaid, .language-mermaid) > svg .nodes');
          if (diagrams.length !== 2 || !blocked) return;
          const visible = [...diagrams].every(g => {
            const r = g.getBoundingClientRect();
            return r.width > 20 && r.height > 20 && r.width <= innerWidth;
          });
          const source = document.querySelector('#existing')
            && document.querySelector('#bad').textContent === 'invalid diagram'
            && document.querySelector('.language-js').textContent === 'ordinary code';
          const config = mermaid.mermaidAPI.getConfig();
          const configured = config.theme === '\(dark ? "dark" : "neutral")'
            && getComputedStyle(document.documentElement).colorScheme === '\(dark ? "dark" : "light")'
            && config.securityLevel === 'strict' && config.htmlLabels === false;
          clearInterval(poll);
          parent.postMessage(visible && source && configured && !window.webkit?.messageHandlers?.canvas
            ? 'ready' : 'failed', '*');
        }, 20);
        </script>
        """
      let (view, window) = try await load(ChatDocumentHTML.page(html, dark: dark), policy: policy)
      defer { window.close() }
      let inFrame = try await view.evaluateJavaScript(
        "document.querySelector('iframe').contentDocument === null && !window.mermaid")
      XCTAssertEqual(inFrame as? Bool, true)
    }
  }

  /// How many pixels of the view are red. The colors of a snapshot depend on the display, so this is loose.
  @MainActor
  private func redPixels(of view: WKWebView) async throws -> Int {
    let shot = try await view.takeSnapshot(configuration: nil)
    let image = try XCTUnwrap(shot.cgImage(forProposedRect: nil, context: nil, hints: nil))
    let (width, height) = (320, 240)
    let context = try XCTUnwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    return stride(from: 0, to: width * height * 4, by: 4).filter {
      bytes[$0] > 170 && bytes[$0 + 1] < 100 && bytes[$0 + 2] < 100
    }.count
  }

  /// The page of an Agent names its picture by path. It was a blank window.
  @MainActor
  func testAPageDrawsThePictureThatItNames() async throws {
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 80, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 120, height: 80).fill()
    NSGraphicsContext.restoreGraphicsState()
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    let probe = """
      <script>const all = [...document.images], timer = setInterval(() => {
        if (!all.every(i => i.complete)) return;
        clearInterval(timer);
        parent.postMessage(all.map(i => i.naturalWidth).join() === '120,320' ? 'ready' : 'empty', '*');
      }, 20)</script>
      """
    let html = "<!doctype html><img src=\"shot.png\"><img src=\"https://example.com/a.png\">" + probe
    let filled = await OrcaVisualImages.fill(html) { _, _ in .init(type: "image/png", data: png) }
    let policy = VisualFrame.Policy()
    defer { withExtendedLifetime(policy) {} }
    let (view, window) = try await load(filled, policy: policy)
    defer { window.close() }
    let red = try await redPixels(of: view)
    XCTAssertGreaterThan(red, 4000, "the picture must be on screen, not only in the page")
  }

  /// Presses and releases the mouse, `x` and `y` points from the top left corner of the page.
  @MainActor
  private func click(x: CGFloat, y: CGFloat, in view: VisualWebView) throws {
    let window = try XCTUnwrap(view.window)
    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: kind, location: CGPoint(x: x, y: view.bounds.height - y), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
          eventNumber: 1, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0))
      window.sendEvent(event)
    }
  }

  /// A real click, with the settings of the app. WebKit drops some links before it asks the app, and a click
  /// from a script would not show it.
  @MainActor
  func testALinkOfAPageOpensWhenAPersonClicksIt() async throws {
    var opened: [String] = []
    let policy = VisualFrame.Policy()
    policy.openLink = { opened.append($0.absoluteString) }
    defer { withExtendedLifetime(policy) {} }
    let html = """
      <style>a { position: fixed; left: 0; width: 200px; height: 30px }</style>
      <a id="plain" style="top: 0" href="https://example.com/plain">a</a>
      <a id="blank" style="top: 40px" href="https://example.com/blank" target="_blank">b</a>
      <a id="self" style="top: 80px" href="https://example.com/self" target="_self"><b>c</b></a>
      <a id="file" style="top: 120px" href="file:///etc/hosts">d</a>
      <a id="part" style="top: 160px" href="#end" target="_blank">e</a>
      <div style="height: 3000px"></div><p id="end">f</p>
      <script>
      const say = word => parent.postMessage(word, '*');
      addEventListener('click', e => {
        const id = e.target.closest('a').id;
        setTimeout(() => say(id + (scrollY > 0 ? ' below' : ' on top')), 300);
      });
      say('ready');
      </script>
      """
    let (view, window) = try await load(html, policy: policy)
    defer { window.close() }
    window.alphaValue = 0
    window.orderFrontRegardless()

    var expected: [String] = []
    for (id, y) in [("plain", 15), ("blank", 55), ("self", 95)] {
      try click(x: 4, y: CGFloat(y), in: view)
      try await wait(for: id + " on top", in: view)
      expected.append("https://example.com/" + id)
      XCTAssertEqual(opened, expected, "one click opens \(id) once")
    }
    try click(x: 4, y: 135, in: view)
    try await wait(for: "file on top", in: view)
    XCTAssertEqual(opened, expected, "a page opens no files")
    try click(x: 4, y: 175, in: view)
    try await wait(for: "part below", in: view)
    XCTAssertEqual(opened, expected, "a part of the page stays in the page")
  }

  /// Scripts of this page may open windows, so that their clicks get as far as the policy.
  @MainActor
  func testAPageCannotClickItsOwnLinks() async throws {
    var opened: [String] = []
    let policy = VisualFrame.Policy()
    policy.openLink = { opened.append($0.absoluteString) }
    defer { withExtendedLifetime(policy) {} }
    let html = """
      <a id="web" href="https://example.com/a" target="_blank">a</a>
      <script>
      let count = 0;
      onmessage = () => {
        document.getElementById('web').click();
        setTimeout(() => parent.postMessage('done ' + ++count, '*'), 300);
      };
      parent.postMessage('ready', '*');
      </script>
      """
    let (view, window) = try await load(html, policy: policy, scriptsOpenWindows: true)
    defer { window.close() }
    let click = "frames[0].postMessage('click', '*'); true"
    _ = try await view.evaluateJavaScript(click)
    try await wait(for: "done 1", in: view)
    XCTAssertEqual(opened, [])

    // The same click right after one of a person does open, so the policy was asked before.
    view.clicked = ProcessInfo.processInfo.systemUptime
    _ = try await view.evaluateJavaScript(click)
    try await wait(for: "done 2", in: view)
    XCTAssertEqual(opened, ["https://example.com/a"])
  }

  @MainActor
  func testALinkCannotCarryThePageAway() throws {
    let short = try XCTUnwrap(URL(string: "https://example.com/a?b=c"))
    XCTAssertTrue(VisualFrame.Policy.opens(short))
    XCTAssertTrue(VisualFrame.Policy.opens(try XCTUnwrap(URL(string: "mailto:a@example.com"))))
    let long = "https://example.com/?a=" + String(repeating: "a", count: 2048)
    for link in ["file:///etc/hosts", "forcas://pair", "javascript:alert(1)", long] {
      XCTAssertFalse(VisualFrame.Policy.opens(try XCTUnwrap(URL(string: link))), link)
    }
  }
}
