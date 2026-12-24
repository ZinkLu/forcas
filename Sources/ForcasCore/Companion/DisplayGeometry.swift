import CoreGraphics
import Foundation

/// All coordinates use AppKit's global, bottom-left origin. A secondary display can have negative origins.
public struct DisplayGeometry: Equatable, Sendable {
  /// Stays the same after a restart and after the display was unplugged.
  public let id: String
  public let frame: CGRect
  public let visible: CGRect
  public let scale: CGFloat
  /// The camera housing.
  public let notch: CGRect?
  /// The room windows leave for the menu bar. Beside a housing it stays when the menu bar hides.
  public var barHeight: CGFloat { max(0, frame.maxY - visible.maxY) }

  public init(
    id: String = "", frame: CGRect, visible: CGRect, scale: CGFloat, safeTop: CGFloat = 0,
    leftArea: CGRect? = nil, rightArea: CGRect? = nil
  ) {
    self.id = id
    self.frame = frame
    self.visible = visible
    self.scale = max(1, scale)
    if safeTop > 0, let leftArea, let rightArea, rightArea.minX > leftArea.maxX,
      leftArea.maxX > frame.minX, rightArea.minX < frame.maxX
    {
      // macOS 27 reports 33.5. Half a point of light would show above the island.
      let height = safeTop.rounded(.up)
      notch = CGRect(
        x: leftArea.maxX, y: frame.maxY - height, width: rightArea.minX - leftArea.maxX, height: height)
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
  /// - Parameters:
  ///   - chosen: The size that the person pulled the window to.
  ///   - anchor: The middle of the top edge. The window goes to the middle of the display without it.
  public func companion(
    minimal: Bool, files: Bool, enlarged: Bool = false, chosen: CGSize? = nil, anchor: CGPoint? = nil,
    sidebar: CGFloat = CompanionColumnSizing.sidebarDefault,
    drawer: CGFloat = CompanionColumnSizing.drawerDefault
  ) -> CGRect {
    // An enlarged or a chosen size stays. The sidebar and the file drawer take their room from the chat.
    let size: CGSize
    if enlarged {
      size = CGSize(width: min(1120, visible.width - 48), height: min(760, visible.height - 48))
    } else if let chosen {
      let least = WindowPlace.smallest(minimal: minimal, files: files, sidebar: sidebar, drawer: drawer)
      size = CGSize(width: max(least.width, chosen.width), height: max(least.height, chosen.height))
    } else {
      size = CGSize(width: (minimal ? 720 : 864) + (files ? 216 : 0), height: 632)
    }
    let top = anchor ?? CGPoint(x: visible.midX, y: visible.midY + size.height / 2)
    return constrained(
      CGRect(x: top.x - size.width / 2, y: top.y - size.height, width: size.width, height: size.height))
  }
}

/// Where the window stands. The green button enlarges it in the middle of its display and brings it back
/// to where it was, unless the person moved it meanwhile.
public struct WindowPlace: Equatable, Sendable {
  public private(set) var isEnlarged = false
  /// The middle of the top edge. Nil stands for the middle of the display.
  public private(set) var anchor: CGPoint?
  private var earlier: CGPoint?
  /// Nil until the person pulls a side of the window.
  public private(set) var chosen: CGSize?
  /// The columns share this size. Otherwise the size follows the columns.
  public var hasOwnSize: Bool { isEnlarged || chosen != nil }

  public init() {}

  public func frame(
    minimal: Bool, files: Bool,
    sidebar: CGFloat = CompanionColumnSizing.sidebarDefault,
    drawer: CGFloat = CompanionColumnSizing.drawerDefault,
    on display: DisplayGeometry
  ) -> CGRect {
    display.companion(
      minimal: minimal, files: files, enlarged: isEnlarged, chosen: chosen, anchor: anchor,
      sidebar: sidebar, drawer: drawer)
  }

  /// The chat keeps 360 pt beside the sidebar and the drawer, and Quick Jump fits in as well.
  public static func smallest(
    minimal: Bool, files: Bool,
    sidebar: CGFloat = CompanionColumnSizing.sidebarDefault,
    drawer: CGFloat = CompanionColumnSizing.drawerDefault
  ) -> CGSize {
    let minLeading =
      minimal
      ? CompanionColumnSizing.rail
      : min(CompanionColumnSizing.clampSidebar(sidebar), CompanionColumnSizing.sidebarDefault)
    let minDrawer =
      files
      ? min(CompanionColumnSizing.clampDrawer(drawer), CompanionColumnSizing.drawerDefault)
      : 0
    return CGSize(
      width: max(560, minLeading + CompanionColumnSizing.centerMin + minDrawer), height: 480)
  }

  /// A side or a corner was pulled. The green button enlarges the window again from here.
  public mutating func resize(to frame: CGRect) {
    isEnlarged = false
    chosen = frame.size
    drop(at: Self.top(of: frame))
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

  /// Dragged out of the notch, it opens at its standard size, or at the one that the person chose.
  public mutating func open(at point: CGPoint) {
    isEnlarged = false
    drop(at: point)
  }

  public mutating func changeDisplay() {
    anchor = nil
    earlier = nil
  }

  public static func top(of frame: CGRect) -> CGPoint { CGPoint(x: frame.midX, y: frame.maxY) }

  #if DEBUG
    public mutating func restoreDevFrame(_ frame: CGRect, isEnlarged: Bool, hasCustomSize: Bool) {
      self.isEnlarged = isEnlarged
      chosen = hasCustomSize && !isEnlarged ? frame.size : nil
      anchor = isEnlarged ? nil : Self.top(of: frame)
      earlier = nil
    }
  #endif
}
