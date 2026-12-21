import AppKit
import ForcasChatUI
import ForcasCore
import ImageIO
import SwiftUI

struct ImageSurface: View {
  let document: WorkspaceDocument
  let url: URL
  @State private var scale: CGFloat = 1
  @State private var image: NSImage?
  @State private var failed = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    Group {
      if let image {
        VStack(spacing: 12) {
          ImageCanvas(image: image, scale: $scale)
          PreviewControls(scale: $scale, bytes: document.bytes) {
            Text(verbatim: "\(Int(image.size.width)) × \(Int(image.size.height))")
              .padding(.horizontal, 6).font(CompanionType.micro.mono)
            Rectangle().fill(Glass(scheme).strong).frame(width: 0.5, height: 12)
          }
        }.padding(.top, 24).padding(.horizontal, 24).padding(.bottom, 16)
      } else if failed {
        DefaultAppCard(document: document) { url }
      } else {
        Color.clear.overlay { FileLoadingBar().frame(width: 120) }
      }
    }.task(id: url) {
      guard image == nil, !failed else { return }
      let picture = await Task.detached(priority: .userInitiated) { Self.decode(url) }.value
      guard !Task.isCancelled else { return }
      if let picture {
        image = NSImage(cgImage: picture.0, size: picture.1)
      } else {
        failed = true
      }
    }
  }

  /// Bound decoded memory while retaining the actual, orientation-corrected pixel dimensions.
  nonisolated static func decode(_ url: URL) -> (CGImage, CGSize)? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? Int,
      let height = info[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0,
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 5120
        ] as CFDictionary)
    else { return nil }
    let rotated = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
    return (image, rotated ? CGSize(width: height, height: width) : CGSize(width: width, height: height))
  }
}

private struct ImageCanvas: NSViewRepresentable {
  let image: NSImage
  @Binding var scale: CGFloat

  func makeNSView(context: Context) -> ImageScrollView {
    let view = ImageScrollView()
    view.configure(image: image)
    view.onZoom = { scale = $0 }
    return view
  }

  func updateNSView(_ view: ImageScrollView, context: Context) {
    if abs(view.magnification - scale) > 0.0001 { view.magnification = scale }
  }
}

final class ImageScrollView: NSScrollView {
  private final class CenteredClip: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
      var rect = super.constrainBoundsRect(proposedBounds)
      guard let size = documentView?.frame.size else { return rect }
      if rect.width > size.width { rect.origin.x = (size.width - rect.width) / 2 }
      if rect.height > size.height { rect.origin.y = (size.height - rect.height) / 2 }
      return rect
    }
  }

  private final class Picture: NSImageView {
    override func resetCursorRects() { addCursorRect(visibleRect, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { NSCursor.closedHand.set() }
    override func mouseUp(with event: NSEvent) { NSCursor.openHand.set() }
    override func mouseDragged(with event: NSEvent) {
      guard let scroll = enclosingScrollView else { return }
      let clip = scroll.contentView
      let delta = NSPoint(
        x: -event.deltaX / scroll.magnification,
        y: (clip.isFlipped ? -1 : 1) * event.deltaY / scroll.magnification)
      let desired = clip.bounds.offsetBy(dx: delta.x, dy: delta.y)
      clip.scroll(to: clip.constrainBoundsRect(desired).origin)
      scroll.reflectScrolledClipView(clip)
    }
  }

  private let picture = Picture()
  var onZoom: ((CGFloat) -> Void)?

  func configure(image: NSImage) {
    contentView = CenteredClip()
    hideFileScrollers()
    drawsBackground = false
    contentView.drawsBackground = false
    allowsMagnification = true
    minMagnification = PreviewMetrics.zoomRange.lowerBound
    maxMagnification = PreviewMetrics.zoomRange.upperBound
    picture.image = image
    picture.imageScaling = .scaleProportionallyUpOrDown
    documentView = picture
    NotificationCenter.default.addObserver(
      self, selector: #selector(reportZoom), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
  }

  override func layout() {
    super.layout()
    guard let size = picture.image?.size, bounds.width > 1, bounds.height > 1 else { return }
    let ratio = PreviewMetrics.fit(size, in: contentSize)
    let target = CGSize(
      width: max(1, (size.width * ratio).rounded()), height: max(1, (size.height * ratio).rounded()))
    if picture.frame.size != target {
      picture.frame.size = target
      contentView.scroll(to: contentView.constrainBoundsRect(contentView.bounds).origin)
    }
  }

  override func magnify(with event: NSEvent) {
    super.magnify(with: event)
    reportZoom()
  }

  @objc private func reportZoom() {
    onZoom?(magnification)
  }
}
