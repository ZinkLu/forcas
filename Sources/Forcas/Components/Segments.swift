import ForcasChatUI
import SwiftUI

/// Two or three choices in one track, with a lens on the chosen one.
// elyx: blocks/new-task-panel.elyx#launchPanel.targetSeg
struct Segments<Value: Hashable>: View {
  let values: [Value]
  /// Nil while the person still has to choose.
  let selection: Value?
  /// 32 in a panel, 28 in a row of a form and 24 in a heading.
  var height: CGFloat = 32
  /// Without it the choices share the width.
  var width: ((Value) -> CGFloat)?
  var icon: (Value) -> String? = { _ in nil }
  /// One that can't be chosen now stays in its place.
  var isEnabled: (Value) -> Bool = { _ in true }
  let title: (Value) -> String
  let choose: (Value) -> Void
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var isHeading: Bool { height == 24 }
  private var itemHeight: CGFloat { isHeading ? 20 : height - 8 }
  private var selectedIndex: Int? { selection.flatMap { values.firstIndex(of: $0) } }
  @State private var lastIndex: Int = 0

  var body: some View {
    SegmentsTrackLayout(
      spacing: 4, itemHeight: itemHeight, selectedIndex: selectedIndex ?? lastIndex,
      fixedWidths: width != nil
    ) {
      if selectedIndex != nil {
        ControlLens(shape: Capsule(), fill: glass.thumb, edge: glass.glassEdge)
          .layoutValue(key: SegmentThumbKey.self, value: true)
          .transition(.opacity)
      }
      ForEach(values, id: \.self) { value in choice(value) }
    }
    .animation(reduce ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: selection)
    .onChange(of: selectedIndex, initial: true) { _, next in
      if let next { lastIndex = next }
    }
    .padding(.horizontal, 4).frame(height: height)
    .background(glass.track, in: Capsule())
    .overlay {
      if !isHeading {
        Capsule().strokeBorder(glass.hairline, lineWidth: CompanionLayout.hairline).allowsHitTesting(false)
      }
    }
  }

  private func choice(_ value: Value) -> some View {
    let active = value == selection
    let type = isHeading ? CompanionType.micro : CompanionType.caption
    return Button {
      choose(value)
    } label: {
      HStack(spacing: 4) {
        if let icon = icon(value) { Glyph(icon) }
        ZStack {
          Text(verbatim: title(value)).font(type.medium).lineLimit(1).hidden()
          Text(verbatim: title(value)).font(active ? type.medium : type.regular).lineLimit(1)
        }
      }.foregroundStyle(active ? glass.primary : isEnabled(value) ? glass.secondary : glass.disabled)
        .frame(width: width?(value)).frame(maxWidth: width == nil ? .infinity : nil)
        .frame(height: itemHeight)
        .contentShape(Capsule())
    }.glassControl().allowsHitTesting(isEnabled(value))
      .accessibilityAddTraits(active ? .isSelected : [])
  }
}

private struct SegmentThumbKey: LayoutValueKey {
  static let defaultValue = false
}

private struct SegmentsTrackLayout: Layout {
  let spacing: CGFloat
  let itemHeight: CGFloat
  let selectedIndex: Int
  let fixedWidths: Bool

  private func split(_ subviews: Subviews) -> (thumbs: [LayoutSubview], items: [LayoutSubview]) {
    var thumbs: [LayoutSubview] = []
    var items: [LayoutSubview] = []
    for subview in subviews {
      if subview[SegmentThumbKey.self] {
        thumbs.append(subview)
      } else {
        items.append(subview)
      }
    }
    return (thumbs, items)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let (_, items) = split(subviews)
    guard !items.isEmpty else { return CGSize(width: 0, height: itemHeight) }
    let gap = spacing * CGFloat(max(0, items.count - 1))
    if fixedWidths {
      let total = items.reduce(CGFloat(0)) { $0 + $1.sizeThatFits(.unspecified).width } + gap
      return CGSize(width: total, height: itemHeight)
    }
    if let proposed = proposal.width, proposed.isFinite {
      return CGSize(width: max(0, proposed), height: itemHeight)
    }
    let widest = items.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
    return CGSize(width: widest * CGFloat(items.count) + gap, height: itemHeight)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let (thumbs, items) = split(subviews)
    guard !items.isEmpty else { return }
    let gap = spacing * CGFloat(max(0, items.count - 1))
    let widths: [CGFloat]
    if fixedWidths {
      widths = items.map { $0.sizeThatFits(.unspecified).width }
    } else {
      let available = max(0, bounds.width - gap)
      let each = available / CGFloat(items.count)
      widths = Array(repeating: each, count: items.count)
    }
    var frames: [CGRect] = []
    frames.reserveCapacity(items.count)
    var x = bounds.minX
    for index in items.indices {
      let width =
        !fixedWidths && index == items.count - 1 ? max(0, bounds.maxX - x) : widths[index]
      frames.append(CGRect(x: x, y: bounds.midY - itemHeight / 2, width: width, height: itemHeight))
      x += width + spacing
    }
    if frames.indices.contains(selectedIndex) {
      let frame = frames[selectedIndex]
      for thumb in thumbs {
        thumb.place(
          at: frame.origin, anchor: .topLeading,
          proposal: ProposedViewSize(width: frame.width, height: frame.height))
      }
    }
    for (item, frame) in zip(items, frames) {
      item.place(
        at: frame.origin, anchor: .topLeading,
        proposal: ProposedViewSize(width: frame.width, height: frame.height))
    }
  }
}
