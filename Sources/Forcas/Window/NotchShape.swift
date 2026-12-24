import ForcasChatUI
import ForcasCore
import SwiftUI

extension RectangleCornerRadii {
  static func all(_ radius: CGFloat) -> Self {
    .init(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius)
  }

  /// The side on the edge of the display has no corners of its own.
  static func flat(_ edge: DockEdge, radius: CGFloat) -> Self {
    .init(
      topLeading: edge == .top || edge == .left ? 0 : radius,
      bottomLeading: edge == .bottom || edge == .left ? 0 : radius,
      bottomTrailing: edge == .bottom || edge == .right ? 0 : radius,
      topTrailing: edge == .top || edge == .right ? 0 : radius)
  }

  func interpolated(to next: Self, progress: CGFloat) -> Self {
    func mix(_ corner: KeyPath<Self, CGFloat>) -> CGFloat {
      self[keyPath: corner] + (next[keyPath: corner] - self[keyPath: corner]) * progress
    }
    return .init(
      topLeading: mix(\.topLeading), bottomLeading: mix(\.bottomLeading),
      bottomTrailing: mix(\.bottomTrailing), topTrailing: mix(\.topTrailing))
  }

  /// Two corners share a side, so together they can't be longer than it.
  func fitted(to size: CGSize) -> Self {
    let pairs = [
      (topLeading + topTrailing, size.width), (bottomLeading + bottomTrailing, size.width),
      (topLeading + bottomLeading, size.height), (topTrailing + bottomTrailing, size.height)
    ]
    let scale = pairs.reduce(CGFloat(1)) { least, pair in
      pair.0 > 0 ? min(least, max(0, pair.1) / pair.0) : least
    }
    return .init(
      topLeading: topLeading * scale, bottomLeading: bottomLeading * scale,
      bottomTrailing: bottomTrailing * scale, topTrailing: topTrailing * scale)
  }
}

extension DockEdge {
  var side: Edge.Set {
    switch self {
    case .top: .top
    case .bottom: .bottom
    case .left: .leading
    case .right: .trailing
    }
  }

  var alignment: Alignment {
    switch self {
    case .top: .top
    case .bottom: .bottom
    case .left: .leading
    case .right: .trailing
    }
  }

  var title: String {
    switch self {
    case .top: "Top"
    case .bottom: "Bottom"
    case .left: "Left"
    case .right: "Right"
    }
  }
}

/// The material, its exposed rim, the landing slot and hit testing share this outline.
/// The input rectangle includes both shoulders. The content keeps its original size between them.
struct DynamicIslandShape: Shape, Equatable {
  var corners: RectangleCornerRadii
  var edge: DockEdge?
  var shoulder: CGFloat = 0

  static func attached(to host: DockHost, radius: CGFloat) -> Self {
    Self(
      corners: .flat(host.edge, radius: radius), edge: host.edge,
      shoulder: host == .hardware ? 4 : DockMetrics.shoulder)
  }

  func footprint(around body: CGRect) -> CGRect {
    edge?.isVertical == true
      ? body.insetBy(dx: 0, dy: -shoulder) : body.insetBy(dx: -shoulder, dy: 0)
  }

  func interpolated(to next: Self, progress: CGFloat) -> Self {
    if edge == next.edge {
      return Self(
        corners: corners.interpolated(to: next.corners, progress: progress), edge: edge,
        shoulder: shoulder + (next.shoulder - shoulder) * progress)
    }
    // A concave corner passes through a flat join before it can round in the opposite direction.
    let leave: CGFloat = edge == nil ? 0 : 0.2
    let arrive: CGFloat = next.edge == nil ? 1 : 0.8
    if progress < leave {
      return Self(corners: corners, edge: edge, shoulder: shoulder * (1 - progress / leave))
    }
    if progress > arrive {
      return Self(
        corners: next.corners, edge: next.edge, shoulder: next.shoulder * (progress - arrive) / (1 - arrive))
    }
    let amount = (progress - leave) / (arrive - leave)
    return Self(corners: corners.interpolated(to: next.corners, progress: amount))
  }

  var radius: CGFloat {
    max(corners.topLeading, corners.topTrailing, corners.bottomLeading, corners.bottomTrailing)
  }

  func path(in rect: CGRect) -> Path {
    var path = exposed(in: rect)
    if edge != nil { path.closeSubpath() }
    return path
  }

  /// Trace from one shoulder tip to the other, leaving the seam with the host unstroked.
  func exposed(in rect: CGRect) -> Path {
    guard let edge else {
      return Path(roundedRect: rect, cornerRadii: corners.fitted(to: rect.size), style: .continuous)
    }
    let length = edge.isVertical ? rect.height : rect.width
    let depth = edge.isVertical ? rect.width : rect.height
    let s = min(shoulder, length / 2, depth)
    let r = min(radius, length / 2 - s, depth - s)
    // In local coordinates x runs along the edge and y points into the display.
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      switch edge {
      case .top: .init(x: rect.minX + x, y: rect.minY + y)
      case .bottom: .init(x: rect.minX + x, y: rect.maxY - y)
      case .left: .init(x: rect.minX + y, y: rect.minY + x)
      case .right: .init(x: rect.maxX - y, y: rect.minY + x)
      }
    }
    // Slightly longer tangents than a quarter circle ease both curves into the straight sides.
    let ear = s * 0.62
    let arc = r * 0.62
    var path = Path()
    path.move(to: point(0, 0))
    path.addCurve(to: point(s, s), control1: point(ear, 0), control2: point(s, s - ear))
    path.addLine(to: point(s, depth - r))
    path.addCurve(
      to: point(s + r, depth), control1: point(s, depth - r + arc), control2: point(s + r - arc, depth))
    path.addLine(to: point(length - s - r, depth))
    path.addCurve(
      to: point(length - s, depth - r), control1: point(length - s - r + arc, depth),
      control2: point(length - s, depth - r + arc))
    path.addLine(to: point(length - s, s))
    path.addCurve(
      to: point(length, 0), control1: point(length - s, s - ear), control2: point(length - ear, 0))
    return path
  }
}

/// Where letting go puts the notch.
// elyx: blocks/notch-dock.elyx#landingSlot
struct LandingSlot: View {
  let outline: DynamicIslandShape
  @Environment(\.glassPalette) private var glass

  var body: some View {
    outline.fill(glass.groupInset)
      .overlay {
        GeometryReader { proxy in
          outline.exposed(in: CGRect(origin: .zero, size: proxy.size))
            .stroke(glass.borderDropSlot, style: .init(lineWidth: 1, dash: [4, 3]))
        }
      }
      .allowsHitTesting(false).accessibilityHidden(true)
  }
}
