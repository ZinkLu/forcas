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
  /// Keep the top edge flush. A physical camera occupies the center of the menu bar,
  /// so use the nearest free segment instead of widening the lens around the housing.
  public func indicator(idle: Bool, quota: Bool, needsYou: Bool = false, unread: Int = 0) -> CGRect {
    let width: CGFloat = needsYou ? 120 : quota ? 144 : unread > 99 ? 128 : unread > 0 ? 112 : idle ? 72 : 104
    let height: CGFloat = width == 72 ? 24 : 28
    var x = frame.midX - width / 2
    var top = frame.maxY
    if let notch, x < notch.maxX, x + width > notch.minX {
      if notch.maxX + 4 + width <= frame.maxX {
        x = notch.maxX + 4
      } else if notch.minX - 4 - width >= frame.minX {
        x = notch.minX - 4 - width
      } else {
        top = notch.minY
      }
    }
    return constrained(CGRect(x: x, y: top - height, width: width, height: height), in: frame)
  }

  public func stickyChat(below island: CGRect) -> CGRect {
    var chat = constrained(
      CGRect(x: island.midX - 192, y: island.minY - 4 - 336, width: 384, height: 336), in: frame)
    if let notch, chat.intersects(notch) { chat.origin.y = notch.minY - chat.height }
    return chat
  }
}
