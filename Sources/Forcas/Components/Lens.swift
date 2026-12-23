import ForcasChatUI
import SwiftUI

/// A raised control on glass, such as the chosen tab, the selected row or a pill button.
// elyx: controls/glass.elyx#controlLens
struct ControlLens<S: InsettableShape>: View {
  let shape: S
  let fill: Color
  let edge: Color
  /// The light along the upper edge.
  var rim: Color?
  @Environment(\.glassPalette) private var glass

  var body: some View {
    ZStack {
      ShadowOnly(shape: shape, color: glass.sheetShadow, radius: 2, y: 1)
      shape.fill(fill.shadow(.inner(color: rim ?? glass.rim, radius: 0.5, y: 1)))
      OuterEdge(shape: shape, color: edge)
    }.allowsHitTesting(false)
  }
}

/// A row or card that the pointer carries.
// elyx: controls/sidebar-row.elyx#sidebarRowDragging
struct LiftedSurface: View {
  var radius: CGFloat = 8
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    ZStack {
      ShadowOnly(shape: shape, color: glass.chromeShadowDrag, radius: 6, y: 4, inset: 2)
      shape.fill(glass.surfaceLift)
      OuterEdge(shape: shape, color: glass.strong)
    }.allowsHitTesting(false)
  }
}

/// Where a held row or card will land.
// elyx: controls/sidebar-row.elyx#reorderDropSlot
struct DropSlot: View {
  var radius: CGFloat = 8
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    shape.fill(glass.groupInset)
      .strokeBorder(glass.borderDropSlot, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
      .allowsHitTesting(false)
  }
}

/// The fills are translucent, so a shadow must not show through them.
private struct ShadowOnly<S: InsettableShape>: View {
  let shape: S
  let color: Color
  let radius: CGFloat
  let y: CGFloat
  var inset: CGFloat = 0

  var body: some View {
    shape.inset(by: inset).fill(.black).shadow(color: color, radius: radius, y: y)
      .overlay { shape.fill(.black).blendMode(.destinationOut) }
      .compositingGroup()
  }
}

/// A hairline outside the shape. Like every stroke in the design, it takes no room.
private struct OuterEdge<S: InsettableShape>: View {
  let shape: S
  let color: Color
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let width = glass.increased ? 1 : CompanionLayout.hairline
    shape.inset(by: -width).strokeBorder(color, lineWidth: width)
  }
}

extension View {
  /// What lies behind a row of the sidebar.
  func rowSurface(selected: Bool, hovered: Bool, radius: CGFloat = 8) -> some View {
    modifier(RowSurface(selected: selected, hovered: hovered, radius: radius))
  }

  func controlLens<S: InsettableShape>(_ shape: S, fill: Color, edge: Color, rim: Color? = nil) -> some View {
    background { ControlLens(shape: shape, fill: fill, edge: edge, rim: rim) }
  }
}

// elyx: controls/glass.elyx#rowSelection
private struct RowSurface: ViewModifier {
  let selected: Bool
  let hovered: Bool
  let radius: CGFloat
  @Environment(\.glassPalette) private var glass

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    content.background {
      if selected {
        ControlLens(shape: shape, fill: glass.selected, edge: glass.subtle)
      } else if hovered {
        shape.fill(glass.hover).allowsHitTesting(false)
      }
    }
  }
}

/// A 24 pt button in a row. It stands out while the pointer is on the row.
// elyx: controls/sidebar-row.elyx#sidebarRowHover
struct RowButton: View {
  let label: String
  let icon: String
  var lit = false
  let tint: Color
  let action: () -> Void
  @Environment(\.glassPalette) private var glass

  init(_ label: String, _ icon: String, lit: Bool = false, tint: Color, action: @escaping () -> Void) {
    self.label = label
    self.icon = icon
    self.lit = lit
    self.tint = tint
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      Glyph(icon).foregroundStyle(tint).frame(width: 24, height: 24)
        .glassBox(lit ? glass.selected : .clear, radius: 4)
    }.glassControl().help(label).accessibilityLabel(label)
  }
}

/// A button on glass with nothing but an icon. Under the pointer it rises as a lens.
// elyx: controls/icon-button.elyx#iconButton
struct LensButton: View {
  let label: String
  let icon: String
  var side: CGFloat = 28
  /// Its panel is open.
  var active = false
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  init(
    _ label: String, _ icon: String, side: CGFloat = 28, active: Bool = false, action: @escaping () -> Void
  ) {
    self.label = label
    self.icon = icon
    self.side = side
    self.active = active
    self.action = action
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    Button(action: action) {
      Glyph(icon).foregroundStyle(active ? glass.accent : hovered ? glass.primary : glass.inkOnGlass)
        .frame(width: side, height: side)
        .background {
          if active {
            shape.fill(glass.active).strokeBorder(glass.focus, lineWidth: CompanionLayout.hairline)
          } else if hovered {
            ControlLens(shape: shape, fill: glass.lens, edge: glass.glassEdge)
          }
        }
    }.glassControl().onHover { hovered = $0 }.help(label).accessibilityLabel(label)
  }
}
