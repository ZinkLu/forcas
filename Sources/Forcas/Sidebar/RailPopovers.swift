import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// What opens beside a row: the popup of a rail icon, and the panel of a +.
struct RailPopovers: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var hover: RailHover
  var isMinimal: Bool? = nil
  var containerSize: CGSize? = nil
  var topInset: CGFloat = 0
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var listHeight: CGFloat = 0

  private var effectiveMinimal: Bool { isMinimal ?? store.minimal }
  private var effectiveSize: CGSize { containerSize ?? ui.companion.size }

  private var entrance: AnyTransition {
    reduce
      ? .opacity
      : .opacity.combined(with: .scale(scale: 0.96, anchor: .leading))
        .combined(with: .offset(x: -6))
  }

  private var activeGroup: CompanionGroup? {
    guard effectiveMinimal, let target = hover.group else { return nil }
    return store.groups.first { $0.id == target.id }
  }

  var body: some View {
    let size = effectiveSize
    ZStack(alignment: .topLeading) {
      if let target = hover.group, let group = activeGroup {
        Beside(
          corner: .init(x: CompanionLayout.rail + 4, y: target.anchor.minY - 8),
          container: size, topInset: topInset
        ) {
          parent(group, container: size)
            .frameInCompanion { frame in
              guard hover.group?.id == group.id else { return }
              hover.groupPanel = frame
            }
            .onHover(perform: hover.inside)
        }
        .transition(entrance)
        .task(id: group.id) {
          if runtime { await store.loadChildren(group.id) }
        }
      }
      if let launch = hover.launch, let draft = ui.drafts[launch.place] {
        Beside(corner: corner(of: launch), container: size, topInset: topInset, room: room(of: draft)) {
          panel(draft, at: launch.place)
            .frameInCompanion { box in
              guard hover.launch?.place == launch.place else { return }
              hover.launchPanel = box
            }
            .onHover(perform: hover.insideLaunch)
        }
        .id(launch.place)
        .transition(entrance)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .animation(reduce ? nil : .sidebar, value: hover.group?.id)
    .animation(reduce ? nil : .sidebar, value: hover.launch?.place)
    .onChange(of: activeGroup?.id) { _, next in
      if next == nil && hover.group != nil { hover.clear() }
    }
    .onChange(of: ui.choices.active) { _, open in
      // The keyboard can open a list too.
      if open != nil { hover.lock() }
    }
  }

  @ViewBuilder private func panel(_ draft: LaunchDraft, at place: LaunchPlace) -> some View {
    switch draft {
    case .task(let form):
      LaunchPanel(ui: ui, store: store, form: form, place: place, isLocked: hover.isLocked)
    case .projects(let draft):
      ProjectsCreatePanel(ui: ui, store: store, draft: draft, place: place, isLocked: hover.isLocked)
    case .session(let menu): SessionPopup(ui: ui, store: store, menu: menu, isLocked: hover.isLocked)
    case .bot(let form): BotCreatePanel(ui: ui, store: store, form: form, isLocked: hover.isLocked)
    case .host:
      SSHHostPicker(
        ui: ui, store: store, isLocked: hover.isLocked,
        maxRows: effectiveSize.height < 480 ? 4 : ChoiceList.limit)
    }
  }

  /// A search shortens the list of hosts, but its field stays where it is.
  private func room(of draft: LaunchDraft) -> CGFloat {
    guard case .host = draft else { return 0 }
    let limit = effectiveSize.height < 480 ? 4 : ChoiceList.limit
    return SSHHostPicker.height(rows: store.quickJump("", hostsOnly: true).count, limit: limit)
  }

  /// Beside a popup it leaves 4 pt. Beside the sidebar it covers the last 8 pt.
  private func corner(of launch: RailHover.Launch) -> CGPoint {
    let anchor = launch.anchor
    let rail = CompanionLayout.rail + 4
    let sidebarEdge = ui.companion.leading - 8
    switch launch.place {
    case .add:
      // Every tab's + creation popover shares the exact same 12 pt padding and anchor alignment.
      guard effectiveMinimal else { return .init(x: sidebarEdge, y: 12) }
      return .init(x: rail, y: anchor.minY - 12)
    case .row:
      guard !effectiveMinimal else {
        return .init(x: hover.group == nil ? rail : hover.groupPanel.maxX + 4, y: anchor.minY - 8)
      }
      // The + stands in the middle of its row.
      let row = ui.sidebarTargets.values.first { $0.contains(.init(x: anchor.midX, y: anchor.midY)) }
      return .init(x: sidebarEdge, y: (row ?? anchor).minY)
    }
  }

  private func parent(_ group: CompanionGroup, container: CGSize) -> some View {
    let maxHeight = min(460, max(120, container.height - topInset - 88))
    return VStack(spacing: 8) {
      GroupHeading(ui: ui, group: group, selected: group.isMain(store.selection))
      if group.hasWorktrees || !group.rows.isEmpty {
        Rectangle().fill(glass.strong).frame(height: 1).frame(height: 4)
        ScrollView {
          list(group).fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              listHeight = $0
            }
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(height: min(maxHeight, max(1, listHeight)))
      }
    }.fixedSize(horizontal: false, vertical: true)
      .padding(12).frame(width: group.id.mode == .projects ? 248 : 224)
      .glassSurface(.hover)
  }

  private func list(_ group: CompanionGroup) -> some View {
    let idleExpanded = store.expandedIdleProjects.contains(group.id)
    return VStack(spacing: 8) {
      if !group.rows.isEmpty { SidebarLeaves(ui: ui, rows: group.rows, selected: store.selection) }
      if !group.branches.isEmpty {
        ForEach(group.branches) { branch in railBranch(branch, isIdle: false) }
        if !group.idleBranches.isEmpty {
          VStack(spacing: SidebarMetrics.gap) {
            IdleWorktreesToggle(count: group.idleBranches.count, expanded: idleExpanded) {
              store.toggleIdleWorktrees(for: group.id)
            }.padding(.leading, 12)
            if idleExpanded {
              ForEach(group.idleBranches) { branch in railBranch(branch, isIdle: true) }
            }
          }
        }
      } else if !group.idleBranches.isEmpty {
        ForEach(group.idleBranches) { branch in railBranch(branch, isIdle: true) }
      }
    }
  }

  private func railBranch(_ branch: CompanionBranch, isIdle: Bool) -> some View {
    RailWorktreeBranchView(store: store, ui: ui, branch: branch, isIdle: isIdle)
  }
}

/// Recursive worktree branch row inside the compact 36 pt rail project popover.
private struct RailWorktreeBranchView: View {
  @ObservedObject var store: CompanionStore
  let ui: CompanionUI
  let branch: CompanionBranch
  let isIdle: Bool
  @Environment(\.glassPalette) private var glass

  private var isFolded: Bool { !branch.isEmpty && store.collapsed.contains(branch.id) }
  private var isSelected: Bool {
    (isFolded && branch.carries(store.selection)) || store.selection == branch.id
  }

  private var railColor: Color {
    if isIdle { return glass.strong }
    return branch.depth > 0
      ? glass.rail(branch.rail, line: true).opacity(0.55)
      : glass.rail(branch.rail, line: true)
  }

  var body: some View {
    VStack(spacing: SidebarMetrics.gap) {
      WorktreeCap(
        ui: ui, branch: branch, folded: isFolded, selected: isSelected, isIdle: isIdle
      ) {
        Task { await store.toggle(branch.id) }
      }
      if !isFolded {
        if !branch.rows.isEmpty {
          SidebarLeaves(ui: ui, rows: branch.rows, selected: store.selection)
        }
        if !branch.children.isEmpty {
          ForEach(branch.children) { child in
            RailWorktreeBranchView(store: store, ui: ui, branch: child, isIdle: isIdle)
          }
        }
      }
    }
    .padding(.leading, 12)
    .overlay(alignment: .leading) {
      RailLine(ui: ui, color: railColor, width: 2).padding(.leading, 4)
    }
  }
}

/// Puts a panel at a corner, and keeps it 8 pt inside the container whatever its size.
private struct Beside: Layout {
  let corner: CGPoint
  let container: CGSize
  var topInset: CGFloat = 0
  /// It is placed as if it were at least this high.
  var room: CGFloat = 0

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    container
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let minTop = topInset + 8
    for panel in subviews {
      let size = panel.sizeThatFits(.unspecified)
      let maxTop = max(minTop, container.height - 8 - max(room, size.height))
      let top = floor(max(minTop, min(maxTop, corner.y)))
      let left = floor(max(8, min(container.width - 8 - size.width, corner.x)))
      panel.place(at: .init(x: bounds.minX + left, y: bounds.minY + top), proposal: .init(size))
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
      if group.id.mode == .projects, group.count > 0 {
        Text(verbatim: String(group.count)).font(CompanionType.micro.regular)
          .foregroundStyle(glass.inkOnGlass)
          .accessibilityLabel(group.count == 1 ? "1 worktree" : "\(group.count) worktrees")
      }
      LaunchButton(
        ui: ui, target: group.id, label: group.id.mode.addition, lit: true, tint: glass.inkOnGlass,
        anchorName: "groupAction")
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
    default: OrcaAgentName.label(id)
    }
  }
  static func icon(_ id: String) -> CompanionIcon {
    .harness(id)
  }
}
