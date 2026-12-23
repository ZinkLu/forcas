import CoreGraphics
import Foundation

/// How much room the notch's content takes. It is worked out from counts, not measured, so the window has
/// its size before anything is drawn.
public struct NotchExtent: Equatable, Sendable {
  public let avatars: Int
  public let workers: Int
  public let rings: Int
  public let page: SlotPage?

  public init(avatars: Int, workers: Int = 0, rings: Int = 0, page: SlotPage? = nil) {
    self.avatars = avatars
    self.workers = workers
    self.rings = rings
    self.page = page
  }

  public init(_ content: NotchContent) {
    self.init(
      avatars: content.avatars.count, workers: content.workers, rings: content.rings.count,
      page: content.page)
  }

  /// 16 pt each, and every next one goes 12 further.
  public var avatarLength: CGFloat { 16 + 12 * CGFloat(max(0, avatars - 1)) }

  public static func workerLabel(_ count: Int) -> String { count > 99 ? "99+" : String(count) }

  public func slotLength(isVertical: Bool) -> CGFloat {
    switch page {
    case .workers:
      // Beside the 12 pt icon and its gap stand one to three characters. In a column they are below it.
      if isVertical { return 23 }
      return workers > 99 ? 36 : workers > 9 ? 30 : 23
    case .usage: return 16 * CGFloat(rings) + 4 * CGFloat(max(0, rings - 1))
    case nil: return 0
    }
  }

  /// The avatars, the hairline with its room, and the slot.
  public func length(isVertical: Bool) -> CGFloat {
    let slot = slotLength(isVertical: isVertical)
    return avatarLength + (slot > 0 ? 17 + slot : 0)
  }
}

/// Sizes and places of the notch and the small panel on one display. The coordinates are AppKit's.
public struct DockMetrics: Equatable, Sendable {
  public static let thickness: CGFloat = 28
  /// Breathing space below the macOS Menu Bar so the floating Liquid Glass pill hugs its track cleanly
  /// without overlapping Menu Bar icons or clipping its specular rim.
  public static let menuBarGap: CGFloat = 4
  /// Inset from a bare screen edge so floating Liquid Glass capsules keep their full continuous outline.
  public static let edgeInset: CGFloat = 4
  /// How far the legacy menu bar chin reached below it. Kept for API compatibility.
  public static let chin: CGFloat = 4
  /// Beside the chin. Kept for API compatibility.
  public static let shoulder: CGFloat = 12
  public static let panelSize = CGSize(width: 420, height: 400)
  /// Hot corners, the Apple menu and the corners of windows stay free.
  static let corner: CGFloat = 48
  static let gap: CGFloat = 16
  static let wings: [CGFloat] = [36, 44, 64, 96]

  public let display: DisplayGeometry
  public let bar: MenuBarState
  /// The frames of the other displays.
  let others: [CGRect]

  public init(_ display: DisplayGeometry, bar: MenuBarState, others: [CGRect] = []) {
    self.display = display
    self.bar = bar
    self.others = others.filter { $0 != display.frame }
  }

  private var frame: CGRect { display.frame }
  /// Whether this display currently presents a visible macOS Menu Bar.
  public var hasMenuBar: Bool { bar != .hidden && display.barHeight > 0 }
  /// The upper Y coordinate where a Menu Bar-docked capsule and its StickyChat panel anchor.
  /// Derived directly from `screen.frame.maxY - screen.visibleFrame.maxY` (`display.barHeight`).
  public var menuBarDockTop: CGFloat {
    display.pixel(frame.maxY - display.barHeight - Self.menuBarGap)
  }

  /// Distance away from the resting track on `edge`. On `.top`, uses the real Menu Bar track when a
  /// Menu Bar is shown, while preserving exact hardware-notch detach when starting from `.hardware`.
  func lift(_ edge: DockEdge, center: CGPoint, half: CGFloat, fromHardware: Bool = false) -> CGFloat {
    switch edge {
    case .top:
      let anchorTop: CGFloat
      if fromHardware, meansHousing(center.x), display.notch != nil {
        anchorTop = frame.maxY
      } else if hasMenuBar {
        anchorTop = menuBarDockTop
      } else {
        anchorTop = frame.maxY - Self.edgeInset
      }
      return anchorTop - half - center.y
    case .bottom:
      return center.y - (frame.minY + Self.edgeInset) - half
    case .left:
      return center.x - (frame.minX + Self.edgeInset) - half
    case .right:
      return (frame.maxX - Self.edgeInset) - half - center.x
    }
  }

  // MARK: - Size

  /// Across is how far the notch reaches into the display.
  public func size(_ extent: NotchExtent, on host: DockHost) -> CGSize {
    let isVertical = host.edge.isVertical
    let own = ((extent.length(isVertical: isVertical) + 24) / 8).rounded(.up) * 8
    switch host {
    case .hardware:
      guard let notch = display.notch else { return CGSize(width: own, height: Self.thickness) }
      return CGSize(width: notch.width + 2 * Self.wing(extent), height: notch.height)
    case .menuBar:
      return CGSize(width: own, height: Self.thickness)
    case .glass:
      return isVertical
        ? CGSize(width: Self.thickness, height: own) : CGSize(width: own, height: Self.thickness)
    }
  }

  /// Both wings are equal, or the camera would not be in the middle.
  static func wing(_ extent: NotchExtent) -> CGFloat {
    let widest = max(extent.avatarLength, extent.slotLength(isVertical: false)) + 20
    return wings.first { $0 >= widest } ?? widest
  }

  // MARK: - Places along an edge

  /// The side of the display with the Dock. The system tells only how far windows keep away from it. A
  /// hidden Dock can still take a few points, so a small inset means nothing.
  public var dockEdge: DockEdge? {
    let visible = display.visible
    if visible.minY - frame.minY > 8 { return .bottom }
    if visible.minX - frame.minX > 8 { return .left }
    if frame.maxX - visible.maxX > 8 { return .right }
    return nil
  }

  /// A part of an edge, along it.
  struct Span: Equatable {
    let low: CGFloat
    let high: CGFloat
    var length: CGFloat { high - low }
  }

  func bounds(_ edge: DockEdge) -> Span {
    edge.isVertical ? Span(low: frame.minY, high: frame.maxY) : Span(low: frame.minX, high: frame.maxX)
  }

  /// Where the pointer means the housing and not the menu bar beside it.
  public func meansHousing(_ x: CGFloat) -> Bool {
    display.notch.map { abs(x - $0.midX) <= $0.width / 2 + 64 } ?? false
  }

  /// The parts of an edge where the whole notch may stand.
  func spans(_ edge: DockEdge) -> [Span] {
    let all = bounds(edge)
    let low = all.low + Self.corner
    let high = all.high - Self.corner
    var parts = [Span(low: low, high: high)]
    if edge == dockEdge {
      let quarter = all.length / 4
      parts = [
        Span(low: low, high: all.low + quarter - Self.gap),
        Span(low: all.high - quarter + Self.gap, high: high)
      ]
    } else if edge == .top, let notch = display.notch {
      let reach = notch.width / 2 + 64 + Self.gap
      parts = [Span(low: low, high: notch.midX - reach), Span(low: notch.midX + reach, high: high)]
    }
    return parts.filter { $0.length > 0 }
  }

  /// The nearest middle that keeps a notch of this length inside the allowed parts.
  func settle(_ middle: CGFloat, length: CGFloat, on edge: DockEdge) -> CGFloat {
    let half = length / 2
    let places = spans(edge).filter { $0.length >= length }
      .map { min($0.high - half, max($0.low + half, middle)) }
    if let nearest = places.min(by: { abs($0 - middle) < abs($1 - middle) }) { return nearest }
    // Too small a display for all the rules. Staying on it is the last one.
    let all = bounds(edge)
    guard length < all.length else { return (all.low + all.high) / 2 }
    return min(all.high - half, max(all.low + half, middle))
  }

  /// Whether an edge takes the notch at this point. The Dock keeps the middle of its edge, and where two
  /// displays meet the pointer has to get through. A menu bar takes it also below another display.
  func accepts(_ edge: DockEdge, at point: CGPoint) -> Bool {
    let all = bounds(edge)
    let along = min(all.high - 1, max(all.low + 1, edge.isVertical ? point.y : point.x))
    if edge == dockEdge {
      let quarter = all.length / 4
      if along > all.low + quarter, along < all.high - quarter { return false }
    }
    if edge == .top, display.barHeight > 0 { return true }
    let beyond: CGPoint
    switch edge {
    case .top: beyond = .init(x: along, y: frame.maxY + 1)
    case .bottom: beyond = .init(x: along, y: frame.minY - 1)
    case .left: beyond = .init(x: frame.minX - 1, y: along)
    case .right: beyond = .init(x: frame.maxX + 1, y: along)
    }
    return !others.contains { $0.contains(beyond) }
  }

  // MARK: - The resting notch

  func middle(of placement: DockPlacement) -> CGFloat {
    let all = bounds(placement.edge)
    let way = all.length * CGFloat(placement.position)
    return placement.edge.isVertical ? all.high - way : all.low + way
  }

  public func placement(_ edge: DockEdge, middle: CGFloat, onHousing: Bool = false) -> DockPlacement {
    let all = bounds(edge)
    let ratio = (middle - all.low) / max(1, all.length)
    return .init(
      edge: edge, position: Double(edge.isVertical ? 1 - ratio : ratio), display: display.id,
      onHousing: onHousing && display.notch != nil)
  }

  /// - Parameter lead: Where the end with the Bots stays while the other end moves. Nil puts the middle of
  ///   the notch at the placement.
  public func rest(_ extent: NotchExtent, at placement: DockPlacement, lead: CGFloat? = nil) -> CGRect {
    let host = placement.host(on: display, bar: bar)
    let size = self.size(extent, on: host)
    if host == .hardware, let notch = display.notch {
      return CGRect(
        x: notch.midX - size.width / 2, y: notch.minY, width: size.width, height: size.height)
    }
    let isVertical = placement.edge.isVertical
    let length = isVertical ? size.height : size.width
    let wanted = lead.map { isVertical ? $0 - length / 2 : $0 + length / 2 } ?? middle(of: placement)
    return attach(size, on: host, middle: settle(wanted, length: length, on: placement.edge))
  }

  /// The end with the Bots: the left one of a row, the upper one of a column.
  public static func lead(of rect: CGRect, on edge: DockEdge) -> CGFloat {
    edge.isVertical ? rect.maxY : rect.minX
  }

  /// Anchors the capsule to its host track: hardware bezel flush at top, Menu Bar capsule tucked cleanly
  /// beneath the real Menu Bar bottom (`visibleFrame.maxY`), or floating 4 pt inside a bare screen edge.
  func attach(_ size: CGSize, on host: DockHost, middle: CGFloat) -> CGRect {
    let x = display.pixel(middle - size.width / 2)
    let y = display.pixel(middle - size.height / 2)
    switch host {
    case .hardware:
      return CGRect(x: x, y: frame.maxY - size.height, width: size.width, height: size.height)
    case .menuBar:
      return CGRect(x: x, y: menuBarDockTop - size.height, width: size.width, height: size.height)
    case .glass(.top):
      return CGRect(
        x: x, y: frame.maxY - Self.edgeInset - size.height, width: size.width, height: size.height)
    case .glass(.bottom):
      return CGRect(x: x, y: frame.minY + Self.edgeInset, width: size.width, height: size.height)
    case .glass(.left):
      return CGRect(x: frame.minX + Self.edgeInset, y: y, width: size.width, height: size.height)
    case .glass(.right):
      return CGRect(
        x: frame.maxX - Self.edgeInset - size.width, y: y, width: size.width, height: size.height)
    }
  }

  // MARK: - The small panel

  /// The panel grows out of the notch: aligned to the same host track and centered on it. On a Menu Bar
  /// it unfolds straight down from `menuBarDockTop` with zero vertical jump; on a hardware notch it fuses
  /// with the physical camera housing.
  public func panel(from notch: CGRect, on host: DockHost) -> CGRect {
    if host == .hardware, let housing = display.notch {
      let width = min(frame.width, max(Self.panelSize.width, housing.width + 2 * 96))
      let height = min(Self.panelSize.height, frame.height - Self.gap)
      return CGRect(x: housing.midX - width / 2, y: frame.maxY - height, width: width, height: height)
    }
    func inside(_ start: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
      display.pixel(max(low + 8, min(start, high - 8 - length)))
    }
    let width = min(Self.panelSize.width, frame.width - Self.gap)
    let x = inside(notch.midX - width / 2, width, frame.minX, frame.maxX)
    // Without a menu bar only the camera can be in the way of the header.
    let isUnderCamera = display.notch.map { x < $0.maxX && $0.minX < x + width } ?? false
    let ceiling =
      hasMenuBar || isUnderCamera ? menuBarDockTop : frame.maxY - Self.edgeInset
    let floorY = frame.minY + Self.edgeInset
    let room = ceiling - floorY
    let size = CGSize(width: width, height: min(Self.panelSize.height, max(200, room - Self.gap)))
    let y = inside(notch.midY - size.height / 2, size.height, floorY, ceiling)
    switch host {
    case .hardware, .menuBar, .glass(.top):
      return CGRect(x: x, y: ceiling - size.height, width: size.width, height: size.height)
    case .glass(.bottom):
      return CGRect(x: x, y: floorY, width: size.width, height: size.height)
    case .glass(.left):
      return CGRect(x: frame.minX + Self.edgeInset, y: y, width: size.width, height: size.height)
    case .glass(.right):
      return CGRect(x: frame.maxX - Self.edgeInset - size.width, y: y, width: size.width, height: size.height)
    }
  }
}
