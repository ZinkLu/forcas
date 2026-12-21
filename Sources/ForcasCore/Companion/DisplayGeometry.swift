import CoreGraphics
import Foundation

/// All coordinates use AppKit's global, bottom-left origin. A secondary display can have negative origins.
public struct DisplayGeometry: Equatable, Sendable {
  public let frame: CGRect
  public let visible: CGRect
  public let scale: CGFloat
  public let notch: CGRect?
  public init(
    frame: CGRect, visible: CGRect, scale: CGFloat, safeTop: CGFloat = 0,
    leftArea: CGRect? = nil, rightArea: CGRect? = nil
  ) {
    self.frame = frame
    self.visible = visible
    self.scale = max(1, scale)
    if safeTop > 0, let leftArea, let rightArea, rightArea.minX > leftArea.maxX,
      leftArea.maxX > frame.minX, rightArea.minX < frame.maxX
    {
      notch = CGRect(
        x: leftArea.maxX, y: frame.maxY - safeTop, width: rightArea.minX - leftArea.maxX,
        height: safeTop)
    } else {
      notch = nil
    }
  }
  public func pixel(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
  public func constrained(_ rect: CGRect, in bounds: CGRect? = nil) -> CGRect {
    let bounds = bounds ?? visible
    let size = CGSize(width: min(bounds.width, rect.width), height: min(bounds.height, rect.height))
    return CGRect(
      x: pixel(max(bounds.minX, min(rect.minX, bounds.maxX - size.width))),
      y: pixel(max(bounds.minY, min(rect.minY, bounds.maxY - size.height))), width: size.width,
      height: size.height)
  }
  public func companion(minimal: Bool, files: Bool, anchor: CGPoint? = nil) -> CGRect {
    let width: CGFloat = (minimal ? 720 : 864) + (files ? 216 : 0)
    let top = anchor ?? CGPoint(x: visible.midX, y: visible.midY + 316)
    return constrained(CGRect(x: top.x - width / 2, y: top.y - 632, width: width, height: 632))
  }
  public func indicator(idle: Bool, quota: Bool, floating: Bool = false, needsYou: Bool = false) -> CGRect {
    if let notch, !floating {
      let span: CGFloat = quota ? 352 : (idle ? 80 : 304)
      let width = notch.width + span
      let height = max(notch.height, idle && !quota ? 32 : 36)
      return constrained(
        CGRect(
          x: notch.midX - width / 2, y: frame.maxY - height, width: width,
          height: height), in: frame)
    }
    let width: CGFloat = quota ? 268 : (idle ? 65 : needsYou ? 225 : 228)
    let height: CGFloat = idle && !quota ? 28 : 36
    return constrained(
      CGRect(
        x: frame.midX - width / 2, y: visible.maxY - height - 4,
        width: width, height: height))
  }
}
