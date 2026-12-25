import ForcasChatUI
import ForcasCore
import SwiftUI

/// The window's own buttons. The rail has no room for a green one.
// elyx: controls/traffic-lights.elyx#trafficLights
struct TrafficLights: View {
  @ObservedObject var ui: CompanionUI
  var rail = false
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let layout = rail ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    layout {
      light(glass.chromeTrafficRed, "Hide Window", "x-close") { ui.onClose() }
      light(glass.chromeTrafficYellow, "Minimize to Notch", "minus") { ui.onMinimize() }
      if !rail {
        light(
          glass.chromeTrafficGreen, !ui.isCentered ? "Center and Enlarge" : "Restore Size",
          "move-diagonal"
        ) { ui.onZoom() }
      }
    }.onHover { hovered = $0 }.saveAnchor("traffic", in: ui)
  }

  private func light(
    _ color: Color, _ label: String, _ icon: String, action: @escaping () -> Void
  ) -> some View {
    TrafficLight(color: color, label: label, icon: icon, showsIcon: hovered, action: action)
  }
}

struct TrafficLight: View {
  let color: Color
  let label: String
  let icon: String
  var help: String?
  let showsIcon: Bool
  let action: () -> Void
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      Circle().fill(color).strokeBorder(glass.chromeTrafficStroke, lineWidth: CompanionLayout.hairline)
        .frame(width: 12, height: 12)
        .overlay {
          if showsIcon { Glyph(icon).foregroundStyle(.black.opacity(0.62)) }
        }
        .frame(width: 20, height: 20)
    }.glassControl().accessibilityLabel(label).help(help ?? label)
  }
}

/// Bots, Projects and Term.
// elyx: blocks/sidebar.elyx#sidebarTabs
struct ModeStrip: View {
  let ui: CompanionUI
  let mode: CompanionMode
  var rail = false
  var compact = false
  @Namespace private var track
  @State private var hovered: CompanionMode?
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let layout =
      rail
      ? AnyLayout(VStackLayout(spacing: 0))
      : AnyLayout(ModeStripRowLayout(spacing: compact ? 2 : 4))
    layout {
      ForEach(CompanionMode.allCases, id: \.self) { item in tab(item) }
    }
    .padding(rail ? 0 : compact ? 3 : 4)
    .liquidGlass(in: Capsule(), interactive: true)
    .animation(reduce ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: mode)
    .saveAnchor("modes", in: ui)
  }

  private func tab(_ item: CompanionMode) -> some View {
    let active = item == mode
    let isHovered = hovered == item
    return Button {
      ui.mode(item)
    } label: {
      HStack(spacing: compact ? 3 : 4) {
        Glyph(item.glyph).foregroundStyle(active || isHovered ? glass.primary : glass.secondary)
        if !rail {
          Text(verbatim: item.rawValue).lineLimit(1).minimumScaleFactor(0.9).fixedSize()
            .font(active ? CompanionType.caption.medium : CompanionType.caption.regular)
            .foregroundStyle(active || isHovered ? glass.primary : glass.secondary)
        }
      }
      .frame(width: rail ? 28 : nil, height: rail ? 28 : 24)
      .frame(maxWidth: rail ? nil : .infinity)
      .background {
        if active {
          Capsule().fill(glass.glassSegmentSelected)
            .padding(rail ? 2 : 0)
            .matchedGeometryEffect(id: "thumb", in: track)
        } else if isHovered {
          Capsule().fill(glass.glassSegmentHover)
            .padding(rail ? 2 : 0)
        }
      }
      .contentShape(Capsule())
    }.glassControl().onHover { inside in
      if inside { hovered = item } else if hovered == item { hovered = nil }
    }.accessibilityLabel(item.rawValue).help(item.rawValue)
      .accessibilityAddTraits(active ? .isSelected : [])
  }
}

/// Preserves the exact 64 / 72 / 64 segment proportions at default width and adapts smoothly down
/// to the narrowest expanded sidebar without clipping or truncating tab titles.
private struct ModeStripRowLayout: Layout {
  let spacing: CGFloat
  private static let weights: [CGFloat] = [64, 72, 64]

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let fallback = CGFloat(200) + spacing * CGFloat(max(0, subviews.count - 1))
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? fallback
    return CGSize(width: max(0, width), height: 24)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard !subviews.isEmpty else { return }
    let gap = spacing * CGFloat(max(0, subviews.count - 1))
    let available = max(0, bounds.width - gap)
    let widths = segmentWidths(for: subviews, available: available)
    var x = bounds.minX
    for (index, subview) in subviews.enumerated() {
      let width: CGFloat =
        index == subviews.count - 1 ? max(0, bounds.maxX - x) : floor(widths[index])
      subview.place(
        at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
        proposal: ProposedViewSize(width: width, height: bounds.height))
      x += width + spacing
    }
  }

  private func segmentWidths(for subviews: Subviews, available: CGFloat) -> [CGFloat] {
    let ideals = subviews.map { $0.sizeThatFits(.unspecified).width }
    let weights = subviews.indices.map { $0 < Self.weights.count ? Self.weights[$0] : 64 }
    let totalWeight = max(1, weights.reduce(0, +))
    let proportional = weights.map { available * $0 / totalWeight }
    if zip(proportional, ideals).allSatisfy({ $0 >= $1 + 4 }) {
      return proportional
    }
    let totalIdeal = ideals.reduce(0, +)
    if totalIdeal <= available {
      let share = (available - totalIdeal) / CGFloat(subviews.count)
      return ideals.map { $0 + share }
    }
    guard totalIdeal > 0 else {
      return Array(repeating: available / CGFloat(subviews.count), count: subviews.count)
    }
    return ideals.map { available * $0 / totalIdeal }
  }
}

// elyx: controls/traffic-lights.elyx#windowChromeTop
struct SidebarChrome: View {
  let ui: CompanionUI
  let mode: CompanionMode
  var width: CGFloat = CompanionLayout.sidebar
  @ObservedObject private var hover: RailHover
  @State private var hoveredAdd = false
  @Environment(\.glassPalette) private var glass

  init(ui: CompanionUI, mode: CompanionMode, width: CGFloat = CompanionLayout.sidebar) {
    self.ui = ui
    self.mode = mode
    self.width = width
    hover = ui.hover
  }

  private var compact: Bool { width < 212 }
  private var isAddActive: Bool { hover.launch?.place == .add(mode) }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        TrafficLights(ui: ui)
        Spacer(minLength: 0)
        Button(action: ui.add) {
          HStack(spacing: 4) {
            Glyph("plus")
            Text("New").font(CompanionType.micro.medium).lineLimit(1).fixedSize()
          }.foregroundStyle(isAddActive ? glass.accent : hoveredAdd ? glass.primary : glass.inkOnGlass)
            .padding(.horizontal, 9).frame(minWidth: 68).frame(height: 26)
            .contentShape(Capsule())
        }.liquidGlassControl()
          .liquidGlass(in: Capsule(), interactive: true, tint: isAddActive ? glass.accent.opacity(0.14) : nil)
          .fixedSize()
          .onHover { hoveredAdd = $0 }
          .help(mode.railAddition)
          .accessibilityLabel(mode.railAddition)
          .saveAnchor("sidebarAdd", in: ui)
      }.padding(.leading, 16).padding(.trailing, 12).frame(height: CompanionLayout.header)
        .contentShape(Rectangle()).windowDrag(ui)
      ModeStrip(ui: ui, mode: mode, compact: compact)
        .padding(.horizontal, compact ? 8 : 12).padding(.top, 4).padding(.bottom, 8)
    }.glassGroup(spacing: 8)
  }
}
