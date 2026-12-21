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
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    Button(action: action) {
      HStack(spacing: 4) {
        if let icon { Glyph(icon, size: 11) }
        Text(verbatim: title).font(primary ? CompanionType.label.medium : CompanionType.label.regular)
          .lineLimit(1)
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

struct LaunchCard: View {
  let title: String
  let category: String
  let icon: CompanionIcon
  let active: Bool
  let ring: Namespace.ID
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var hovering = false

  var body: some View {
    let glass = Glass(scheme)
    Button(action: action) {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 0) {
          if icon == .symbol("powerplug") {
            Image(systemName: "powerplug").font(.system(size: 12)).rotationEffect(.degrees(-90))
              .foregroundStyle(glass.tertiary).frame(width: 16, height: 16)
          } else {
            IdentityGlyph(icon: icon, size: 16)
          }
          Spacer(minLength: 0)
          if active {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .light))
              .frame(width: 12, height: 12).transition(.scale.combined(with: .opacity))
          }
        }
        Text(verbatim: title).font(CompanionType.label.regular).lineLimit(1).frame(height: 17)
        Text(verbatim: category).font(
          category == "ACP Registry" ? CompanionType.micro.mono : CompanionType.micro.regular
        )
        .foregroundStyle(active ? glass.secondary : glass.tertiary).lineLimit(1).frame(height: 14)
      }.padding(.horizontal, 11).frame(maxWidth: .infinity, alignment: .leading).frame(height: 83)
        .foregroundStyle(glass.primary)
        .glassBox(
          active ? glass.ink(0x15171D, 0xFFFFFF, 0.055, 0.10) : glass.card,
          radius: 12, stroke: active ? .clear : glass.subtle
        )
        .overlay {
          if active {
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(glass.focus, lineWidth: 0.75)
              .matchedGeometryEffect(id: "launch", in: ring).allowsHitTesting(false)
          }
        }
        .overlay {
          if hovering {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(glass.hover).allowsHitTesting(false)
          }
        }
        .offset(y: hovering && !reduce ? -1.5 : 0)
    }.glassControl().accessibilityAddTraits(active ? .isSelected : [])
      .onHover { hovering = $0 }
      .animation(reduce ? nil : .spring(response: 0.22, dampingFraction: 0.84), value: hovering)
  }
}

struct CreationMenu: View {
  let entries: [String]
  let selected: String?
  let agents: Bool
  let choose: (String) -> Void
  @Environment(\.colorScheme) private var scheme
  @State private var active: String?
  @FocusState private var focused: Bool
  @Namespace private var highlight

  var body: some View {
    let glass = Glass(scheme)
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(entries, id: \.self) { item in
            Button {
              choose(item)
            } label: {
              HStack(spacing: 8) {
                IdentityGlyph(icon: agents ? AgentLabel.icon(item) : .asset("branch"))
                  .foregroundStyle(glass.agent)
                Text(verbatim: agents ? AgentLabel.name(item) : OrcaBranch(item).label)
                  .font(.system(size: 11, design: agents ? .default : .monospaced))
                  .lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                if item == selected { Image(systemName: "checkmark").font(.system(size: 10)) }
              }.padding(.horizontal, 8).frame(height: 28).foregroundStyle(glass.primary)
                .background { if active == item { CreationHighlight(namespace: highlight) } }
            }.glassControl().onHover { inside in if inside { active = item } }.id(item)
          }
        }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .frame(height: min(168, CGFloat(entries.count) * 28))
        .onChange(of: active) { _, item in if let item { proxy.scrollTo(item) } }
    }.padding(6).panelSurface().focusable().focusEffectDisabled().focused($focused)
      .onAppear {
        active = selected.flatMap { entries.contains($0) ? $0 : nil } ?? entries.first
        focused = true
      }
      .onKeyPress(keys: [.upArrow, .downArrow, .return]) { event in
        guard let active, let index = entries.firstIndex(of: active) else { return .ignored }
        if event.key == .return {
          choose(active)
        } else {
          let step = event.key == .upArrow ? -1 : 1
          self.active = entries[(index + step + entries.count) % entries.count]
        }
        return .handled
      }
  }
}
