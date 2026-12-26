import ForcasChatUI
import ForcasCore
import SwiftUI

extension Animation {
  /// Rows that make room for another, and groups that fold.
  static let sidebar = Animation.spring(duration: 0.24, bounce: 0.08)
}

/// The sidebar at its full width.
// elyx: blocks/sidebar.elyx#sidebarBots
struct StandardSidebar: View {
  @ObservedObject var store: CompanionStore
  @ObservedObject var ui: CompanionUI
  var width: CGFloat = CompanionLayout.sidebar

  var body: some View {
    // Every mode has its own list, so a row that is still held never lands in another one.
    // Top chrome and bottom footer float over the scroll view so rows refract through Liquid Glass.
    SidebarList(store: store, ui: ui, width: width).id(store.mode)
      .floatingGlassBar(edge: .top, spacing: 0) {
        SidebarChrome(ui: ui, mode: store.mode, width: width)
      }
      .floatingGlassBar(edge: .bottom, spacing: 0) {
        SidebarFooter(ui: ui, width: width)
      }
      .frame(width: width)
  }
}

/// Bots, projects or hosts with everything below them. Dragging a row changes the order.
// elyx: blocks/sidebar.elyx#sidebarBotsReorder
private struct SidebarList: View {
  @ObservedObject var store: CompanionStore
  @ObservedObject var ui: CompanionUI
  var width: CGFloat = CompanionLayout.sidebar
  @State private var carrier = RowCarrier<CompanionTarget>()
  @GestureState private var isPressed = false
  @Environment(\.pauseActivityAnimation) private var paused
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var spring: Animation? { reduce ? nil : .sidebar }

  private func plan(_ id: CompanionTarget) -> SidebarDrag? {
    SidebarDrag(
      id, in: store.groups, folded: store.collapsed, expandedIdle: store.expandedIdleProjects)
  }

  var body: some View {
    let plan = carrier.held.flatMap { self.plan($0.id) }
    let place = plan.flatMap(carrier.place(in:))
    ScrollViewReader { reader in
      ScrollView {
        list(plan, place)
          // Keep a newly inserted Working ring from starting a second animation during reveal.
          .environment(\.pauseActivityAnimation, paused || ui.sidebarReveal != nil)
          .animation(spring, value: store.collapsed)
          .animation(spring, value: store.expandedIdleProjects)
          .animation(spring, value: store.retention.retained)
          .animation(spring, value: place)
          .frameInCompanion { carrier.listMoved(to: $0.minY) }
          .padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 8)
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .softScrollEdges([.top, .bottom])
        .reclaimEmptyGroupOnBlankClick(ui)
        .overlay(alignment: .topLeading) {
          if let held = carrier.held, let plan { lifted(held, plan) }
        }
        .overlayPreferenceValue(SidebarFrameKey.self) { rows in
          if let request = ui.sidebarReveal, !store.minimal {
            reveal(request, row: rows[request.target], reader: reader)
              .id(request.id).clipped().allowsHitTesting(false).accessibilityHidden(true)
              .onDisappear {
                if ui.sidebarReveal == request { ui.sidebarReveal = nil }
              }
          }
        }
        .onChange(of: store.selection) { _, next in
          guard let next, carrier.held == nil else { return }
          let row =
            store.group.flatMap { group in
              if group.carries(next) { return group.id }
              if group.showsMainRow, group.isMain(next) { return group.mainRow?.id }
              return nil
            } ?? next
          withAnimation(spring) { reader.scrollTo(row) }
        }
        .carriesRows(
          carrier, pressed: isPressed, reader: reader, animation: reduce ? nil : .easeOut(duration: 0.14)
        )
        .onChange(of: carrier.held?.id) { if $1 != nil { ui.show(nil) } }
    }
  }

  @ViewBuilder private func list(_ plan: SidebarDrag?, _ place: Int?) -> some View {
    let groups = plan.flatMap { plan in place.map { plan.arranged(store.groups, at: $0) } } ?? store.groups
    let blocks = ForEach(groups) { group in block(group, plan, place).id(group.id) }
    // A project can have many rows. Bots and hosts are few, and theirs all stay loaded.
    if store.mode == .projects {
      LazyVStack(spacing: SidebarMetrics.gap) { blocks }
    } else {
      VStack(spacing: SidebarMetrics.gap) { blocks }
    }
  }

  private func block(_ group: CompanionGroup, _ plan: SidebarDrag?, _ place: Int?) -> some View {
    let isHeld = carrier.held?.id == group.id
    let expanded = store.isProjectExpanded(group)
    let folded = !expanded
    // An empty list would still take the gap above it, which `SidebarMetrics` does not count.
    let hasBody = !group.rows.isEmpty || group.hasWorktrees
    let showsRows = expanded && !isHeld && hasBody
    let idleExpanded = store.expandedIdleProjects.contains(group.id)
    return VStack(spacing: SidebarMetrics.gap) {
      GroupHeader(ui: ui, group: group, selected: group.carries(store.selection), folded: folded)
        .hiddenAtOnce(isHeld)
        .background { if isHeld { DropSlot() } }
        .highPriorityGesture(drag(group.id))
      if showsRows {
        VStack(spacing: SidebarMetrics.gap) {
          if !group.sidebarRows.isEmpty {
            SidebarLeaves(
              ui: ui, rows: group.sidebarRows, selected: store.selection,
              mainChatID: group.mainRow?.id, groupID: group.id
            )
            .sidebarRail(glass.strong, width: 1, in: ui)
          }
          if !group.branches.isEmpty {
            let branches = arrangedBranches(group.branches, plan: plan, place: place)
            ForEach(branches) { branch in
              worktree(branch, plan: plan, place: place, isIdle: false)
            }
            if !group.idleBranches.isEmpty {
              IdleWorktreesToggle(count: group.idleBranches.count, expanded: idleExpanded) {
                store.toggleIdleWorktrees(for: group.id)
              }.padding(.leading, 28)
              if idleExpanded {
                ForEach(group.idleBranches) { branch in
                  worktree(branch, plan: nil, place: nil, isIdle: true)
                }
              }
            }
          } else if !group.idleBranches.isEmpty {
            ForEach(group.idleBranches) { branch in
              worktree(branch, plan: nil, place: nil, isIdle: true)
            }
          }
        }.transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
      }
    }
  }

  private func arrangedBranches(
    _ branches: [CompanionBranch], plan: SidebarDrag?, place: Int?
  ) -> [CompanionBranch] {
    guard let plan, let place, branches.contains(where: { $0.id == plan.id }) else { return branches }
    return plan.arranged(branches, at: place)
  }

  private func worktree(
    _ branch: CompanionBranch, plan: SidebarDrag?, place: Int?, isIdle: Bool
  ) -> some View {
    WorktreeBranchView(
      store: store, ui: ui, branch: branch, plan: plan, place: place, isIdle: isIdle,
      heldID: carrier.held?.id, drag: drag)
  }

  /// The row itself, above the list. It never leaves the list's own space.
  private func lifted(_ row: RowCarrier<CompanionTarget>.Row, _ plan: SidebarDrag) -> some View {
    let group = store.snapshot.parent(row.id)
    let branch = group?.allWorktrees.first { $0.id == row.id }
    let height = branch == nil ? SidebarMetrics.header : SidebarMetrics.row
    let childIndent = CGFloat(min(branch?.depth ?? 0, 2) * 12)
    return ZStack {
      if let branch {
        WorktreeCap(ui: ui, branch: branch, lifted: true)
          .frame(width: max(80, width - 52 - childIndent))
      } else if let group {
        GroupHeader(ui: ui, group: group, selected: false, folded: true, lifted: true)
          .frame(width: max(108, width - 24))
      }
    }
    .offset(
      x: (branch == nil ? 12 : 40 + childIndent) + (row.isLanding ? 0 : 8),
      y: carrier.offset(in: plan, height: height)
    )
    .allowsHitTesting(false).accessibilityHidden(true)
    .transition(.asymmetric(insertion: .offset(x: -8), removal: .identity))
  }

  private func drag(_ id: CompanionTarget) -> some Gesture {
    carrier.gesture(
      id, pressed: $isPressed,
      .init(ui: ui, animation: spring, plan: plan) { plan, place in
        store.reorder(plan.id, onto: plan.sibling(at: place))
      })
  }

  // MARK: Locating the open chat

  private func reveal(_ request: SidebarReveal, row: CGRect?, reader: ScrollViewProxy) -> some View {
    GeometryReader { proxy in
      if let row {
        let bounds = proxy.frame(in: .named("Companion"))
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(glass.strong).strokeBorder(glass.focus, lineWidth: 1)
          .frame(width: row.width, height: row.height)
          .offset(x: row.minX - bounds.minX, y: row.minY - bounds.minY)
      }
    }
    .onAppear {
      // Lazy groups register their nested IDs only after the parent has been laid out.
      if row == nil, let group = store.group {
        reader.scrollTo(group.id, anchor: .center)
      }
    }
    .task(id: row != nil) {
      if row != nil {
        await Task.yield()
        guard !Task.isCancelled, ui.sidebarReveal == request else { return }
        withAnimation(spring) { reader.scrollTo(request.target, anchor: .center) }
      }
      do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
      guard ui.sidebarReveal == request else { return }
      withAnimation(reduce ? nil : .easeOut(duration: 0.35)) { ui.sidebarReveal = nil }
    }
  }
}

/// Recursive worktree branch container preserving concrete SwiftUI view identity inside LazyVStack.
private struct WorktreeBranchView<Drag: Gesture>: View {
  @ObservedObject var store: CompanionStore
  let ui: CompanionUI
  let branch: CompanionBranch
  let plan: SidebarDrag?
  let place: Int?
  let isIdle: Bool
  let heldID: CompanionTarget?
  let drag: (CompanionTarget) -> Drag
  @Environment(\.glassPalette) private var glass

  private var isHeld: Bool { !isIdle && heldID == branch.id }
  private var isFolded: Bool { !branch.isEmpty && store.collapsed.contains(branch.id) }
  private var isSelected: Bool {
    (isFolded && branch.carries(store.selection)) || store.selection == branch.id
  }

  private var railColor: Color {
    if isHeld { return .clear }
    if isIdle { return glass.strong }
    return branch.depth > 0
      ? glass.rail(branch.rail, line: true).opacity(0.55)
      : glass.rail(branch.rail, line: true)
  }

  private var children: [CompanionBranch] {
    guard let plan, let place, branch.children.contains(where: { $0.id == plan.id }) else {
      return branch.children
    }
    return plan.arranged(branch.children, at: place)
  }

  var body: some View {
    let cap = WorktreeCap(
      ui: ui, branch: branch, folded: isFolded, selected: isSelected, isIdle: isIdle
    ) {
      Task { await store.toggle(branch.id) }
    }
    let stack = VStack(spacing: SidebarMetrics.gap) {
      if isIdle {
        cap
      } else {
        cap
          .hiddenAtOnce(isHeld)
          .frame(height: isHeld ? SidebarMetrics.row : SidebarMetrics.cap)
          .background { if isHeld { DropSlot() } }
          .highPriorityGesture(drag(branch.id))
      }
      if !isHeld, !isFolded {
        if !branch.rows.isEmpty {
          SidebarLeaves(ui: ui, rows: branch.rows, selected: store.selection)
        }
        if !branch.children.isEmpty {
          ForEach(children) { child in
            WorktreeBranchView(
              store: store, ui: ui, branch: child, plan: plan, place: place, isIdle: isIdle,
              heldID: heldID, drag: drag)
          }
        }
      }
    }
    Group {
      if branch.depth == 0 {
        stack.sidebarRail(railColor, width: 2, in: ui)
      } else {
        stack
          .padding(.leading, 12)
          .overlay(alignment: .leading) {
            RailLine(ui: ui, color: railColor, width: 2).padding(.leading, 4)
          }
      }
    }.id(branch.id)
  }
}

/// The sidebar while it is folded to 36 pt. Reused directly by the notch StickyChat panel with
/// `isSticky = true` to hide window-only controls (traffic lights, Usage, Search, and Expand Sidebar).
// elyx: blocks/icon-rail.elyx#iconRailBots
struct MinimalSidebar: View {
  @ObservedObject var store: CompanionStore
  let ui: CompanionUI
  var isSticky = false
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    ScrollView {
      LazyVStack(spacing: 4) {
        ForEach(store.groups) { group in
          RailIcon(ui: ui, group: group, selected: store.group?.id == group.id)
        }
        RailLaunchButton(ui: ui, store: store)
      }.padding(.vertical, 6)
    }
    .scrollIndicators(.never, axes: [.vertical, .horizontal])
    .softScrollEdges(isSticky ? .top : [.top, .bottom])
    .reclaimEmptyGroupOnBlankClick(ui)
    .animation(reduce ? nil : .sidebar, value: store.retention.retained)
    .floatingGlassBar(edge: .top, spacing: 0) {
      VStack(spacing: 4) {
        if !isSticky { TrafficLights(ui: ui, rail: true) }
        ModeStrip(ui: ui, mode: store.mode, rail: true)
      }.padding(.top, isSticky ? 8 : 12).padding(.bottom, 6)
        .glassGroup(spacing: 6)
    }
    .modifier(MinimalSidebarFooter(ui: ui, store: store, isShown: !isSticky))
    .padding(.horizontal, 4)
    .frame(width: CompanionLayout.rail)
  }
}

private struct MinimalSidebarFooter: ViewModifier {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let isShown: Bool

  func body(content: Content) -> some View {
    if isShown {
      content.floatingGlassBar(edge: .bottom, spacing: 0) {
        VStack(spacing: 12) {
          UsageStrip(ui: ui, center: store.subscriptions, rail: true)
          VStack(spacing: 8) {
            GlassIconButton("Quick Jump ⌘K", "search", side: 28, action: ui.quickJump)
              .saveAnchor("search", in: ui)
            GlassIconButton("Expand Sidebar", "sidebar-toggle", side: 28, action: ui.toggleMinimal)
              .saveAnchor("sidebarToggle", in: ui)
          }
        }.padding(.top, 8).padding(.bottom, 12)
          .glassGroup(spacing: 0)
      }
    } else {
      content
    }
  }
}

/// A Bot, project or host on the rail. Its popup opens under the pointer or the keyboard.
private struct RailIcon: View {
  let ui: CompanionUI
  let group: CompanionGroup
  let selected: Bool
  @FocusState private var focused: Bool
  @State private var hovered = false
  @State private var box: CGRect = .zero

  var body: some View {
    let activity = group.header.visibleActivity()
    let name = [group.header.title, activity.label].compactMap { $0 }.joined(separator: " · ")
    Button {
      if group.id.groupKey == nil || group.id.groupKey != ui.store.retention.retained {
        ui.store.sidebarAction()
      }
      if group.id.mode == .bots {
        ui.select(group.main?.id ?? group.id)
      } else {
        ui.hover.enter(group.id, anchor: box, immediate: true)
      }
    } label: {
      SidebarAvatar(row: group.header, size: 18, mark: activity.mark)
        .frame(width: 28, height: 28).rowSurface(selected: selected, hovered: hovered)
        .contentShape(Rectangle())
    }.glassControl().help(name).accessibilityLabel(name)
      .accessibilityAddTraits(selected ? .isSelected : [])
      .focused($focused).onChange(of: focused) { _, active in
        if active, ui.overlay == nil { ui.hover.enter(group.id, anchor: box, immediate: true) }
      }
      .frameInCompanion { value in
        box = value
        ui.hover.updateGroupAnchor(group.id, to: value)
      }.sidebarAnchor(group.id)
      .onHover { inside in
        hovered = inside
        guard ui.overlay == nil else { return }
        if inside { ui.hover.enter(group.id, anchor: box) } else { ui.hover.leave(group.id) }
      }
  }
}

private extension View {
  func reclaimEmptyGroupOnBlankClick(_ ui: CompanionUI) -> some View {
    simultaneousGesture(
      SpatialTapGesture(coordinateSpace: .named("Companion"))
        .onEnded { tap in
          guard ui.store.retention.retained != nil,
            !ui.sidebarTargets.values.contains(where: { $0.contains(tap.location) })
          else { return }
          ui.store.sidebarAction()
        })
  }
}
