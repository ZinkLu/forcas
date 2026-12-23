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
          .offset(x: CompanionLayout.rail + 4, y: top(target.anchor.minY - 8, height: parentHeight))
          .transition(entrance)
          .task(id: group.id) {
            if runtime { await store.loadChildren(group.id) }
          }
      }
      if let target = hover.branch, let branch = activeBranch {
        // Beside the popup it leaves 4 pt. Beside the sidebar it covers the last 8 pt.
        let x = target.anchor.maxX + (store.minimal ? 20 : 8)
        let y = top(target.anchor.minY - (store.minimal ? 8 : 0), height: childHeight)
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
    .animation(reduce ? nil : .sidebar, value: hover.group?.id)
    .animation(reduce ? nil : .sidebar, value: hover.branch?.id)
    .onChange(of: activeGroup?.id) { _, next in
      if next == nil && hover.group != nil { hover.clear() }
    }
    .onChange(of: activeBranch?.id) { _, next in
      if next == nil && hover.branch != nil { hover.cancelBranch() }
    }
  }

  private func top(_ proposed: CGFloat, height: CGFloat) -> CGFloat {
    ui.companion.popoverTop(proposed, height: height)
  }

  private func parent(_ group: CompanionGroup) -> some View {
    VStack(spacing: 8) {
      GroupHeading(ui: ui, group: group, selected: group.main?.id == store.selection && group.main != nil)
      if !group.branches.isEmpty || !group.rows.isEmpty {
        Rectangle().fill(glass.strong).frame(height: 1).frame(height: 4)
        ScrollView {
          list(group).fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              listHeight = $0
            }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(height: min(460, max(1, listHeight)))
      }
    }.fixedSize(horizontal: false, vertical: true)
      .padding(12).frame(width: group.id.mode == .projects ? 248 : 224)
      .glassSurface(.hover)
  }

  private func list(_ group: CompanionGroup) -> some View {
    VStack(spacing: 8) {
      if !group.rows.isEmpty { SidebarLeaves(ui: ui, rows: group.rows, selected: store.selection) }
      ForEach(group.branches) { branch in
        VStack(spacing: SidebarMetrics.gap) {
          WorktreeCap(ui: ui, branch: branch)
          if !branch.rows.isEmpty { SidebarLeaves(ui: ui, rows: branch.rows, selected: store.selection) }
        }
        .padding(.leading, 12)
        .overlay(alignment: .leading) {
          RailLine(ui: ui, color: glass.rail(branch.rail, line: true), width: 2).padding(.leading, 4)
        }
      }
    }
  }
}

/// The first line of a popup. A Bot's opens its Main Chat.
// elyx: blocks/icon-rail.elyx#railPopupBotForcass
struct GroupHeading: View {
  let ui: CompanionUI
  let group: CompanionGroup
  /// The Main Chat is open.
  let selected: Bool
  /// The keyboard points at it in a list.
  var active = false
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let isBot = group.id.mode == .bots
    HStack(spacing: 8) {
      if isBot {
        Button {
          ui.select(group.main?.id ?? group.id)
        } label: {
          title
        }.glassControl().help("Main Chat").accessibilityAddTraits(selected ? .isSelected : [])
          .onHover { hovered = $0 }
      } else {
        title
      }
      if group.id.mode == .projects {
        Text(verbatim: String(group.count)).font(CompanionType.micro.regular)
          .foregroundStyle(glass.inkOnGlass)
          .accessibilityLabel(group.count == 1 ? "1 worktree" : "\(group.count) worktrees")
      }
      Button {
        ui.create(group.id)
      } label: {
        Glyph("plus").foregroundStyle(glass.inkOnGlass).frame(width: 24, height: 24)
          .glassBox(glass.hover).highlightOnHover()
      }.glassControl().help(group.id.mode.addition).accessibilityLabel(group.id.mode.addition)
        .saveAnchor("groupAction", in: ui)
    }.padding(.leading, isBot ? 8 : 4).padding(.trailing, isBot ? 4 : 0)
      .frame(height: isBot ? 28 : 24)
      .rowSurface(selected: selected, hovered: active || hovered)
  }

  private var title: some View {
    HStack(spacing: 8) {
      IdentityGlyph(icon: group.header.icon).foregroundStyle(glass.secondary)
      Text(verbatim: group.header.title).font(CompanionType.label.medium).foregroundStyle(glass.primary)
        .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
    }.frame(height: 24).contentShape(Rectangle())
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
    CommandIcons.agent(id).map(CompanionIcon.asset) ?? .asset("chat-bubble")
  }
}
