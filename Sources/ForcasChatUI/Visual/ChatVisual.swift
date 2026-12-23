import ImageIO
import OrcaProtocol
import SwiftUI
import WebKit

struct ChatGallery: View {
  let images: [OrcaChatImage]
  let callbacks: ChatCallbacks
  @State private var selection: Int?
  @Environment(\.glassPalette) private var glass

  var body: some View {
    ScrollView(.horizontal) {
      LazyHStack(spacing: 8) {
        ForEach(images.indices, id: \.self) { index in
          let image = images[index]
          Button {
            if let open = callbacks.openContent { open(.pictures(images, index)) } else { selection = index }
          } label: {
            ChatPicture(image: image, callbacks: callbacks, maxPixels: 512)
              .frame(width: images.count == 1 ? 224 : 116, height: images.count == 1 ? 140 : 92)
              .clipShape(.rect(cornerRadius: 8, style: .continuous)).glassBox(
                glass.code, stroke: glass.subtle)
          }.glassControl().accessibilityLabel(image.alt ?? "Image \(index + 1)")
        }
      }.fixedSize(horizontal: false, vertical: true)
    }.scrollIndicators(.never, axes: [.vertical, .horizontal])
      .sheet(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } })) {
        if let index = selection, images.indices.contains(index) {
          ImageLightbox(images: images, callbacks: callbacks, index: index)
        }
      }
  }
}

private struct ChatPicture: View {
  let image: OrcaChatImage
  let callbacks: ChatCallbacks
  let maxPixels: Int
  private struct Request: Equatable {
    let image: OrcaChatImage
    let canLoad: Bool
  }
  @State private var bitmap: CGImage?
  /// The image that the bitmap shows.
  @State private var shown: OrcaChatImage?
  @State private var loading = true
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Group {
      if let bitmap {
        Image(decorative: bitmap, scale: 2).resizable().scaledToFit()
      } else {
        HStack(spacing: 8) {
          Image(systemName: "photo")
          if let words = image.alt ?? (loading ? nil : "Image unavailable") {
            Text(words).lineLimit(1).truncationMode(.tail)
          }
          if !loading && maxPixels > 512 {
            OpenInOrca(action: callbacks.openOrca)
          }
        }.font(.system(size: 11)).foregroundStyle(glass.secondary).padding(8)
      }
    }.task(id: Request(image: image, canLoad: callbacks.canLoadImages)) {
      if shown == image, bitmap != nil { return }
      bitmap = nil
      loading = true
      // The chat is not connected yet. It asks again as soon as it is.
      guard callbacks.canLoadImages else { return }
      guard let data = await callbacks.loadImage(image), !Task.isCancelled else {
        if !Task.isCancelled { loading = false }
        return
      }
      let size = maxPixels
      let decoded = await Task.detached(priority: .utility) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil as CGImage? }
        let options: [CFString: CFTypeRef] = [
          kCGImageSourceCreateThumbnailFromImageAlways: kCFBooleanTrue,
          kCGImageSourceThumbnailMaxPixelSize: size as CFNumber,
          kCGImageSourceCreateThumbnailWithTransform: kCFBooleanTrue,
          kCGImageSourceShouldCacheImmediately: kCFBooleanTrue
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
      }.value
      if !Task.isCancelled {
        bitmap = decoded
        shown = image
        loading = false
      }
    }
  }
}

struct ImageLightbox: View {
  let images: [OrcaChatImage]
  let callbacks: ChatCallbacks
  /// A window has its own size and its own way to close.
  var fillsWindow = false
  @State var index: Int
  @State private var scale: CGFloat = 1
  @State private var offset = CGSize.zero
  @GestureState private var drag = CGSize.zero
  @GestureState private var zoom: CGFloat = 1
  @Environment(\.dismiss) private var dismiss
  @Environment(\.glassPalette) private var glass
  private var factor: CGFloat { max(1, min(8, scale * zoom)) }

  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 12) {
        if images.count > 1 {
          Button {
            move(-1)
          } label: {
            Image(systemName: "chevron.left")
          }
          .disabled(index == 0).keyboardShortcut(.leftArrow, modifiers: [])
          Text("\(index + 1) / \(images.count)").monospacedDigit()
          Button {
            move(1)
          } label: {
            Image(systemName: "chevron.right")
          }
          .disabled(index + 1 == images.count).keyboardShortcut(.rightArrow, modifiers: [])
        }
        Text(images[index].alt ?? "").lineLimit(1).truncationMode(.tail)
        Spacer()
        Button {
          adjust(scale / 1.5)
        } label: {
          Image(systemName: "minus")
        }.disabled(scale <= 1)
        Button("\(Int(factor * 100))%") { adjust(1) }.monospacedDigit()
        Button {
          adjust(scale * 1.5)
        } label: {
          Image(systemName: "plus")
        }.disabled(scale >= 8)
        if !fillsWindow {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark")
          }.keyboardShortcut(.cancelAction)
        }
      }.glassControl().font(.system(size: 12)).foregroundStyle(glass.secondary)
      GeometryReader { geometry in
        let size = geometry.size
        ChatPicture(image: images[index], callbacks: callbacks, maxPixels: 3072)
          .frame(width: size.width, height: size.height)
          .scaleEffect(factor)
          .offset(bounded(drag, in: size))
          .frame(width: size.width, height: size.height).clipped()
          .contentShape(Rectangle())
          .gesture(
            DragGesture().updating($drag) { value, state, _ in state = value.translation }
              .onEnded { offset = bounded($0.translation, in: size) }
          )
          .simultaneousGesture(
            MagnifyGesture().updating($zoom) { value, state, _ in state = value.magnification }
              .onEnded { adjust(scale * $0.magnification) }
          )
          .onTapGesture(count: 2) { adjust(scale == 1 ? 2 : 1) }
      }
    }.padding(16)
      .frame(width: fillsWindow ? nil : 680, height: fillsWindow ? nil : 480).background(glass.sheet)
  }

  private func bounded(_ translation: CGSize, in size: CGSize) -> CGSize {
    let x = size.width * (factor - 1) / 2
    let y = size.height * (factor - 1) / 2
    return CGSize(
      width: min(x, max(-x, offset.width + translation.width)),
      height: min(y, max(-y, offset.height + translation.height)))
  }
  private func adjust(_ value: CGFloat) {
    scale = max(1, min(8, value))
    if scale == 1 { offset = .zero }
  }
  private func move(_ delta: Int) {
    guard images.indices.contains(index + delta) else { return }
    index += delta
    adjust(1)
  }
}

/// Knows when a person last clicked, because a page can also click its own links.
final class VisualWebView: WKWebView {
  var clicked: TimeInterval = -.infinity

  /// The windows float above other apps. The click that brings them forward counts at once.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func mouseUp(with event: NSEvent) {
    clicked = ProcessInfo.processInfo.systemUptime
    super.mouseUp(with: event)
  }
  override func keyDown(with event: NSEvent) {
    // Return and the space bar press what has the keyboard.
    if [36, 49, 76].contains(event.keyCode) { clicked = ProcessInfo.processInfo.systemUptime }
    super.keyDown(with: event)
  }
}

/// Author-supplied visual content only runs in an opaque sandbox origin.
/// There is no native message bridge, persistent store, network or file access. A link that a person clicks
/// goes to the browser.
struct VisualFrame: NSViewRepresentable {
  /// Share one ephemeral in-memory data store across sandboxed visual frames so WebKit
  /// does not allocate a fresh data store and process slot for every formula or diagram.
  @MainActor static let sharedDataStore = WKWebsiteDataStore.nonPersistent()

  let html: String
  /// A pinch makes the page larger.
  var zooms = false
  /// Called each time a page is on screen.
  var ready: (@MainActor () -> Void)?
  var openLink: ((URL) -> Void)?
  func makeCoordinator() -> Policy { Policy() }
  static func configuration() -> WKWebViewConfiguration {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = sharedDataStore
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    config.mediaTypesRequiringUserActionForPlayback = .all
    return config
  }

  func makeNSView(context: Context) -> VisualWebView {
    let web = VisualWebView(frame: .zero, configuration: Self.configuration())
    web.navigationDelegate = context.coordinator
    web.allowsMagnification = zooms
    return web
  }

  func updateNSView(_ web: VisualWebView, context: Context) {
    context.coordinator.ready = ready
    context.coordinator.openLink = openLink
    guard context.coordinator.document != html else { return }
    context.coordinator.show(html, in: web)
  }

  /// WebKit holds a link that stays in the frame against `frame-src` and drops it before it asks `Policy`.
  /// It asks about a new window, so a link that a person clicks wants one. `#part` stays in the page.
  private static let linkScript = """
    <script>addEventListener('click', e => {
      const a = e.isTrusted && e.composedPath().find(n => n.localName === 'a' || n.localName === 'area');
      if (!a) return;
      const href = a.getAttribute('href') ?? a.getAttribute('xlink:href') ?? '';
      if (href.trim().startsWith('#')) a.removeAttribute('target');
      else a.setAttribute('target', '_blank');
    }, true); document.currentScript.remove()</script>
    """

  static func sandbox(_ html: String) -> String {
    // The sandbox has a separate style tree. Keep overflow scrollable in both documents.
    let scrollStyle = """
      <style>*{scrollbar-width:none!important}*::-webkit-scrollbar{display:none!important}</style>
      """
    // Without a base of its own, `#part` would lead out of the page. A page can't set another one.
    let base = #"<base href="about:srcdoc">"#
    let content = escapeAttribute(base + linkScript + html + scrollStyle)
    return """
      <!doctype html><meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src about:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; font-src data:; img-src data: blob:; base-uri about:; form-action 'none'">
      <meta name="referrer" content="no-referrer">
      \(scrollStyle)
      <style>html,body,iframe{width:100%;height:100%;margin:0;border:0;display:block;color-scheme:light dark}</style>
      <iframe sandbox="allow-scripts allow-popups" referrerpolicy="no-referrer" srcdoc="\(content)"></iframe>
      """
  }

  /// Single-pass UTF-8 HTML attribute escaper avoiding 4× multi-megabyte NSString copies.
  private static func escapeAttribute(_ source: String) -> String {
    let utf8 = Array(source.utf8)
    var out: [UInt8] = []
    out.reserveCapacity(utf8.count + (utf8.count >> 4))
    var runStart = 0
    for i in 0..<utf8.count {
      let replacement: [UInt8]?
      switch utf8[i] {
      case 0x26: replacement = [0x26, 0x61, 0x6D, 0x70, 0x3B]  // &amp;
      case 0x22: replacement = [0x26, 0x71, 0x75, 0x6F, 0x74, 0x3B]  // &quot;
      case 0x3C: replacement = [0x26, 0x6C, 0x74, 0x3B]  // &lt;
      case 0x3E: replacement = [0x26, 0x67, 0x74, 0x3B]  // &gt;
      default: replacement = nil
      }
      if let replacement {
        if i > runStart { out.append(contentsOf: utf8[runStart..<i]) }
        out.append(contentsOf: replacement)
        runStart = i + 1
      }
    }
    if runStart < utf8.count {
      out.append(contentsOf: utf8[runStart..<utf8.count])
    }
    return String(decoding: out, as: UTF8.self)
  }
  static func dismantleNSView(_ view: VisualWebView, coordinator: Policy) {
    coordinator.endRender()
    coordinator.ready = nil
    coordinator.openLink = nil
    view.stopLoading()
    view.navigationDelegate = nil
  }
  final class Policy: NSObject, WKNavigationDelegate {
    var document: String?
    var ready: (@MainActor () -> Void)?
    var openLink: ((URL) -> Void)?
    private var renderInterval: ForcasSignposts.Interval?
    private var hasRestarted = false

    func show(_ html: String, in web: WKWebView) {
      document = html
      hasRestarted = false
      load(html, in: web)
    }

    private func load(_ html: String, in web: WKWebView) {
      beginRender()
      web.loadHTMLString(VisualFrame.sandbox(html), baseURL: nil)
    }

    func beginRender() {
      endRender()
      renderInterval = ForcasSignposts.begin("visual.render")
    }

    func endRender() {
      if let interval = renderInterval {
        ForcasSignposts.end(interval)
        renderInterval = nil
      }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
      endRender()
      ready?()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
      fail(error)
    }

    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
      fail(error)
    }

    /// What there is of a page is better than an empty window.
    private func fail(_ error: any Error) {
      endRender()
      if (error as? URLError)?.code != .cancelled { ready?() }
    }

    /// The process of a large page can be ended by the system, which leaves an empty view.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
      endRender()
      guard let document, !hasRestarted else { return }
      hasRestarted = true
      load(document, in: webView)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
      -> WKNavigationActionPolicy
    {
      let url = action.request.url
      let target = url?.absoluteString ?? ""
      // A part of the same page.
      if action.targetFrame != nil, target.hasPrefix("about:srcdoc#") { return .allow }
      if action.navigationType == .linkActivated {
        let clicked = (webView as? VisualWebView)?.clicked ?? -.infinity
        let isClick = ProcessInfo.processInfo.systemUptime - clicked < 1
        if let url, isClick, Self.opens(url) { openLink?(url) }
        return .cancel
      }
      guard action.navigationType == .other, action.targetFrame != nil,
        ["about:blank", "about:srcdoc"].contains(target)
      else { return .cancel }
      return .allow
    }

    /// The pictures of the page are in it, so an address must not be long enough to carry one away.
    static func opens(_ url: URL) -> Bool {
      CanvasAction.opens(url) && url.absoluteString.utf8.count <= 2048
    }
  }
}
