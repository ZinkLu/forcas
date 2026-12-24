import ForcasChatUI
import ForcasCore
import SwiftUI

/// Where a worktree lives.
// elyx: controls/sidebar-subrow.elyx#worktreeRailCap
struct HostTag: View {
  let title: String
  /// On a panel it has more room and no edge.
  var inPanel = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let isLocal = title == "Local"
    HStack(spacing: 4) {
      Glyph(isLocal ? "laptop" : "server")
      Text(verbatim: title).lineLimit(1).truncationMode(.tail)
        .font(isLocal ? CompanionType.micro.regular : CompanionType.micro.mono)
    }.foregroundStyle(glass.inkGlassCaption).padding(.horizontal, inPanel ? 8 : 4).frame(height: 16)
      .background(glass.hover, in: Capsule())
      .overlay { Capsule().strokeBorder(isLocal || inPanel ? .clear : glass.subtle, lineWidth: 0.5) }
  }
}

/// The name of a worktree. Its + opens as soon as the pointer rests on it.
// elyx: controls/sidebar-subrow.elyx#worktreeRailCapRemoteHover
struct WorktreeCap: View {
  let ui: CompanionUI
  let branch: CompanionBranch
  /// It floats under the pointer. Its place in the list is a slot meanwhile.
  var lifted = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var hovered = false
  @ObservedObject private var hover: RailHover

  init(ui: CompanionUI, branch: CompanionBranch, lifted: Bool = false) {
    self.ui = ui
    self.branch = branch
    self.lifted = lifted
    hover = ui.hover
  }

  var body: some View {
    if lifted {
      name.padding(.horizontal, 8).frame(height: SidebarMetrics.row).background { LiftedSurface() }
    } else {
      let active = hovered || hover.launch?.place == .row(branch.id)
      name.padding(.leading, 8).padding(.trailing, active ? 32 : 8).frame(height: SidebarMetrics.cap)
        .overlay(alignment: .trailing) {
          LaunchButton(
            ui: ui, target: branch.id, isShown: active, lit: true, tint: glass.primary,
            anchorName: "worktreeAction"
          ).padding(.trailing, 4)
        }
        .animation(reduce ? nil : .spring(duration: 0.2, bounce: 0.08), value: active)
        .opacity(branch.rows.isEmpty && !active ? 0.72 : 1)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .sidebarAnchor(branch.id)
    }
  }

  private var name: some View {
    HStack(spacing: 8) {
      Button {
        ui.selectSidebarGroup(branch.rows.first?.id ?? branch.id)
      } label: {
        HStack(spacing: 8) {
          Text(verbatim: branch.title).lineLimit(1).truncationMode(.tail)
            .font(CompanionType.micro.mono).foregroundStyle(glass.inkGlassCaption)
            .layoutPriority(1)
          Rectangle().fill(glass.rail(branch.rail, line: true)).opacity(lifted ? 0.72 : 0.28)
            .frame(minWidth: 4, maxWidth: .infinity).frame(height: 1)
        }.frame(height: SidebarMetrics.cap)
      }.glassControl().help(branch.title)
      TagWidth(limit: 72) { HostTag(title: branch.host) }.layoutPriority(2).help(branch.host)
    }
  }
}
