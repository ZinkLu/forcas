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

/// The one outline that the notch, the small panel and the window share.
struct DynamicIslandShape: Shape {
  var corners: RectangleCornerRadii
  /// At rest in a menu bar only the part below the bar has an outline.
  var isChin = false

  func path(in rect: CGRect) -> Path {
    if isChin { return MenuBarChin().path(in: rect) }
    return Path(roundedRect: rect, cornerRadii: corners.fitted(to: rect.size), style: .continuous)
  }
}

/// It runs into the lower edge of the menu bar with two arcs of 10 pt on each side.
// elyx: blocks/notch-dock.elyx#menuBarNotch
struct MenuBarChin: InsettableShape {
  private var amount: CGFloat = 0

  init() {}

  func inset(by amount: CGFloat) -> Self {
    var copy = self
    copy.amount += amount
    return copy
  }

  func path(in rect: CGRect) -> Path {
    let box = rect.insetBy(dx: amount, dy: amount)
    guard box.width >= 24, box.height > 0 else { return Path() }
    let width = box.width
    var path = Path()
    path.move(to: .zero)
    path.addArc(
      center: .init(x: 0, y: 10), radius: 10, startAngle: .degrees(-90), endAngle: .degrees(-53.13),
      clockwise: false)
    path.addArc(
      center: .init(x: 12, y: -6), radius: 10, startAngle: .degrees(126.87), endAngle: .degrees(90),
      clockwise: true)
    path.addLine(to: .init(x: width - 12, y: 4))
    path.addArc(
      center: .init(x: width - 12, y: -6), radius: 10, startAngle: .degrees(90), endAngle: .degrees(53.13),
      clockwise: true)
    path.addArc(
      center: .init(x: width, y: 10), radius: 10, startAngle: .degrees(-126.87), endAngle: .degrees(-90),
      clockwise: false)
    path.closeSubpath()
    return path.applying(
      CGAffineTransform(translationX: box.minX, y: box.minY).scaledBy(x: 1, y: box.height / 4))
  }
}

/// Beside the camera housing the black spreads along the edge of the display. It takes no clicks.
// elyx: blocks/notch-dock.elyx#bezelFillet
struct BezelFillet: Shape {
  static let radius: CGFloat = 4

  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.move(to: .init(x: rect.minX, y: rect.minY))
    path.addLine(to: .init(x: rect.maxX, y: rect.minY))
    path.addLine(to: .init(x: rect.maxX, y: rect.maxY))
    path.addArc(
      center: .init(x: rect.minX, y: rect.maxY), radius: rect.width, startAngle: .degrees(0),
      endAngle: .degrees(-90), clockwise: true)
    path.closeSubpath()
    return path
  }
}

/// Where letting go puts the notch.
// elyx: blocks/notch-dock.elyx#landingSlot
struct LandingSlot: View {
  let edge: DockEdge
  var isHardware = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    if isHardware {
      let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
      // On the physical camera housing, the slot meets the top bezel flush.
      Color.clear
        .overlay {
          shape.fill(glass.groupInset)
            .overlay {
              shape.strokeBorder(glass.borderDropSlot, style: .init(lineWidth: 1, dash: [4, 3]))
            }
            .padding(edge.side, -20)
        }
        .clipped().allowsHitTesting(false).accessibilityHidden(true)
    } else {
      let shape = Capsule(style: .continuous)
      shape.fill(glass.groupInset)
        .overlay {
          shape.strokeBorder(glass.borderDropSlot, style: .init(lineWidth: 1, dash: [4, 3]))
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
  }
}
