import ForcasChatUI
import ForcasCore
import SwiftUI

struct RailPopovers: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var hover: RailHover
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var parentHeight: CGFloat = 212
  @State private var childHeight: CGFloat = 200
  @State private var listHeight: CGFloat = 0

  private var entrance: AnyTransition {
    reduce
      ? .opacity
      : .opacity.combined(with: .scale(scale: 0.96, anchor: .leading))
        .combined(with: .offset(x: -6))
  }

  private var activeGroup: CompanionGroup? {
    guard store.minimal, let target = hover.group else { return nil }
    return store.groups.first { $0.id == target.id }
  }

  private var activeBranch: CompanionBranch? {
    guard let target = hover.branch else { return nil }
    let parent = store.minimal ? activeGroup : store.snapshot.parent(target.id)
    return parent?.branches.first { $0.id == target.id }
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      if let target = hover.group, let group = activeGroup {
        parent(group)
          .frameInCompanion { frame in
            guard hover.group?.id == group.id else { return }
            hover.groupPanel = frame
          }
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            parentHeight = $0
          }
          .onHover(perform: hover.inside)
          .offset(x: CompanionLayout.rail + 4, y: top(target.anchor.midY - 24, height: parentHeight))
          .transition(entrance)
          .task(id: group.id) {
            if runtime { await store.loadChildren(group.id) }
          }
      }
      if let target = hover.branch, let branch = activeBranch {
        // Compact caps have an 8pt inset, 12pt panel padding and an 8pt inter-menu gap.
        let x = target.anchor.maxX + (store.minimal ? 28 : 4)
        let y = top(target.anchor.midY - (store.minimal ? 32 : 24), height: childHeight)
        WorktreeQuickCreate(ui: ui, branch: branch, compact: store.minimal)
          .frameInCompanion { box in
            guard hover.branch?.id == branch.id else { return }
            hover.branchPanel = box
          }
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            childHeight = $0
          }
          .onHover(perform: hover.insideChild)
          .offset(x: x, y: y)
          .transition(entrance)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .animation(reduce ? nil : .spring(duration: 0.24, bounce: 0.08), value: hover.group?.id)
    .animation(reduce ? nil : .spring(duration: 0.24, bounce: 0.08), value: hover.branch?.id)
    .onChange(of: activeGroup?.id) { _, next in
      if next == nil && hover.group != nil { hover.clear() }
    }
    .onChange(of: activeBranch?.id) { _, next in
      if next == nil && hover.branch != nil { hover.cancelBranch() }
    }
  }

  private func top(_ proposed: CGFloat, height: CGFloat) -> CGFloat {
    CompanionLayout.railPopoverTop(proposed, height: height)
  }

  private func parent(_ group: CompanionGroup) -> some View {
    let project = group.id.mode == .projects
    return VStack(spacing: 8) {
      HStack(spacing: 8) {
        Button {
          ui.selectSidebarGroup(group.id)
        } label: {
          HStack(spacing: 8) {
            if !project {
              IdentityGlyph(icon: group.header.icon).foregroundStyle(glass.tertiary)
            }
            Text(verbatim: group.header.title)
              .font(group.id.mode == .term ? CompanionType.label.mono : CompanionType.label.medium)
              .foregroundStyle(glass.primary)
              .frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).truncationMode(.tail)
          }.frame(height: 24)
        }.glassControl()
        GroupTools(ui: ui, group: group, compact: true)
      }.frame(height: 24).padding(.horizontal, 4)
      if !group.branches.isEmpty || !group.rows.isEmpty {
        Rectangle().fill(glass.hairline).frame(height: 1).frame(height: 4)
        // Keep one live tree when expanding workers past the scroll threshold.
        ScrollView {
          GroupChildren(ui: ui, group: group, selected: store.selection, compact: true)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              listHeight = $0
            }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(height: min(460, max(1, listHeight)))
      }
    }.fixedSize(horizontal: false, vertical: true)
      .padding(12).frame(width: group.id.mode == .term ? 224 : 248)
      .glassSurface(.hover)
  }
}

enum AgentLabel {
  static func name(_ id: String, short: Bool = false) -> String {
    switch CommandIcons.agent(id) ?? id {
    case "claude": short ? "Claude" : "Claude Code"
    case "codex": "Codex"
    case "opencode": "OpenCode"
    case "qwen": "Qwen Code"
    case "copilot": "GitHub Copilot"
    default: id.capitalized
    }
  }
  static func icon(_ id: String) -> CompanionIcon {
    CommandIcons.agent(id).map(CompanionIcon.asset) ?? .symbol("bubble.left")
  }
}
