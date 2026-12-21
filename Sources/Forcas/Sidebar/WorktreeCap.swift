import ForcasChatUI
import ForcasCore
import SwiftUI

struct HostTag: View {
  let title: String
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    HStack(spacing: 4) {
      Glyph(title == "Local" ? "laptop" : "server", size: 10)
      Text(verbatim: title).lineLimit(1).truncationMode(.middle)
        .font(title == "Local" ? CompanionType.micro.regular : CompanionType.micro.mono)
    }.foregroundStyle(glass.tertiary).padding(.horizontal, 4).frame(height: 16)
      .background(glass.hover, in: Capsule())
      .overlay { Capsule().strokeBorder(title == "Local" ? .clear : glass.subtle, lineWidth: 0.5) }
  }
}

struct WorktreeCap: View {
  let ui: CompanionUI
  let branch: CompanionBranch
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var hovered = false
  @State private var anchor: CGRect = .zero
  @ObservedObject private var hover: RailHover

  init(ui: CompanionUI, branch: CompanionBranch) {
    self.ui = ui
    self.branch = branch
    hover = ui.hover
  }

  var body: some View {
    let glass = Glass(scheme)
    let active = hovered || hover.branch?.id == branch.id
    HStack(spacing: 8) {
      Button {
        ui.selectSidebarGroup(branch.rows.first?.id ?? branch.id)
      } label: {
        HStack(spacing: 8) {
          Text(verbatim: branch.title).truncationMode(.middle)
            .font(CompanionType.micro.mono).foregroundStyle(glass.tertiary)
            .layoutPriority(1)
          Rectangle().fill(glass.rail(branch.rail, line: true))
            .frame(minWidth: 4, maxWidth: .infinity).frame(height: 1)
        }.frame(height: 20)
      }.glassControl().help(branch.title)
      HStack(spacing: 4) {
        if branch.pinned || active {
          PinAction(ui: ui, target: branch.id, pinned: branch.pinned)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
        }
        HostTag(title: branch.host).frame(maxWidth: 72, alignment: .trailing)
          .fixedSize(horizontal: true, vertical: false).help(branch.host)
      }.layoutPriority(2)
    }
    .lineLimit(1)
    .padding(.trailing, active ? 24 : 0)
    .overlay(alignment: .trailing) {
      // Measure a stable, unscaled hit target even before hover. A quick first click
      // must anchor at the cap, never at the origin during the reveal transition.
      ZStack {
        if active {
          IconAction("New Session", "plus", side: 20, size: 10, svg: true) {
            if let retained = ui.store.retention.retained, retained != branch.id.groupKey {
              ui.store.sidebarAction()
            }
            hover.enterBranch(branch.id, anchor: anchor, immediate: true)
          }
          .foregroundStyle(glass.accent)
          .background(glass.hover, in: Circle()).clipShape(Circle())
          .overlay { Circle().strokeBorder(glass.focus, lineWidth: 0.5).allowsHitTesting(false) }
          .transition(.opacity.combined(with: .scale(scale: 0.8)))
        }
      }.frame(width: 20, height: 20)
        .frameInCompanion { box in
          anchor = box
          if active { ui.anchors["worktreeAction"] = box }
          hover.updateBranchAnchor(branch.id, to: box)
        }
        .onChange(of: active) { _, visible in
          if visible { ui.anchors["worktreeAction"] = anchor }
        }
        .contentShape(Rectangle())
        .onHover { value in
          if value && ui.overlay == nil {
            hover.enterBranch(branch.id, anchor: anchor)
          } else {
            hover.leaveBranch(branch.id)
          }
        }
    }
    .animation(reduce ? nil : .spring(duration: 0.2, bounce: 0.08), value: active)
    .padding(.horizontal, 8).frame(height: 20)
    .opacity(branch.rows.isEmpty && !branch.pinned && !active ? 0.72 : 1)
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
    .sidebarAnchor(branch.id)
  }
}
