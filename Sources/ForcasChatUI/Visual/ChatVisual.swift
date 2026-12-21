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
      LazyHStack(spacing: 6) {
        ForEach(images.indices, id: \.self) { index in
          let image = images[index]
          Button {
            selection = index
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
  @State private var bitmap: CGImage?
  @State private var loading = true
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Group {
      if let bitmap {
        Image(decorative: bitmap, scale: 2).resizable().scaledToFit()
      } else {
        HStack(spacing: 8) {
          Image(systemName: "photo")
          if let alt = image.alt { Text(alt).lineLimit(1).truncationMode(.tail) }
          if !loading && maxPixels > 512 {
            Button("Open in Orca", action: callbacks.openOrca).glassControl()
          }
        }.font(.system(size: 11)).foregroundStyle(glass.secondary).padding(8)
      }
    }.task(id: image) {
      bitmap = nil
      loading = true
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
        loading = false
      }
    }
  }
}

private struct ImageLightbox: View {
  let images: [OrcaChatImage]
  let callbacks: ChatCallbacks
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
        Button {
          dismiss()
        } label: {
          Image(systemName: "xmark")
        }.keyboardShortcut(.cancelAction)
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
    }.padding(16).frame(width: 680, height: 480).background(glass.sheet)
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

struct ChatVisual: View {
  let file: String
  let title: String?
  let callbacks: ChatCallbacks
  @State private var html: String?
  @State private var expanded = true
  @State private var loading = true
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(spacing: 0) {
      Button {
        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) { expanded.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "chart.xyaxis.line")
          Text(title ?? file).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.tail)
          Spacer(minLength: 0)
          Image(systemName: expanded ? "chevron.down" : "chevron.right")
        }.font(.system(size: 11)).foregroundStyle(glass.secondary).padding(.horizontal, 12).frame(height: 32)
      }.glassControl()
      if expanded {
        if let html {
          VisualFrame(html: html).frame(height: 304).id(file)
        } else if !loading {
          Button("Open in Orca", action: callbacks.openOrca).glassControl()
            .font(.system(size: 11)).foregroundStyle(glass.primary).padding(8).glassBox(glass.pill).padding(
              .bottom, 8)
        }
      }
    }
    .clipShape(.rect(cornerRadius: 12, style: .continuous))
    .glassBox(glass.card, radius: 12, stroke: glass.subtle)
    .task(id: file) {
      html = nil
      loading = true
      defer { loading = false }
      guard ChatMarkdown.validVisualFile(file), let page = await callbacks.readVisual(file),
        !Task.isCancelled, page.utf8.count <= 524_288
      else { return }
      html = page
    }
  }
}

/// Author-supplied visual content only runs in an opaque sandbox origin.
/// There is no native message bridge, persistent store, network or file access.
struct VisualFrame: NSViewRepresentable {
  /// Share one ephemeral in-memory data store across sandboxed visual frames so WebKit
  /// does not allocate a fresh data store and process slot for every formula or diagram.
  @MainActor static let sharedDataStore = WKWebsiteDataStore.nonPersistent()

  let html: String
  func makeCoordinator() -> Policy { Policy() }
  func makeNSView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = Self.sharedDataStore
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    config.mediaTypesRequiringUserActionForPlayback = .all
    let web = WKWebView(frame: .zero, configuration: config)
    web.navigationDelegate = context.coordinator
    web.allowsMagnification = false
    return web
  }

  func updateNSView(_ web: WKWebView, context: Context) {
    guard context.coordinator.document != html else { return }
    context.coordinator.document = html
    context.coordinator.beginRender()
    web.loadHTMLString(Self.sandbox(html), baseURL: nil)
  }

  static func sandbox(_ html: String) -> String {
    // The sandbox has a separate style tree. Keep overflow scrollable in both documents.
    let scrollStyle = """
      <style>*{scrollbar-width:none!important}*::-webkit-scrollbar{display:none!important}</style>
      """
    let content = escapeAttribute(html + scrollStyle)
    return """
      <!doctype html><meta charset="utf-8">
      <meta http-equiv="Content-Security-Policy" content="default-src 'none'; frame-src about:; style-src 'unsafe-inline'; script-src 'unsafe-inline'; font-src data:; img-src data: blob:; base-uri 'none'; form-action 'none'">
      <meta name="referrer" content="no-referrer">
      \(scrollStyle)
      <style>html,body,iframe{width:100%;height:100%;margin:0;border:0;display:block;color-scheme:light dark}</style>
      <iframe sandbox="allow-scripts" referrerpolicy="no-referrer" srcdoc="\(content)"></iframe>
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
  static func dismantleNSView(_ view: WKWebView, coordinator: Policy) {
    coordinator.endRender()
    view.stopLoading()
    view.navigationDelegate = nil
  }
  final class Policy: NSObject, WKNavigationDelegate {
    var document: String?
    private var renderInterval: ForcasSignposts.Interval?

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
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
      endRender()
    }

    func webView(
      _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
      endRender()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
      -> WKNavigationActionPolicy
    {
      let target = action.request.url?.absoluteString ?? ""
      guard action.navigationType == .other, action.targetFrame != nil,
        ["about:blank", "about:srcdoc"].contains(target)
      else { return .cancel }
      return .allow
    }
  }
}
