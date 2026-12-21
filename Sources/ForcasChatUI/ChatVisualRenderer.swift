import AppKit
import Foundation
import OrcaProtocol
import WebKit

struct VisualSnapshotKey: Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    case math(fragments: [MathFragments], display: Bool)
    case diagram(String)
  }

  let kind: Kind
  let dark: Bool
  let bucketWidth: Int

  init(kind: Kind, dark: Bool, width: CGFloat) {
    self.kind = kind
    self.dark = dark
    // Quantize width into 32pt buckets so minor layout jitters keep hitting the cache.
    let clamped = max(160, min(960, Int(width.rounded())))
    self.bucketWidth = ((clamped + 15) / 32) * 32
  }
}

struct RenderedVisualSnapshot: Sendable {
  let image: CGImage
  let size: CGSize
  let scale: CGFloat

  var pixelCost: Int {
    max(1, image.width * image.height * 4)
  }
}

/// Shared offscreen headless `WKWebView` renderer for KaTeX equations and Mermaid diagrams.
/// Loads bundled scripts once in an opaque-origin, network-denied WebKit host, serializes renders,
/// snapshots at 2× Retina into a bounded LRU `CGImage` cache, recovers cleanly if WebContent crashes,
/// and tears down the offscreen host after idle inactivity to bound memory usage.
@MainActor
final class ChatVisualRenderer: NSObject, WKNavigationDelegate {
  static let shared = ChatVisualRenderer()

  private let cache = BoundedLRUCache<VisualSnapshotKey, RenderedVisualSnapshot>(
    maxCount: 64,
    maxCost: 32 * 1024 * 1024
  )

  private struct PendingRequest {
    let key: VisualSnapshotKey
    let continuation: CheckedContinuation<RenderedVisualSnapshot?, Never>
  }

  private var window: NSWindow?
  private var webView: WKWebView?
  private var hostReady = false
  private var hostLoadContinuations: [CheckedContinuation<Bool, Never>] = []
  private var queue: [PendingRequest] = []
  private var processing = false
  private var renderSequence = 0
  private var idleTeardownTask: Task<Void, Never>?
  private var hostLoadTimeoutTask: Task<Void, Never>?
  private(set) var hostCreationCount = 0

  override private init() {
    super.init()
  }

  func cachedSnapshot(for key: VisualSnapshotKey) -> RenderedVisualSnapshot? {
    cache.get(key)
  }

  func clearCache() {
    cache.removeAll()
  }

  func tearDownHost() {
    idleTeardownTask?.cancel()
    idleTeardownTask = nil
    hostLoadTimeoutTask?.cancel()
    hostLoadTimeoutTask = nil
    hostReady = false
    let pendingLoads = hostLoadContinuations
    hostLoadContinuations.removeAll()
    for continuation in pendingLoads { continuation.resume(returning: false) }
    webView?.stopLoading()
    webView?.navigationDelegate = nil
    webView = nil
    window?.contentView = nil
    window?.close()
    window = nil
  }

  var hasActiveHost: Bool { webView != nil }

  func render(_ key: VisualSnapshotKey) async -> RenderedVisualSnapshot? {
    if let hit = cache.get(key) { return hit }
    return await withCheckedContinuation { continuation in
      queue.append(PendingRequest(key: key, continuation: continuation))
      if !processing {
        processing = true
        Task { @MainActor [weak self] in
          await self?.drainQueue()
        }
      }
    }
  }

  private func drainQueue() async {
    defer {
      processing = false
      scheduleIdleTeardown()
    }
    idleTeardownTask?.cancel()
    idleTeardownTask = nil

    while !queue.isEmpty {
      let request = queue.removeFirst()
      if let hit = cache.get(request.key) {
        request.continuation.resume(returning: hit)
        continue
      }
      let snapshot = await performRender(request.key)
      if let snapshot {
        cache.set(snapshot, for: request.key, cost: snapshot.pixelCost)
      }
      request.continuation.resume(returning: snapshot)
    }
  }

  private func scheduleIdleTeardown() {
    idleTeardownTask?.cancel()
    idleTeardownTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .seconds(60), tolerance: .seconds(10))
      } catch { return }
      guard let self, !self.processing, self.queue.isEmpty else { return }
      self.tearDownHost()
    }
  }

  private func ensureHostReady() async -> Bool {
    if hostReady, webView != nil, window != nil { return true }
    if webView != nil {
      return await withCheckedContinuation { continuation in
        hostLoadContinuations.append(continuation)
      }
    }

    let katexJS = await Task.detached(priority: .userInitiated) { ChatRenderScripts.katex }.value
    let mermaidJS = await Task.detached(priority: .userInitiated) { ChatRenderScripts.mermaid }.value
    guard !katexJS.isEmpty, !mermaidJS.isEmpty else { return false }

    _ = NSApplication.shared
    let initialBounds = CGRect(x: 0, y: 0, width: 540, height: 260)
    let config = WKWebViewConfiguration()
    config.websiteDataStore = VisualFrame.sharedDataStore
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    config.mediaTypesRequiringUserActionForPlayback = .all

    let web = WKWebView(frame: initialBounds, configuration: config)
    web.navigationDelegate = self
    web.allowsMagnification = false

    let offscreen = NSWindow(
      contentRect: initialBounds,
      styleMask: .borderless,
      backing: .buffered,
      defer: false
    )
    offscreen.isReleasedWhenClosed = false
    offscreen.isExcludedFromWindowsMenu = true
    offscreen.contentView = web

    window = offscreen
    webView = web
    hostReady = false
    hostCreationCount += 1

    let bootstrap = Self.bootstrapDocument(katex: katexJS, mermaid: mermaidJS)
    hostLoadTimeoutTask?.cancel()
    hostLoadTimeoutTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .seconds(10), tolerance: .seconds(1))
      } catch { return }
      guard let self, !self.hostReady else { return }
      self.tearDownHost()
    }
    return await withCheckedContinuation { continuation in
      hostLoadContinuations.append(continuation)
      web.loadHTMLString(bootstrap, baseURL: nil)
    }
  }

  private func performRender(_ key: VisualSnapshotKey) async -> RenderedVisualSnapshot? {
    let interval = ForcasSignposts.begin("visual.render")
    defer { ForcasSignposts.end(interval) }

    guard await ensureHostReady(), let web = webView, let hostWindow = window else { return nil }

    let width = CGFloat(key.bucketWidth)
    let maxHeight: CGFloat
    let backgroundHex: String
    switch key.kind {
    case .math(_, let display):
      maxHeight = display ? 180 : 120
      backgroundHex = key.dark ? "#13151A" : "#FFFFFF"
    case .diagram:
      maxHeight = 260
      backgroundHex = key.dark ? "#101216" : "#F3F5F9"
    }

    hostWindow.appearance = NSAppearance(named: key.dark ? .darkAqua : .aqua)
    let workBounds = CGRect(x: 0, y: 0, width: width, height: maxHeight)
    hostWindow.setContentSize(workBounds.size)
    web.frame = workBounds

    renderSequence &+= 1
    let seq = renderSequence

    do {
      let measuredHeight: Double?
      switch key.kind {
      case .math(let fragments, let display):
        let kinds = fragments.map { fragment -> String in
          switch fragment {
          case .words: "w"
          case .formula: "f"
          }
        }
        let values = fragments.map { fragment -> String in
          switch fragment {
          case .words(let text): text
          case .formula(let source): source
          }
        }
        let result = try await web.callAsyncJavaScript(
          "return await window.__forcasRenderMath(kinds, values, display, dark, bg, maxH);",
          arguments: [
            "kinds": kinds,
            "values": values,
            "display": display,
            "dark": key.dark,
            "bg": backgroundHex,
            "maxH": Double(maxHeight)
          ],
          in: nil,
          contentWorld: .page
        )
        measuredHeight = (result as? NSNumber)?.doubleValue
      case .diagram(let source):
        let result = try await web.callAsyncJavaScript(
          "return await window.__forcasRenderDiagram(source, dark, bg, maxH, seq);",
          arguments: [
            "source": source,
            "dark": key.dark,
            "bg": backgroundHex,
            "maxH": Double(maxHeight),
            "seq": seq
          ],
          in: nil,
          contentWorld: .page
        )
        measuredHeight = (result as? NSNumber)?.doubleValue
      }

      guard let rawHeight = measuredHeight, rawHeight.isFinite, rawHeight > 0 else { return nil }
      let clampedHeight = CGFloat(min(Double(maxHeight), max(24, ceil(rawHeight))))
      let finalRect = CGRect(x: 0, y: 0, width: width, height: clampedHeight)
      hostWindow.setContentSize(finalRect.size)
      web.frame = finalRect

      // Force synchronous layout flush and yield one macrotask without requestAnimationFrame
      // (WebKit suspends rAF in offscreen un-ordered NSWindows).
      _ = try? await web.callAsyncJavaScript(
        "void document.documentElement.offsetHeight; return await new Promise(r => setTimeout(() => r(true), 0));",
        arguments: [:],
        in: nil,
        contentWorld: .page
      )

      let backingScale = max(1, hostWindow.backingScaleFactor)
      let snapConfig = WKSnapshotConfiguration()
      snapConfig.rect = finalRect
      snapConfig.snapshotWidth = NSNumber(value: Double(width * (2.0 / backingScale)))
      snapConfig.afterScreenUpdates = true

      let nsImage = try await web.takeSnapshot(configuration: snapConfig)
      guard let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
        cgImage.width > 0, cgImage.height > 0
      else { return nil }
      let actualScale = max(1, CGFloat(cgImage.width) / max(1, finalRect.width))
      return RenderedVisualSnapshot(image: cgImage, size: finalRect.size, scale: actualScale)
    } catch {
      return nil
    }
  }

  // MARK: - WKNavigationDelegate

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard webView === self.webView else { return }
    hostLoadTimeoutTask?.cancel()
    hostLoadTimeoutTask = nil
    hostReady = true
    let waiters = hostLoadContinuations
    hostLoadContinuations.removeAll()
    for waiter in waiters { waiter.resume(returning: true) }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
    guard webView === self.webView else { return }
    tearDownHost()
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
  ) {
    guard webView === self.webView else { return }
    tearDownHost()
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    guard webView === self.webView else { return }
    tearDownHost()
  }

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
    -> WKNavigationActionPolicy
  {
    let target = action.request.url?.absoluteString ?? ""
    guard action.navigationType == .other, action.targetFrame?.isMainFrame == true, target == "about:blank"
    else { return .cancel }
    return .allow
  }

  // MARK: - Opaque Bootstrap Host Document

  private static func bootstrapDocument(katex: String, mermaid: String) -> String {
    """
    <!doctype html><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; font-src data:; img-src data: blob:; base-uri 'none'; form-action 'none'">
    <meta name="referrer" content="no-referrer">
    <style>
      *{box-sizing:border-box;scrollbar-width:none!important}
      *::-webkit-scrollbar{display:none!important}
      html,body{margin:0;padding:0;width:100%;overflow:hidden}
      body{font:13px/1.45 -apple-system;white-space:pre-wrap;overflow-wrap:anywhere}
      #stage{display:block;width:100%}
      math{font-size:1.16em}
      math[display=block]{margin:4px 0}
      pre{margin:0;white-space:pre-wrap;font:11px/1.4 ui-monospace,SFMono-Regular,Menlo,monospace}
      svg{display:block;margin:auto;max-width:100%;height:auto}
    </style>
    <div id="stage"></div>
    <script>\(katex)</script>
    <script>\(mermaid)</script>
    <script>
      const stage = document.getElementById("stage");
      function applyTheme(dark, bg) {
        document.documentElement.style.colorScheme = dark ? "dark" : "light";
        document.documentElement.style.backgroundColor = bg;
        document.body.style.backgroundColor = bg;
        document.body.style.color = dark ? "#f5f7fb" : "#14161a";
      }
      window.__forcasRenderMath = async function(kinds, values, display, dark, bg, maxH) {
        applyTheme(dark, bg);
        stage.style.padding = display ? "4px 0" : "0";
        stage.replaceChildren();
        for (let i = 0; i < kinds.length; i++) {
          if (kinds[i] === "w") {
            stage.appendChild(document.createTextNode(values[i]));
          } else {
            const span = document.createElement("span");
            katex.render(values[i], span, {
              output: "mathml",
              trust: false,
              throwOnError: false,
              maxExpand: 500,
              maxSize: 12,
              displayMode: !!display
            });
            stage.appendChild(span);
          }
        }
        await Promise.race([document.fonts.ready, new Promise(r => setTimeout(r, 100))]);
        void stage.offsetHeight;
        await new Promise(r => setTimeout(r, 0));
        const rect = stage.getBoundingClientRect();
        return Math.min(maxH, Math.max(24, Math.ceil(rect.height + 2)));
      };
      window.__forcasRenderDiagram = async function(source, dark, bg, maxH, seq) {
        applyTheme(dark, bg);
        stage.style.padding = "6px 4px";
        stage.replaceChildren();
        mermaid.initialize({
          startOnLoad: false,
          securityLevel: "strict",
          maxTextSize: 49152,
          suppressErrorRendering: true,
          theme: dark ? "dark" : "neutral",
          htmlLabels: false
        });
        try {
          const result = await mermaid.render("diagram_" + seq, source);
          stage.innerHTML = result.svg;
          const svg = stage.querySelector("svg");
          if (svg) {
            svg.style.maxHeight = (maxH - 12) + "px";
            svg.style.maxWidth = "100%";
            svg.style.height = "auto";
          }
        } catch (_) {
          const pre = document.createElement("pre");
          pre.textContent = source;
          stage.appendChild(pre);
        }
        await Promise.race([document.fonts.ready, new Promise(r => setTimeout(r, 100))]);
        void stage.offsetHeight;
        await new Promise(r => setTimeout(r, 0));
        const rect = stage.getBoundingClientRect();
        return Math.min(maxH, Math.max(40, Math.ceil(rect.height + 4)));
      };
    </script>
    """
  }
}
