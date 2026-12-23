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
  /// - Parameter anchor: The middle of the top edge. The window goes to the middle of the display without it.
  public func companion(minimal: Bool, files: Bool, enlarged: Bool = false, anchor: CGPoint? = nil) -> CGRect
  {
    // An enlarged window has one size. The sidebar and the file drawer take their room from the chat.
    let size =
      enlarged
      ? CGSize(width: min(1120, visible.width - 48), height: min(760, visible.height - 48))
      : CGSize(width: (minimal ? 720 : 864) + (files ? 216 : 0), height: 632)
    let top = anchor ?? CGPoint(x: visible.midX, y: visible.midY + size.height / 2)
    return constrained(
      CGRect(x: top.x - size.width / 2, y: top.y - size.height, width: size.width, height: size.height))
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

/// Where the window stands. The green button enlarges it in the middle of its display and brings it back
/// to where it was, unless the person moved it meanwhile.
public struct WindowPlace: Equatable, Sendable {
  public private(set) var isEnlarged = false
  /// The middle of the top edge. Nil stands for the middle of the display.
  public private(set) var anchor: CGPoint?
  private var earlier: CGPoint?

  public init() {}

  public func frame(minimal: Bool, files: Bool, on display: DisplayGeometry) -> CGRect {
    display.companion(minimal: minimal, files: files, enlarged: isEnlarged, anchor: anchor)
  }

  public mutating func zoom(from frame: CGRect) {
    isEnlarged.toggle()
    if isEnlarged {
      earlier = Self.top(of: frame)
      anchor = nil
    } else {
      anchor = earlier ?? Self.top(of: frame)
      earlier = nil
    }
  }

  /// It keeps this place while it is folded or hidden.
  public mutating func keep(_ frame: CGRect) { anchor = Self.top(of: frame) }

  public mutating func drop(at point: CGPoint) {
    anchor = point
    earlier = nil
  }

  /// Dragged out of the notch, it always opens at its standard size.
  public mutating func open(at point: CGPoint) {
    isEnlarged = false
    drop(at: point)
  }

  public mutating func changeDisplay() {
    anchor = nil
    earlier = nil
  }

  private static func top(of frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.maxY) }
}
