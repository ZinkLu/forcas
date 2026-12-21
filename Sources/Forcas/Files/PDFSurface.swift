import AppKit
import Combine
import ForcasChatUI
import ForcasCore
import PDFKit
import SwiftUI

struct PDFSurface: View {
  let document: WorkspaceDocument
  let url: URL
  @State private var reader: PDFReader?
  @State private var failed = false

  var body: some View {
    Group {
      if let reader {
        PDFCanvas(reader: reader, bytes: document.bytes)
      } else if failed {
        DefaultAppCard(document: document) { url }
      } else {
        Color.clear
      }
    }.onAppear {
      guard reader == nil else { return }
      if let pdf = PDFDocument(url: url), let opened = PDFReader(pdf) {
        reader = opened
      } else {
        failed = true
      }
    }
  }
}

private struct PDFCanvas: View {
  @ObservedObject var reader: PDFReader
  let bytes: Int
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    VStack(spacing: 12) {
      GeometryReader { proxy in
        let page = reader.displaySize(in: proxy.size)
        let outline = RoundedRectangle(cornerRadius: 8, style: .continuous)
        PDFHost(view: reader.view, canvas: NSColor(glass.code))
          .frame(width: page.width, height: page.height)
          .clipShape(outline)
          .background {
            outline.fill(.white)
              .shadow(color: glass.ink(0x0F172A, 0, 0.15, 0.36), radius: 15, y: 10)
          }
          .overlay {
            outline.strokeBorder(glass.sheetEdge, lineWidth: 0.75).allowsHitTesting(false)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .onChange(of: proxy.size, initial: true) { _, size in reader.resize(to: size) }
      }
      PreviewControls(scale: Binding(get: { reader.zoom }, set: reader.setZoom), bytes: bytes) {
        HStack(spacing: 2) {
          IconAction("Previous Page", "chevron.left", side: 22, size: 10) { reader.go(-1) }
            .disabled(reader.index == 0)
          Text(verbatim: "\(reader.index + 1) / \(reader.count)").foregroundStyle(glass.primary)
            .padding(.horizontal, 4)
          IconAction("Next Page", "chevron.right", side: 22, size: 10) { reader.go(1) }
            .disabled(reader.index + 1 >= reader.count)
        }
        Rectangle().fill(glass.strong).frame(width: 0.5, height: 12)
      }
    }.padding(.top, 24).padding(.horizontal, 32).padding(.bottom, 16)
  }
}

private struct PDFHost: NSViewRepresentable {
  let view: PDFView
  let canvas: NSColor
  func makeNSView(context: Context) -> PDFView { view }
  func updateNSView(_ view: PDFView, context: Context) {
    if view.backgroundColor != canvas { view.backgroundColor = canvas }
  }
}

/// PDFKit owns scrolling, gestures and selection. Only explicit controls and viewport
/// changes write the scale, so an unrelated SwiftUI refresh never snaps a pinch back.
@MainActor
final class PDFReader: NSObject, ObservableObject {
  private final class PageView: PDFView {
    override func menu(for event: NSEvent) -> NSMenu? { nil }
  }

  let view: PDFView
  let count: Int
  private let pageSize: CGSize
  private var fit: CGFloat = 1
  private var scrollerObservation: AnyCancellable?
  @Published private(set) var index = 0
  @Published private(set) var zoom: CGFloat = 1

  init?(_ document: PDFDocument) {
    guard !document.isLocked, let first = document.page(at: 0) else { return nil }
    let size = first.bounds(for: .cropBox).size
    guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
    pageSize = first.rotation % 180 == 0 ? size : .init(width: size.height, height: size.width)
    count = document.pageCount
    view = PageView()
    super.init()
    view.displayMode = .singlePageContinuous
    view.displayDirection = .vertical
    view.displaysPageBreaks = true
    view.pageBreakMargins = .init(top: 0, left: 0, bottom: 12, right: 0)
    view.pageShadowsEnabled = false
    view.autoScales = false
    view.acceptsDraggedFiles = false
    view.focusRingType = .none
    view.wantsLayer = true
    view.layer?.cornerRadius = 8
    view.layer?.masksToBounds = true
    view.document = document
    if let scroll = view.documentView?.enclosingScrollView {
      // The legacy style reserves space even before PDFKit lays out the first page.
      scroll.scrollerStyle = .overlay
      scroll.hideFileScrollers()
      // PDFKit restores both scrollers on zoom, page changes and clip-view scrolling.
      scrollerObservation = scroll.publisher(for: \.hasVerticalScroller)
        .merge(with: scroll.publisher(for: \.hasHorizontalScroller))
        .filter { $0 }
        .sink { [weak scroll] _ in scroll?.hideFileScrollers() }
    }
    for notification in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(synchronize), name: notification, object: view)
    }
  }

  func displaySize(in viewport: CGSize) -> CGSize {
    let factor = PreviewMetrics.fit(pageSize, in: viewport) * zoom
    return CGSize(
      width: min(viewport.width, (pageSize.width * factor).rounded(.up)),
      height: min(viewport.height, (pageSize.height * factor).rounded(.up)))
  }

  func resize(to viewport: CGSize) {
    guard viewport.width > 1, viewport.height > 1 else { return }
    let previous = zoom
    fit = PreviewMetrics.fit(pageSize, in: viewport)
    view.minScaleFactor = PreviewMetrics.zoomRange.lowerBound * fit
    view.maxScaleFactor = PreviewMetrics.zoomRange.upperBound * fit
    setZoom(previous)
  }

  func setZoom(_ value: CGFloat) {
    let limits = PreviewMetrics.zoomRange
    view.scaleFactor = min(limits.upperBound, max(limits.lowerBound, value)) * fit
    synchronize()
  }

  func go(_ delta: Int) {
    let target = index + delta
    guard (0..<count).contains(target), let page = view.document?.page(at: target) else { return }
    view.go(to: page)
    synchronize()
  }

  @objc private func synchronize() {
    if let page = view.currentPage, let current = view.document?.index(for: page),
      current != index, current < count
    {
      index = current
    }
    let current = view.scaleFactor / fit
    if current.isFinite, current > 0, abs(current - zoom) > 0.0001 { zoom = current }
  }
}
