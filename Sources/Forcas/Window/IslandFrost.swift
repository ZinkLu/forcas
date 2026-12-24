import AppKit
import SwiftUI

/// Clear glass has no public behind-window blending mode or concave material mask. Keep one
/// behind-window view through the fold and control its contribution in the mask's alpha channel.
struct IslandFrost: NSViewRepresentable {
  let pose: IslandPose

  func makeNSView(context: Context) -> Backdrop {
    let view = Backdrop()
    view.material = .hudWindow
    view.blendingMode = .behindWindow
    view.state = .active
    updateNSView(view, context: context)
    return view
  }

  func updateNSView(_ view: Backdrop, context: Context) {
    let appearance: NSAppearance.Name = context.environment.colorScheme == .dark ? .darkAqua : .aqua
    if view.appearance?.name != appearance { view.appearance = NSAppearance(named: appearance) }
    view.apply(
      Mask(
        pose: pose, scale: context.environment.displayScale,
        reduceTransparency: context.environment.accessibilityReduceTransparency))
  }

  final class Backdrop: NSVisualEffectView {
    private var current: Mask?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    fileprivate func apply(_ mask: Mask) {
      guard mask != current else { return }
      // Never show an unmasked rectangular backdrop, even during an interrupted fold.
      guard let image = mask.image() else {
        isHidden = true
        current = nil
        return
      }
      maskImage = image
      current = mask
      isHidden = false
    }
  }

  /// Keep the curved ends at native resolution. Stretch only straight segments so a length change
  /// or a full-window spring never requires rasterizing a window-sized image on every display tick.
  fileprivate struct Mask: Equatable {
    let outline: DynamicIslandShape
    let scale: CGFloat
    let size: CGSize
    let cap: CGFloat
    let topAlpha: CGFloat
    let bottomAlpha: CGFloat

    init(pose: IslandPose, scale: CGFloat, reduceTransparency: Bool) {
      outline = pose.outline
      self.scale = max(2, scale)
      let size = pose.footprint.size
      // Continuous rounded rectangles can extend beyond their nominal corner radius.
      cap = ceil(outline.shoulder + 1.6 * outline.radius) + 1
      let limit = 2 * cap + 1
      self.size = CGSize(width: min(size.width, limit), height: min(size.height, limit))

      // Keep behind-window HUD frost clearly visible without turning milky: ease out of the menu
      // bar along the top seam, gather more blur toward the exposed lower curve, and reserve
      // full-strength material for chat and preview content.
      let full: CGFloat = reduceTransparency ? 1 : max(pose.panel, pose.preview)
      let bar = min(1 - full, pose.borrowed)
      let base = full + (1 - full - bar) * 0.72
      topAlpha = base + bar * 0.46
      bottomAlpha = base + bar * 0.64
    }

    func image() -> NSImage? {
      let width = Int(ceil(size.width * scale))
      let height = Int(ceil(size.height * scale))
      guard width > 0, height > 0,
        let context = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return nil }
      // The path uses SwiftUI's top-left origin.
      context.translateBy(x: 0, y: CGFloat(height))
      context.scaleBy(x: CGFloat(width) / size.width, y: -CGFloat(height) / size.height)
      context.addPath(outline.path(in: CGRect(origin: .zero, size: size)).cgPath)
      if topAlpha != bottomAlpha,
        let gradient = CGGradient(
          colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: [0, topAlpha, 0, bottomAlpha],
          locations: [0, 1], count: 2)
      {
        context.clip()
        context.drawLinearGradient(gradient, start: .zero, end: .init(x: 0, y: size.height), options: [])
      } else {
        context.setFillColor(CGColor(gray: 0, alpha: bottomAlpha))
        context.fillPath()
      }
      guard let bitmap = context.makeImage() else { return nil }
      let image = NSImage(cgImage: bitmap, size: size)
      let x = size.width > 2 * cap ? cap : 0
      let y = size.height > 2 * cap ? cap : 0
      image.capInsets = NSEdgeInsets(top: y, left: x, bottom: y, right: x)
      image.resizingMode = .stretch
      return image
    }
  }
}
