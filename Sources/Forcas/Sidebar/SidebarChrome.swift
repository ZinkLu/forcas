import ForcasChatUI
import ForcasCore
import SwiftUI

struct TrafficLights: View {
  let ui: CompanionUI
  @State private var hover = false

  var body: some View {
    VStack(spacing: 0) {
      lights
    }.onHover { hover = $0 }.saveAnchor("traffic", in: ui)
  }

  @ViewBuilder private var lights: some View {
    light(0xFF5F57, "Hide", "xmark", ui.onClose)
    light(0xFEBC2E, "Minimize", "minus", ui.onMinimize)
  }

  private func light(_ hex: UInt32, _ label: String, _ symbol: String, _ action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      Circle().fill(ForcasChatUI.Glass(.light).ink(hex, hex)).frame(width: 12, height: 12)
        .overlay { Circle().strokeBorder(.black.opacity(0.12), lineWidth: 0.5) }
        .overlay {
          if hover {
            Image(systemName: symbol).font(.system(size: 8, weight: .semibold))
              .foregroundStyle(.black.opacity(0.58))
          }
        }
        .frame(width: 20, height: 20)
    }.glassControl().accessibilityLabel(label).help(label)
  }
}

struct ModeStrip: View {
  @Environment(\.glassPalette) private var glass
  let ui: CompanionUI
  let mode: CompanionMode
  var vertical = false
  var body: some View {
    SlidingChoice(
      values: CompanionMode.allCases, selection: mode, vertical: vertical, height: vertical ? 28 : 24,
      segmentWidth: vertical ? nil : { $0 == .projects ? 72 : 64 }, choose: ui.mode
    ) {
      item in
      HStack(spacing: 4) {
        Glyph(item.glyph, size: vertical ? 16 : 12)
          .foregroundStyle(mode == item ? glass.primary : glass.tertiary)
        if !vertical {
          Text(verbatim: item.rawValue).font(
            mode == item ? CompanionType.caption.medium : CompanionType.caption.regular)
        }
      }.lineLimit(1).truncationMode(.tail).fixedSize().accessibilityLabel(item.rawValue).help(item.rawValue)
    }.frame(width: vertical ? 36 : 216, height: vertical ? 100 : 32)
      .clipShape(Capsule())
  }
}

struct SidebarChrome: View {
  let ui: CompanionUI
  let mode: CompanionMode
  @Environment(\.glassPalette) private var glass
  var body: some View {
    let colors = glass
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        TrafficLights(ui: ui)
        IconAction(
          "Toggle Minimal Rail", "sidebar-toggle", side: 28, size: 16, svg: true, action: ui.toggleMinimal)
        Spacer(minLength: 0)
        Button(action: ui.add) {
          HStack(spacing: 4) {
            Glyph("plus")
            Text(verbatim: mode.creationLabel).font(CompanionType.micro.medium)
          }.padding(.horizontal, 8).frame(minWidth: 68).frame(height: 24)
            .sidebarPill(colors)
        }.glassControl().accessibilityLabel("Add " + mode.creationLabel)
          .saveAnchor("sidebarAdd", in: ui)
      }.foregroundStyle(colors.secondary).frame(height: 44).padding(.top, 8)
        .padding(.horizontal, 12)
        .contentShape(Rectangle()).windowDrag(ui)
      ModeStrip(ui: ui, mode: mode).padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
    }
  }
}

struct JumpButton: View {
  let ui: CompanionUI
  @Environment(\.glassPalette) private var glass
  var body: some View {
    let colors = glass
    Button(action: ui.quickJump) {
      HStack(spacing: 8) {
        Glyph("search", size: 14).frame(width: 16, alignment: .leading)
        Text("Quick jump…").font(CompanionType.micro.regular)
        Spacer(minLength: 0)
        Text("⌘K").font(CompanionType.micro.regular).frame(width: 25, height: 20)
          .glassBox(colors.card, radius: 4, stroke: colors.subtle)
      }.padding(.horizontal, 12).frame(height: 32)
        .foregroundStyle(colors.tertiary).sidebarPill(colors)
    }.glassControl().accessibilityLabel("Quick Jump").help("Quick Jump (⌘K)")
      .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 12)
  }
}

private extension View {
  func sidebarPill(_ glass: ForcasChatUI.Glass) -> some View {
    background(glass.selected, in: Capsule())
      .highlightOnHover(radius: 16)
      .clipShape(Capsule())
      .overlay { Capsule().strokeBorder(glass.subtle, lineWidth: 0.5).allowsHitTesting(false) }
  }
}
