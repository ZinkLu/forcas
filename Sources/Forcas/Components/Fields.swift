import ForcasChatUI
import ForcasCore
import SwiftUI

/// A label and its field, one line of a form.
// elyx: blocks/new-task-panel.elyx#formRow
struct FormRow<Field: View>: View {
  let label: String
  /// Where the field begins.
  var column: CGFloat = 56
  @ViewBuilder let field: Field
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      Text(verbatim: label).font(CompanionType.caption.regular).foregroundStyle(glass.secondary)
        .lineLimit(1).frame(width: column - 8, alignment: .leading).opacity(isEnabled ? 1 : 0.45)
      field.frame(maxWidth: .infinity)
    }.frame(height: 28)
  }
}

/// A field whose value comes from a list.
// elyx: blocks/new-task-panel.elyx#selectField
struct MenuField<Content: View>: View {
  let name: String
  /// For VoiceOver.
  let value: String
  let items: () -> [ChoiceItem]
  @ViewBuilder let content: Content
  @State private var box: CGRect = .zero
  @Environment(\.inlineChoices) private var choices
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let isOpen = choices?.active == name
    Button {
      if isOpen { choices?.close() } else { choices?.open(name, at: box, items: items) }
    } label: {
      HStack(spacing: 8) {
        content.frame(maxWidth: .infinity, alignment: .leading)
        Glyph("chevron-down").foregroundStyle(glass.secondary).rotationEffect(.degrees(isOpen ? 180 : 0))
          .animation(reduce ? nil : .easeOut(duration: 0.14), value: isOpen)
      }.padding(.horizontal, 8).frame(height: 28).background { FieldSurface(isActive: isOpen) }
    }.glassControl().accessibilityLabel(name).accessibilityValue(value)
      .frameInCompanion {
        box = $0
        choices?.move(name, to: $0)
      }
      .onDisappear { choices?.close(name) }
  }
}

/// The usual content of such a field.
struct ChoiceField: View {
  let name: String
  let value: String
  var icon: CompanionIcon?
  var isMono = false
  let items: () -> [ChoiceItem]
  @Environment(\.glassPalette) private var glass

  var body: some View {
    MenuField(name: name, value: value, items: items) {
      HStack(spacing: 8) {
        if let icon { IdentityGlyph(icon: icon).foregroundStyle(glass.secondary).frame(width: 12) }
        Text(verbatim: value).font(isMono ? CompanionType.caption.mono : CompanionType.caption.regular)
          .foregroundStyle(glass.primary).lineLimit(1).truncationMode(.tail)
      }
    }
  }
}

/// A field to type in. What it can go on with is listed below it.
// elyx: blocks/new-task-panel.elyx#inputField
struct EntryField<Focus: Hashable>: View {
  let name: String
  @Binding var text: String
  var prompt = ""
  var isMono = false
  var isWrong = false
  let focus: FocusState<Focus?>.Binding
  let id: Focus
  var offers: () -> [ChoiceItem] = { [] }
  let submit: () -> Void
  @State private var box: CGRect = .zero
  /// The text after a line was picked. Nothing is left to offer for it.
  @State private var picked: String?
  @Environment(\.inlineChoices) private var choices
  @Environment(\.glassPalette) private var glass

  private struct Offer: Equatable {
    let text: String
    let isReady: Bool
  }

  var body: some View {
    let isFocused = focus.wrappedValue == id
    let offer = Offer(text: text, isReady: isFocused && text != picked && !offers().isEmpty)
    TextField(prompt, text: $text).glassInput()
      .font(isMono ? CompanionType.caption.mono : CompanionType.caption.regular)
      .foregroundStyle(glass.primary).autocorrectionDisabled()
      .focused(focus, equals: id).onSubmit(submit).accessibilityLabel(name)
      .padding(.horizontal, 8).frame(height: 28)
      .background { FieldSurface(isActive: isFocused, isWrong: isWrong) }
      .contentShape(Rectangle())
      .simultaneousGesture(TapGesture().onEnded { focus.wrappedValue = id })
      .frameInCompanion {
        box = $0
        choices?.move(name, to: $0)
      }
      .onChange(of: offer) { _, next in
        if next.text != picked { picked = nil }
        if next.isReady {
          choices?.open(name, at: box, picks: false) { offers().map(remembered) }
        } else {
          choices?.close(name)
        }
      }
      .onDisappear { choices?.close(name) }
  }

  private func remembered(_ item: ChoiceItem) -> ChoiceItem {
    guard !item.keepsOpen else { return item }
    return ChoiceItem(
      id: item.id, title: item.title, icon: item.icon, tint: item.tint, isMono: item.isMono,
      note: item.note, isNoteMono: item.isNoteMono, isSelected: item.isSelected, isEnabled: item.isEnabled,
      isApart: item.isApart
    ) {
      item.pick()
      picked = text
    }
  }
}

/// The button that a panel or a dialog is about, and the quieter one beside it.
// elyx: blocks/new-task-panel.elyx#launchPanel.startBtn
struct ActionButton: View {
  let title: String
  var isMain = true
  /// Beside the words of a notice.
  var isSmall = false
  /// Return does the same.
  var showsReturn = false
  /// Without it the button takes the whole width.
  var width: CGFloat?
  let action: () -> Void

  var body: some View {
    Button(title, action: action)
      .buttonStyle(ActionStyle(isMain: isMain, isSmall: isSmall, showsReturn: showsReturn, width: width))
      .focusEffectDisabled()
  }
}

private struct ActionStyle: ButtonStyle {
  let isMain: Bool
  let isSmall: Bool
  let showsReturn: Bool
  let width: CGFloat?
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  func makeBody(configuration: Configuration) -> some View {
    let type = isSmall ? CompanionType.caption : CompanionType.label
    HStack(spacing: 4) {
      configuration.label.font(type.medium).lineLimit(1)
      if showsReturn && isEnabled {
        Text(verbatim: "↩").font(CompanionType.label.regular).accessibilityHidden(true)
      }
    }.foregroundStyle(!isEnabled ? glass.disabled : isMain ? glass.inverted : glass.primary)
      .frame(maxWidth: width == nil ? .infinity : nil).frame(width: width, height: isSmall ? 24 : 32)
      .background {
        if !isEnabled {
          Capsule().fill(glass.sheetSubtle).strokeBorder(glass.subtle, lineWidth: CompanionLayout.hairline)
            .opacity(0.92)
        } else {
          ControlLens(
            shape: Capsule(), fill: isMain ? glass.inkButton : glass.raised, edge: glass.glassEdge,
            rim: isMain ? glass.borderPillEdge : nil)
        }
      }
      .contentShape(Capsule())
      .scaleEffect(!reduce && configuration.isPressed ? 0.98 : 1)
      .opacity(configuration.isPressed ? 0.75 : 1)
      .animation(reduce ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
  }
}
