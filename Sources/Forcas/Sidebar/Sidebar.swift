import AppKit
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

  var body: some View {
    VStack(spacing: 0) {
      SidebarChrome(ui: ui, mode: store.mode)
      // Every mode has its own list, so a row that is still held never lands in another one.
      SidebarList(store: store, ui: ui).id(store.mode)
      SidebarFooter(ui: ui)
    }.frame(width: CompanionLayout.sidebar)
  }
}

/// A row that the pointer carries. All positions are in the window.
private struct HeldRow: Equatable {
  let id: CompanionTarget
  /// From the top of the row to the pointer.
  let grab: CGFloat
  var pointer: CGFloat
  /// It was let go and glides into its place.
  var isLanding = false
}

/// Bots, projects or hosts with everything below them. Dragging a row changes the order.
// elyx: blocks/sidebar.elyx#sidebarBotsReorder
private struct SidebarList: View {
  @ObservedObject var store: CompanionStore
  @ObservedObject var ui: CompanionUI
  @State private var held: HeldRow?
  /// This press already dropped its row, or Escape gave the row back.
  @State private var isSpent = false
  @GestureState private var isPressed = false
  @State private var viewport: CGRect = .zero
  /// The top of the list, which moves while it scrolls. It only has to redraw the list during a drag.
  @State private var top: CGFloat = 0
  @State private var origin = Origin()
  @Environment(\.pauseActivityAnimation) private var paused
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  private final class Origin { var top: CGFloat = 0 }

  private var spring: Animation? { reduce ? nil : .sidebar }

  private func plan(_ id: CompanionTarget) -> SidebarDrag? {
    SidebarDrag(id, in: store.groups, folded: store.collapsed)
  }

  /// Where the held row would land now. On its way there it already has that place.
  private func place(of row: HeldRow, in plan: SidebarDrag) -> Int {
    row.isLanding ? plan.home : plan.place(at: row.pointer - row.grab - top)
  }

  var body: some View {
    let plan = held.flatMap { self.plan($0.id) }
    let place = held.flatMap { row in plan.map { self.place(of: row, in: $0) } }
    ScrollViewReader { reader in
      ScrollView {
        list(plan, place)
          // Keep a newly inserted Working ring from starting a second animation during reveal.
          .environment(\.pauseActivityAnimation, paused || ui.sidebarReveal != nil)
          .animation(spring, value: store.collapsed)
          .animation(spring, value: store.retention.retained)
          .animation(spring, value: place)
          .frameInCompanion { frame in
            origin.top = frame.minY
            if held != nil { top = frame.minY }
          }
          .padding(.horizontal, 12).padding(.bottom, 8)
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .reclaimEmptyGroupOnBlankClick(ui)
        .frameInCompanion { viewport = $0 }
        .overlay(alignment: .topLeading) {
          if let held, let plan, let place { lifted(held, plan, place) }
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
          guard let next, held == nil else { return }
          let row = store.group.flatMap { $0.carries(next) ? $0.id : nil } ?? next
          withAnimation(spring) { reader.scrollTo(row) }
        }
        .task(id: scrollEdge) {
          while let edge = scrollEdge {
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard !Task.isCancelled, let next = neighbor(at: edge) else { return }
            withAnimation(reduce ? nil : .easeOut(duration: 0.14)) {
              reader.scrollTo(next, anchor: edge == .top ? .top : .bottom)
            }
          }
        }
    }
    .onChange(of: isPressed) { _, pressed in
      guard !pressed else { return }
      isSpent = false
      // The list can unload the row that the gesture belongs to. The window then goes on with it.
      if NSEvent.pressedMouseButtons & 1 == 0 { cancel() }
    }
    .onDisappear { letGo() }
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
    let isHeld = held?.id == group.id
    let folded = store.collapsed.contains(group.id)
    return VStack(spacing: SidebarMetrics.gap) {
      GroupHeader(ui: ui, group: group, selected: group.carries(store.selection), folded: folded)
        .opacity(isHeld ? 0 : 1)
        .background { if isHeld { DropSlot() } }
        .highPriorityGesture(drag(group.id))
      if !folded && !isHeld {
        VStack(spacing: SidebarMetrics.gap) {
          if !group.rows.isEmpty {
            SidebarLeaves(ui: ui, rows: group.rows, selected: store.selection)
              .sidebarRail(glass.strong, width: 1, in: ui)
          }
          let branches = plan.flatMap { plan in place.map { plan.arranged(group.branches, at: $0) } }
          ForEach(branches ?? group.branches) { branch in worktree(branch) }
        }.transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
      }
    }
  }

  @ViewBuilder private func worktree(_ branch: CompanionBranch) -> some View {
    let isHeld = held?.id == branch.id
    VStack(spacing: SidebarMetrics.gap) {
      WorktreeCap(ui: ui, branch: branch)
        .opacity(isHeld ? 0 : 1)
        .frame(height: isHeld ? SidebarMetrics.row : SidebarMetrics.cap)
        .background { if isHeld { DropSlot() } }
        .highPriorityGesture(drag(branch.id))
      if !isHeld, !branch.rows.isEmpty {
        SidebarLeaves(ui: ui, rows: branch.rows, selected: store.selection)
      }
    }.sidebarRail(isHeld ? .clear : glass.rail(branch.rail, line: true), width: 2, in: ui)
      .id(branch.id)
  }

  /// The row itself, above the list. It never leaves the list's own space.
  private func lifted(_ row: HeldRow, _ plan: SidebarDrag, _ place: Int) -> some View {
    let group = store.snapshot.parent(row.id)
    let branch = group?.branches.first { $0.id == row.id }
    let height = branch == nil ? SidebarMetrics.header : SidebarMetrics.row
    let y = row.isLanding ? plan.top(of: place) + top : row.pointer - row.grab
    let limit = max(0, viewport.height - height)
    return ZStack {
      if let branch {
        WorktreeCap(ui: ui, branch: branch, lifted: true).frame(width: 188)
      } else if let group {
        GroupHeader(ui: ui, group: group, selected: false, folded: true, lifted: true).frame(width: 216)
      }
    }
    .offset(
      x: (branch == nil ? 12 : 40) + (row.isLanding ? 0 : 8), y: min(limit, max(0, y - viewport.minY))
    )
    .allowsHitTesting(false).accessibilityHidden(true)
    .transition(.asymmetric(insertion: .offset(x: -8), removal: .identity))
  }

  // MARK: Dragging

  private func drag(_ id: CompanionTarget) -> some Gesture {
    DragGesture(minimumDistance: 5, coordinateSpace: .named("Companion"))
      .updating($isPressed) { _, pressed, _ in pressed = true }
      .onChanged { event in
        if held == nil || held?.isLanding == true { lift(id, at: event.startLocation.y) }
        if held?.id == id { move(to: event.location.y) }
      }
      .onEnded { _ in drop() }
  }

  private func lift(_ id: CompanionTarget, at y: CGFloat) {
    guard !isSpent, let plan = plan(id) else { return }
    ui.show(nil)
    top = origin.top
    withAnimation(spring) { held = HeldRow(id: id, grab: y - top - plan.top(of: plan.home), pointer: y) }
    if ui.rowDrag == nil { NSCursor.closedHand.push() }
    ui.rowDrag = .init(move: { move(to: $0) }, drop: { drop() }, cancel: { cancel() })
  }

  private func move(to y: CGFloat) {
    if held?.isLanding == false { held?.pointer = y }
  }

  private func drop() {
    guard let row = held, !row.isLanding else { return }
    if let plan = plan(row.id) {
      let place = place(of: row, in: plan)
      if place != plan.home { store.reorder(row.id, onto: plan.sibling(at: place)) }
    }
    land(row)
  }

  private func cancel() {
    if let row = held, !row.isLanding { land(row) }
  }

  /// The order is settled. The row glides from the pointer to its place, then its group unfolds.
  private func land(_ row: HeldRow) {
    letGo()
    isSpent = isPressed
    var landing = row
    landing.isLanding = true
    guard let spring else {
      held = nil
      return
    }
    withAnimation(spring, completionCriteria: .logicallyComplete) {
      held = landing
    } completion: {
      if held == landing { withAnimation(spring) { held = nil } }
    }
  }

  private func letGo() {
    guard ui.rowDrag != nil else { return }
    ui.rowDrag = nil
    NSCursor.pop()
  }

  private var scrollEdge: Edge? {
    guard let held, !held.isLanding, !viewport.isEmpty else { return nil }
    if held.pointer < viewport.minY + 16 { return .top }
    if held.pointer > viewport.maxY - 16 { return .bottom }
    return nil
  }

  private func neighbor(at edge: Edge) -> CompanionTarget? {
    guard let held, let plan = plan(held.id) else { return nil }
    let start = viewport.minY - top
    return plan.sibling(
      beyond: start...(start + viewport.height), above: edge == .top, at: place(of: held, in: plan))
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

/// The sidebar while it is folded to 36 pt.
// elyx: blocks/icon-rail.elyx#iconRailBots
struct MinimalSidebar: View {
  @ObservedObject var store: CompanionStore
  let ui: CompanionUI
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    VStack(spacing: 0) {
      TrafficLights(ui: ui, rail: true).padding(.bottom, 4)
      ModeStrip(ui: ui, mode: store.mode, rail: true)
      rule(28, height: 1, room: 8)
      ScrollView {
        LazyVStack(spacing: 4) {
          ForEach(store.groups) { group in
            RailIcon(ui: ui, group: group, selected: store.group?.id == group.id)
          }
          LensButton(store.mode == .term ? "New Terminal" : "New " + store.mode.creationLabel, "plus") {
            ui.add()
          }
          // The host picker opens from here. A second click leaves it to the picker's own toggle.
          .saveAnchor("sidebarAdd", in: ui)
        }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .reclaimEmptyGroupOnBlankClick(ui)
        .animation(reduce ? nil : .sidebar, value: store.retention.retained)
      rule(28, height: 1, room: 8)
      UsageStrip(ui: ui, center: store.subscriptions, rail: true).padding(.bottom, 4)
      rule(16, height: CompanionLayout.hairline, room: 4).padding(.bottom, 4)
      LensButton("Quick Jump ⌘K", "search", action: ui.quickJump).saveAnchor("search", in: ui)
        .padding(.bottom, 4)
      LensButton("Expand Sidebar", "sidebar-toggle", action: ui.toggleMinimal)
        .saveAnchor("sidebarToggle", in: ui)
    }.padding(.vertical, 12).padding(.horizontal, 4)
      .frame(width: CompanionLayout.rail)
  }

  private func rule(_ width: CGFloat, height: CGFloat, room: CGFloat) -> some View {
    Rectangle().fill(glass.strong).frame(width: width, height: height).frame(height: room)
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
