import ForcasChatUI
import ForcasCore
import SwiftUI

/// Where a worktree lives.
// elyx: controls/sidebar-subrow.elyx#worktreeRailCap
struct HostTag: View {
  let title: String
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let isLocal = title == "Local"
    HStack(spacing: 4) {
      Glyph(isLocal ? "laptop" : "server")
      Text(verbatim: title).lineLimit(1).truncationMode(.tail)
        .font(isLocal ? CompanionType.micro.regular : CompanionType.micro.mono)
    }.foregroundStyle(glass.inkGlassCaption).padding(.horizontal, 4).frame(height: 16)
      .background(glass.hover, in: Capsule())
      .overlay { Capsule().strokeBorder(isLocal ? .clear : glass.subtle, lineWidth: 0.5) }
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
  @State private var anchor: CGRect = .zero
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
      let active = hovered || hover.branch?.id == branch.id
      name.padding(.leading, 8).padding(.trailing, active ? 32 : 8).frame(height: SidebarMetrics.cap)
        .overlay(alignment: .trailing) { add(active).padding(.trailing, 4) }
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
      HostTag(title: branch.host).frame(maxWidth: 72, alignment: .trailing)
        .fixedSize(horizontal: true, vertical: false).layoutPriority(2).help(branch.host)
    }
  }

  /// Its place is measured before it shows, so a quick first click opens beside the row too.
  private func add(_ active: Bool) -> some View {
    ZStack {
      if active {
        RowButton("New", "plus", lit: true, tint: glass.primary) {
          if let retained = ui.store.retention.retained, retained != branch.id.groupKey {
            ui.store.sidebarAction()
          }
          hover.enterBranch(branch.id, anchor: anchor, immediate: true)
        }.transition(.opacity.combined(with: .scale(scale: 0.8)))
      }
    }.frame(width: 24, height: 24)
      .frameInCompanion { box in
        anchor = box
        if active { ui.anchors["worktreeAction"] = box }
        hover.updateBranchAnchor(branch.id, to: box)
      }
      .onChange(of: active) { _, visible in
        if visible { ui.anchors["worktreeAction"] = anchor }
      }
      .contentShape(Rectangle())
      .onHover { inside in
        if inside && ui.overlay == nil && ui.rowDrag == nil {
          hover.enterBranch(branch.id, anchor: anchor)
        } else {
          hover.leaveBranch(branch.id)
        }
      }
  }
}
