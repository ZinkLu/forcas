import CoreGraphics
import Foundation

/// What a notch looks like while a person drags it. Letting go always does what is drawn.
public enum DragStage: Equatable, Sendable {
  /// Still on an edge, and pulled thicker.
  case attached(DockEdge)
  /// Off the edges. A dashed slot shows where it would land.
  case capsule(landing: DockEdge)
  /// Far enough from every edge to become the window.
  case preview

  public var edge: DockEdge? {
    switch self {
    case .attached(let edge), .capsule(let edge): edge
    case .preview: nil
    }
  }
}

/// Every threshold is a lift: how far the middle of the notch is from its place on an edge, measured
/// straight away from that edge. Leaving and coming back use different numbers, so no shape flickers.
public enum DockEngine {
  public static let detach: CGFloat = 32
  public static let attach: CGFloat = 24
  public static let open: CGFloat = 84
  public static let close: CGFloat = 76

  /// - Parameter half: Half the thickness of the notch at rest on that edge.
  public static func lift(_ edge: DockEdge, _ center: CGPoint, in frame: CGRect, half: CGFloat) -> CGFloat {
    switch edge {
    case .top: frame.maxY - half - center.y
    case .bottom: center.y - frame.minY - half
    case .left: center.x - frame.minX - half
    case .right: frame.maxX - half - center.x
    }
  }

  /// - Parameter lifts: Only the edges that take a notch right now.
  public static func advance(_ stage: DragStage, lifts: [DockEdge: CGFloat]) -> DragStage {
    if case .attached(let edge) = stage, let lift = lifts[edge], lift < detach { return stage }
    guard let (edge, lift) = nearest(lifts, keeping: stage.edge) else { return .preview }
    if lift <= attach { return .attached(edge) }
    if stage == .preview { return lift < close ? .capsule(landing: edge) : .preview }
    return lift > open ? .preview : .capsule(landing: edge)
  }

  /// In a corner the other edge has to be 16 pt nearer before it takes over.
  static func nearest(_ lifts: [DockEdge: CGFloat], keeping current: DockEdge?) -> (DockEdge, CGFloat)? {
    let ordered = DockEdge.allCases.compactMap { edge in lifts[edge].map { (edge, $0) } }
    guard let best = ordered.min(by: { $0.1 < $1.1 }) else { return nil }
    if let current, let own = lifts[current], own - best.1 < 16 { return (current, own) }
    return best
  }

  /// How far an edge draws the capsule ahead of the pointer.
  static func pull(_ lift: CGFloat) -> CGFloat {
    guard lift < 64, lift > 0 else { return 0 }
    let nearness = min(1, (64 - lift) / 40)
    return lift * 0.35 * nearness * nearness
  }
}

/// One drag of the notch, from the press to the release.
public struct DockDrag: Equatable, Sendable {
  public enum Release: Equatable, Sendable {
    case dock(DockPlacement)
    case openWindow
  }

  public struct Sample: Equatable, Sendable {
    public let stage: DragStage
    public let frame: CGRect
    /// What it rests on now. Nil while it is off the edges.
    public let host: DockHost?
    /// The dashed slot of a capsule.
    public let landing: CGRect?
    public let release: Release
  }

  public static let capsule = CGSize(width: 112, height: 36)
  static let largeCapsule = CGSize(width: 144, height: 48)
  public static let preview = CGSize(width: 336, height: 156)

  private let extent: NotchExtent
  private let origin: DockEdge
  private let originOnHousing: Bool
  /// Half the thickness the notch had when it was pressed.
  private let half: CGFloat
  private let home: CGRect
  private var grab: CGVector
  private var screen: CGRect
  /// The edge it just left does not pull it back until it has been 64 pt away.
  private var isFree = false
  public private(set) var stage: DragStage

  public init(
    _ rect: CGRect, at placement: DockPlacement, extent: NotchExtent, on metrics: DockMetrics,
    pressed: CGPoint
  ) {
    self.extent = extent
    origin = placement.edge
    originOnHousing = placement.host(on: metrics.display, bar: metrics.bar) == .hardware
    half = (origin.isVertical ? rect.width : rect.height) / 2
    home = metrics.display.frame
    screen = home
    grab = CGVector(dx: pressed.x - rect.midX, dy: pressed.y - rect.midY)
    stage = .attached(origin)
  }

  /// - Parameter isReduced: Reduce Motion. The notch still follows the hand, but nothing stretches.
  public mutating func move(to pointer: CGPoint, on metrics: DockMetrics, isReduced: Bool = false) -> Sample {
    let display = metrics.display
    if display.frame != screen {
      screen = display.frame
      isFree = true
      if let edge = stage.edge { leave(for: .capsule(landing: edge)) }
    }
    var center = self.center(pointer)
    let fromHardware = originOnHousing && !isFree && screen == home
    var lifts: [DockEdge: CGFloat] = [:]
    for edge in DockEdge.allCases where stage == .attached(edge) || metrics.accepts(edge, at: center) {
      let rest = edge == origin && screen == home ? half : DockMetrics.thickness / 2
      lifts[edge] = max(0, metrics.lift(edge, center: center, half: rest, fromHardware: fromHardware))
    }
    let next = DockEngine.advance(stage, lifts: lifts)
    if next != stage { leave(for: next) }
    center = self.center(pointer)
    if lifts[origin].map({ $0 > 64 }) ?? true { isFree = true }

    switch stage {
    case .attached(let edge):
      return attached(edge, center, lift: isReduced ? 0 : lifts[edge] ?? 0, on: metrics)
    case .capsule(let edge):
      return capsule(edge, center, lift: lifts[edge] ?? 0, on: metrics, isReduced: isReduced)
    case .preview:
      let size = Self.preview
      let frame = CGRect(
        x: pointer.x - size.width / 2, y: pointer.y + 6 - size.height, width: size.width,
        height: size.height)
      return Sample(
        stage: stage, frame: display.constrained(frame, in: display.frame.insetBy(dx: 8, dy: 8)), host: nil,
        landing: nil, release: .openWindow)
    }
  }

  private func center(_ pointer: CGPoint) -> CGPoint {
    CGPoint(x: pointer.x - grab.dx, y: pointer.y - grab.dy)
  }

  /// A long notch that was held at one end turns into a short capsule. The pointer has to stay on it.
  private mutating func leave(for next: DragStage) {
    if case .attached = stage {
      if origin.isVertical {
        grab.dy = min(10, max(-10, grab.dy))
      } else {
        grab.dx = min(44, max(-44, grab.dx))
      }
    }
    stage = next
  }

  private func landing(_ edge: DockEdge, _ center: CGPoint, on metrics: DockMetrics) -> DockPlacement {
    let onHousing = edge == .top && metrics.meansHousing(center.x)
    let wanted = metrics.placement(
      edge, middle: edge.isVertical ? center.y : center.x, onHousing: onHousing)
    guard !onHousing else { return .first(on: metrics.display) }
    // What is stored is where it really stands, not where the pointer was.
    let rect = metrics.rest(extent, at: wanted)
    return metrics.placement(edge, middle: edge.isVertical ? rect.midY : rect.midX)
  }

  private func attached(
    _ edge: DockEdge, _ center: CGPoint, lift: CGFloat, on metrics: DockMetrics
  ) -> Sample {
    let placement = landing(edge, center, on: metrics)
    let host = placement.host(on: metrics.display, bar: metrics.bar)
    let share = min(1, lift / DockEngine.detach)
    let stretch = share * share
    var size = metrics.size(extent, on: host)
    if edge.isVertical {
      size.width += 20 * stretch
      size.height += 8 * stretch
    } else {
      size.width += 8 * stretch
      size.height += 20 * stretch
    }
    let middle: CGFloat
    if host == .hardware, let housing = metrics.display.notch {
      middle = housing.midX
    } else {
      middle = metrics.settle(
        metrics.middle(of: placement), length: edge.isVertical ? size.height : size.width, on: edge)
    }
    return Sample(
      stage: stage, frame: metrics.attach(size, on: host, middle: middle), host: host, landing: nil,
      release: .dock(placement))
  }

  private func capsule(
    _ edge: DockEdge, _ center: CGPoint, lift: CGFloat, on metrics: DockMetrics, isReduced: Bool
  ) -> Sample {
    let small = Self.capsule
    let large = Self.largeCapsule
    let growth = isReduced ? 0 : min(1, max(0, (lift - 64) / 16))
    let size = CGSize(
      width: small.width + (large.width - small.width) * growth,
      height: small.height + (large.height - small.height) * growth)
    var middle = center
    if !isReduced, edge != origin || isFree {
      let pull = DockEngine.pull(lift)
      switch edge {
      case .top: middle.y += pull
      case .bottom: middle.y -= pull
      case .left: middle.x -= pull
      case .right: middle.x += pull
      }
    }
    let display = metrics.display
    let frame = display.constrained(
      CGRect(
        x: middle.x - size.width / 2, y: middle.y - size.height / 2, width: size.width, height: size.height),
      in: display.frame.insetBy(dx: 8, dy: 8))
    let placement = landing(edge, center, on: metrics)
    return Sample(
      stage: stage, frame: frame, host: nil, landing: metrics.rest(extent, at: placement),
      release: .dock(placement))
  }
}
