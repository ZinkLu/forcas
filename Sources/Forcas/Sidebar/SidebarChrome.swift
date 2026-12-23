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
          glass.chromeTrafficGreen, ui.enlarged == nil ? "Center and Enlarge" : "Restore Size",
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
  @Namespace private var track
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let layout = rail ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 4))
    layout {
      ForEach(CompanionMode.allCases, id: \.self) { item in tab(item) }
    }.padding(rail ? 0 : 4)
      .background(glass.track, in: Capsule())
      .overlay {
        Capsule().strokeBorder(rail ? glass.hairline : glass.subtle, lineWidth: CompanionLayout.hairline)
          .allowsHitTesting(false)
      }
      .animation(reduce ? nil : .spring(response: 0.26, dampingFraction: 0.86), value: mode)
      .saveAnchor("modes", in: ui)
  }

  private func tab(_ item: CompanionMode) -> some View {
    let active = item == mode
    return Button {
      ui.mode(item)
    } label: {
      HStack(spacing: 4) {
        Glyph(item.glyph).foregroundStyle(active ? glass.primary : rail ? glass.secondary : glass.tertiary)
        if !rail {
          Text(verbatim: item.rawValue).fixedSize()
            .font(active ? CompanionType.caption.medium : CompanionType.caption.regular)
            .foregroundStyle(active ? glass.primary : glass.secondary)
        }
      }.frame(width: rail ? 28 : item == .projects ? 72 : 64, height: rail ? 28 : 24)
        .background {
          if active {
            ControlLens(shape: Capsule(), fill: glass.thumb, edge: glass.glassEdge)
              .padding(rail ? 2 : 0)
              .matchedGeometryEffect(id: "thumb", in: track)
          }
        }
        .highlightOnHover(radius: 14)
    }.glassControl().accessibilityLabel(item.rawValue).help(item.rawValue)
      .accessibilityAddTraits(active ? .isSelected : [])
  }
}

// elyx: controls/traffic-lights.elyx#windowChromeTop
struct SidebarChrome: View {
  let ui: CompanionUI
  let mode: CompanionMode
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        TrafficLights(ui: ui)
        Spacer(minLength: 0)
        Button(action: ui.add) {
          HStack(spacing: 4) {
            Glyph("plus")
            Text(verbatim: mode.creationLabel).font(CompanionType.micro.medium)
          }.foregroundStyle(glass.inkOnGlass).padding(.horizontal, 8).frame(minWidth: 68).frame(height: 24)
            .highlightOnHover(radius: 12)
            .controlLens(Capsule(), fill: glass.raised, edge: glass.glassEdge)
        }.glassControl().accessibilityLabel("New " + mode.creationLabel)
          .saveAnchor("sidebarAdd", in: ui)
      }.padding(.leading, 16).padding(.trailing, 12).frame(height: CompanionLayout.header)
        .contentShape(Rectangle()).windowDrag(ui)
      ModeStrip(ui: ui, mode: mode).padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 8)
    }
  }
}
