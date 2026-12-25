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
  @Namespace private var track
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var isHeading: Bool { height == 24 }

  var body: some View {
    HStack(spacing: isHeading && width == nil ? 2 : 4) {
      ForEach(values, id: \.self) { value in choice(value) }
    }.padding(.horizontal, isHeading && width == nil ? 2 : 4).frame(height: height)
      .background(glass.track, in: Capsule())
      .overlay {
        if !isHeading {
          Capsule().strokeBorder(glass.hairline, lineWidth: CompanionLayout.hairline).allowsHitTesting(false)
        }
      }
      .animation(reduce ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: selection)
  }

  private func choice(_ value: Value) -> some View {
    let active = value == selection
    let type = isHeading ? CompanionType.micro : CompanionType.caption
    return Button {
      choose(value)
    } label: {
      HStack(spacing: 4) {
        if let icon = icon(value) { Glyph(icon) }
        Text(verbatim: title(value)).font(active ? type.medium : type.regular).lineLimit(1)
      }.foregroundStyle(active ? glass.primary : isEnabled(value) ? glass.secondary : glass.disabled)
        .frame(width: width?(value)).frame(maxWidth: width == nil ? .infinity : nil)
        .frame(height: isHeading ? 20 : height - 8)
        .background {
          if active {
            ControlLens(shape: Capsule(), fill: glass.thumb, edge: glass.glassEdge)
              .matchedGeometryEffect(id: "thumb", in: track)
          }
        }
        .contentShape(Capsule())
    }.glassControl().allowsHitTesting(isEnabled(value))
      .accessibilityAddTraits(active ? .isSelected : [])
  }
}
