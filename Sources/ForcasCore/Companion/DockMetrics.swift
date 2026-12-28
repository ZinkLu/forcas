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
  /// Each concave shoulder extends this far beyond the content along the attached edge.
  public static let shoulder: CGFloat = 8
  public static let panelSize = CGSize(width: 420, height: 400)
  public static let panelMinimum = CGSize(
    width: CompanionColumnSizing.rail + CompanionColumnSizing.centerMin, height: 360)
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
  /// A shared, pixel-aligned seam for the resting notch, drag target and unfolded panel.
  public var menuBarDockTop: CGFloat { display.pixel(display.visible.maxY) }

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
        anchorTop = frame.maxY
      }
      return anchorTop - half - center.y
    case .bottom:
      return center.y - frame.minY - half
    case .left:
      return center.x - frame.minX - half
    case .right:
      return frame.maxX - half - center.x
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
    let length = length + 2 * Self.shoulder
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
    return !isShared(edge, along: along)
  }

  /// Only the segment opposite another display is a crossing.
  func isShared(_ edge: DockEdge, along: CGFloat) -> Bool {
    let beyond: CGPoint
    switch edge {
    case .top: beyond = .init(x: along, y: frame.maxY + 1)
    case .bottom: beyond = .init(x: along, y: frame.minY - 1)
    case .left: beyond = .init(x: frame.minX - 1, y: along)
    case .right: beyond = .init(x: frame.maxX + 1, y: along)
    }
    return others.contains { $0.contains(beyond) }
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

  /// The flat side always meets the host. Only the menu bar moves that seam into the display.
  func attach(_ size: CGSize, on host: DockHost, middle: CGFloat) -> CGRect {
    let x = display.pixel(middle - size.width / 2)
    let y = display.pixel(middle - size.height / 2)
    switch host {
    case .hardware, .glass(.top):
      return CGRect(x: x, y: frame.maxY - size.height, width: size.width, height: size.height)
    case .menuBar:
      return CGRect(x: x, y: menuBarDockTop - size.height, width: size.width, height: size.height)
    case .glass(.bottom):
      return CGRect(x: x, y: frame.minY, width: size.width, height: size.height)
    case .glass(.left):
      return CGRect(x: frame.minX, y: y, width: size.width, height: size.height)
    case .glass(.right):
      return CGRect(x: frame.maxX - size.width, y: y, width: size.width, height: size.height)
    }
  }

  // MARK: - The small panel

  /// Do not move the seam when a widening panel reaches the camera with the menu bar hidden.
  private var panelRoom: CGRect {
    var room = display.visible
    room.size.height = min(menuBarDockTop, display.notch?.minY ?? frame.maxY) - room.minY
    return room
  }

  /// The saved size is in points, before fitting it to this display. Leave room for both shoulders.
  public func panel(from notch: CGRect, on host: DockHost, preferred: CGSize = panelSize) -> CGRect {
    let room = panelRoom
    func length(_ wanted: CGFloat, minimum: CGFloat, available: CGFloat) -> CGFloat {
      let limit = max(1, available - 2 * Self.shoulder)
      return min(limit, display.pixel(max(minimum, wanted)))
    }
    func centered(_ middle: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
      display.pixel(max(low + Self.shoulder, min(middle - length / 2, high - Self.shoulder - length)))
    }
    let width = length(preferred.width, minimum: Self.panelMinimum.width, available: room.width)
    let anchorX = host == .hardware ? (display.notch?.midX ?? notch.midX) : notch.midX
    var x = centered(anchorX, width, room.minX, room.maxX)
    if host.edge == .left { x = room.minX }
    if host.edge == .right { x = room.maxX - width }
    let height = length(preferred.height, minimum: Self.panelMinimum.height, available: room.height)
    let y: CGFloat
    switch host.edge {
    case .top: y = room.maxY - height
    case .bottom: y = room.minY
    case .left, .right: y = centered(notch.midY, height, room.minY, room.maxY)
    }
    return CGRect(x: x, y: y, width: width, height: height)
  }

  /// Perpendicular to the seam only the free edge moves. Along it both sides move about the original
  /// notch until one reaches the screen margin. From there the other side tracks the pointer alone.
  public func resizedPanel(
    _ initial: CGRect, from notch: CGRect, on host: DockHost, grip: WindowGrip, by delta: CGVector
  ) -> CGRect {
    func stretched(_ length: CGFloat, by change: CGFloat, oppositeRoom: CGFloat) -> CGFloat {
      let room = max(0, oppositeRoom - Self.shoulder)
      let reach = max(length / 2, length - room) + change
      return reach + min(reach, room)
    }
    let room = panelRoom
    var size = initial.size
    if let x = grip.x {
      let change = x == .high ? delta.dx : -delta.dx
      if host.edge.isVertical {
        size.width += change
      } else {
        let center = host == .hardware ? (display.notch?.midX ?? notch.midX) : notch.midX
        size.width = stretched(
          size.width, by: change, oppositeRoom: x == .high ? center - room.minX : room.maxX - center)
      }
    }
    if let y = grip.y {
      let change = y == .high ? delta.dy : -delta.dy
      if host.edge.isVertical {
        size.height = stretched(
          size.height, by: change, oppositeRoom: y == .high ? notch.midY - room.minY : room.maxY - notch.midY)
      } else {
        size.height += change
      }
    }
    return panel(from: notch, on: host, preferred: size)
  }
}
