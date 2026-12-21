import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

struct CreationButton: View {
  let title: String
  var icon: String?
  var primary = false
  var wide = false
  var showsReturn = false
  let action: () -> Void
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if let icon { Glyph(icon, size: 11) }
        Text(verbatim: title).font(primary ? CompanionType.label.medium : CompanionType.label.regular)
          .lineLimit(1).truncationMode(.tail)
        if showsReturn { Image(systemName: "return").font(.system(size: 10, weight: .medium)) }
      }.foregroundStyle(primary ? glass.inverted : glass.primary)
        .padding(.horizontal, 16).frame(maxWidth: wide ? .infinity : nil).frame(height: 32)
        .background(primary ? glass.accent : glass.sheet, in: Capsule())
        .overlay { Capsule().strokeBorder(primary ? glass.focus : glass.strong, lineWidth: 0.5) }
        .highlightOnHover(radius: 16).clipShape(Capsule())
    }.glassControl()
  }
}

/// Keep native field editing and input methods, with the sheet's hairline as the only focus treatment.
struct CreationField: View {
  let label: String
  @Binding var text: String
  var focused: FocusState<Bool>.Binding
  var submit: () -> Void

  var body: some View {
    TextField("", text: $text).accessibilityLabel(label)
      .textFieldStyle(.plain).font(CompanionType.caption.mono)
      .autocorrectionDisabled().focusEffectDisabled().tint(.primary)
      .focused(focused).onSubmit(submit)
  }
}
