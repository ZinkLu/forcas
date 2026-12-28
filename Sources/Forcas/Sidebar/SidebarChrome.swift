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
  @State private var hovered: CompanionMode?
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var activeIndex: Int {
    CompanionMode.allCases.firstIndex(of: mode) ?? 0
  }

  private var thumbAnimation: Animation? {
    reduce ? nil : .spring(response: 0.26, dampingFraction: 0.86)
  }

  var body: some View {
    Group {
      if rail {
        VStack(spacing: 0) {
          ForEach(CompanionMode.allCases, id: \.self) { item in tab(item) }
        }
        .background(alignment: .topLeading) {
          Capsule().fill(glass.glassSegmentSelected)
            .frame(width: 24, height: 24)
            .offset(x: 2, y: CGFloat(activeIndex) * 28 + 2)
            .animation(thumbAnimation, value: mode)
            .allowsHitTesting(false)
        }
      } else {
        ModeStripRowLayout(spacing: compact ? 2 : 4, activeIndex: activeIndex) {
          Capsule().fill(glass.glassSegmentSelected)
            .allowsHitTesting(false)
          ForEach(CompanionMode.allCases, id: \.self) { item in tab(item) }
        }
        .animation(thumbAnimation, value: mode)
      }
    }
    .padding(rail ? 0 : compact ? 3 : 4)
    .liquidGlass(in: Capsule(), interactive: true)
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
          // Lock each tab's intrinsic width to its medium font so switching tabs never shifts segment bounds.
          ZStack {
            Text(verbatim: item.rawValue).lineLimit(1).minimumScaleFactor(0.9).fixedSize()
              .font(CompanionType.caption.medium).hidden()
            Text(verbatim: item.rawValue).lineLimit(1).minimumScaleFactor(0.9).fixedSize()
              .font(active ? CompanionType.caption.medium : CompanionType.caption.regular)
              .foregroundStyle(active || isHovered ? glass.primary : glass.secondary)
          }
        }
      }
      .frame(width: rail ? 28 : nil, height: rail ? 28 : 24)
      .frame(maxWidth: rail ? nil : .infinity)
      .background {
        Capsule().fill(isHovered && !active ? glass.glassSegmentHover : .clear)
          .padding(rail ? 2 : 0)
          .allowsHitTesting(false)
      }
      .contentShape(Capsule())
    }.glassControl().onHover { inside in
      if inside { hovered = item } else if hovered == item { hovered = nil }
    }.accessibilityLabel(item.rawValue).help(item.rawValue)
      .accessibilityAddTraits(active ? .isSelected : [])
  }
}

/// Preserves the exact 64 / 72 / 64 segment proportions at default width and adapts continuously down
/// to the narrowest expanded sidebar without clipping, truncating tab titles, or jumping boundaries.
/// Subview 0 is the single persistent active thumb; remaining subviews are the tab buttons.
struct ModeStripRowLayout: Layout {
  let spacing: CGFloat
  let activeIndex: Int
  private static let weights: [CGFloat] = [64, 72, 64]

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let tabCount = max(0, subviews.count - 1)
    let fallback = CGFloat(200) + spacing * CGFloat(max(0, tabCount - 1))
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? fallback
    return CGSize(width: max(0, width), height: 24)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    guard subviews.count > 1 else { return }
    let thumb = subviews[0]
    let tabs = Array(subviews.dropFirst())
    let ideals = tabs.map { $0.sizeThatFits(.unspecified).width }
    let frames = Self.segmentFrames(ideals: ideals, bounds: bounds, spacing: spacing)
    let clampedIndex = min(max(0, activeIndex), frames.count - 1)
    let activeFrame = frames[clampedIndex]
    thumb.place(
      at: activeFrame.origin, anchor: .topLeading,
      proposal: ProposedViewSize(width: activeFrame.width, height: activeFrame.height))
    for (tab, frame) in zip(tabs, frames) {
      tab.place(
        at: frame.origin, anchor: .topLeading,
        proposal: ProposedViewSize(width: frame.width, height: frame.height))
    }
  }

  static func segmentFrames(ideals: [CGFloat], bounds: CGRect, spacing: CGFloat) -> [CGRect] {
    guard !ideals.isEmpty else { return [] }
    let gap = spacing * CGFloat(max(0, ideals.count - 1))
    let available = max(0, bounds.width - gap)
    let widths = segmentWidths(ideals: ideals, available: available)
    var frames: [CGRect] = []
    frames.reserveCapacity(ideals.count)
    var x = bounds.minX
    for index in ideals.indices {
      let width: CGFloat =
        index == ideals.count - 1 ? max(0, bounds.maxX - x) : floor(widths[index])
      frames.append(CGRect(x: x, y: bounds.minY, width: width, height: bounds.height))
      x += width + spacing
    }
    return frames
  }

  static func segmentWidths(ideals: [CGFloat], available: CGFloat) -> [CGFloat] {
    guard !ideals.isEmpty else { return [] }
    let count = ideals.count
    let weights = (0..<count).map { $0 < Self.weights.count ? Self.weights[$0] : 64 }
    let floors = ideals.map { $0 + 4 }
    let totalFloor = floors.reduce(0, +)
    if totalFloor <= available {
      // Water-fill: preserve 64 / 72 / 64 proportions wherever every tab clears its padded ideal,
      // and continuously pin any tab that reaches its floor while sharing remaining room proportionally.
      var widths = Array(repeating: CGFloat(0), count: count)
      var pinned = Array(repeating: false, count: count)
      var remaining = available
      while true {
        let freeWeight = (0..<count).reduce(CGFloat(0)) { $0 + (pinned[$1] ? 0 : weights[$1]) }
        guard freeWeight > 0 else { break }
        let budget = remaining
        var newlyPinned = false
        for index in 0..<count where !pinned[index] {
          let share = budget * weights[index] / freeWeight
          if share < floors[index] {
            widths[index] = floors[index]
            pinned[index] = true
            remaining -= floors[index]
            newlyPinned = true
          }
        }
        if !newlyPinned {
          for index in 0..<count where !pinned[index] {
            widths[index] = budget * weights[index] / freeWeight
          }
          break
        }
      }
      return widths
    }
    let totalIdeal = ideals.reduce(0, +)
    if totalIdeal <= available {
      let share = (available - totalIdeal) / CGFloat(count)
      return ideals.map { $0 + share }
    }
    guard totalIdeal > 0 else {
      return Array(repeating: available / CGFloat(count), count: count)
    }
    return ideals.map { available * $0 / totalIdeal }
  }
}

// elyx: controls/traffic-lights.elyx#windowChromeTop
struct SidebarChrome: View {
  let ui: CompanionUI
  let mode: CompanionMode
  var width: CGFloat = CompanionLayout.sidebar
  @State private var hoveredAdd = false
  @Environment(\.glassPalette) private var glass

  private var compact: Bool { width < 212 }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        TrafficLights(ui: ui)
        Spacer(minLength: 0)
        Button(action: ui.add) {
          HStack(spacing: 4) {
            Glyph("plus")
            Text(verbatim: mode.creationLabel).font(CompanionType.micro.medium).lineLimit(1).fixedSize()
          }.foregroundStyle(hoveredAdd ? glass.primary : glass.inkOnGlass)
            .padding(.horizontal, 9).frame(minWidth: 68).frame(height: 26)
            .contentShape(Capsule())
        }.liquidGlassControl()
          .liquidGlass(in: Capsule(), interactive: true)
          .fixedSize()
          .onHover { hoveredAdd = $0 }
          .accessibilityLabel("New " + mode.creationLabel)
          .saveAnchor("sidebarAdd", in: ui)
      }.padding(.leading, 16).padding(.trailing, 12).frame(height: CompanionLayout.header)
        .contentShape(Rectangle()).windowDrag(ui)
      ModeStrip(ui: ui, mode: mode, compact: compact)
        .padding(.horizontal, compact ? 8 : 12).padding(.top, 4).padding(.bottom, 8)
    }.glassGroup(spacing: 8)
  }
}
