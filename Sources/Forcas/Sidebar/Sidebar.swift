import ForcasChatUI
import ForcasCore
import SwiftUI

/// Calculate insertion slots from the unshifted group frames. Moving an expanded bot
/// past a short bot changes its top by the neighbor's height, not its own height.
struct BotDrag {
  let id: CompanionTarget
  let startY: CGFloat
  var translation: CGFloat = 0
  var pointerY: CGFloat = 0

  func offset(in frames: [CompanionTarget: CGRect]) -> CGFloat {
    translation + startY - (frames[id]?.minY ?? startY)
  }

  func destination(in frames: [CompanionTarget: CGRect]) -> CompanionTarget {
    guard let source = frames[id] else { return id }
    let proposed = startY + translation
    var closest = id
    var distance = abs(source.minY - proposed)
    for (target, rect) in frames where target != id && target.mode == .bots {
      let slot = rect.minY < source.minY ? rect.minY : rect.maxY - source.height
      if abs(slot - proposed) < distance {
        closest = target
        distance = abs(slot - proposed)
      }
    }
    return closest
  }

  func displacement(of item: CompanionTarget, destination: CompanionTarget, frames: [CompanionTarget: CGRect])
    -> CGFloat
  {
    guard let source = frames[id], let target = frames[destination], let box = frames[item] else { return 0 }
    if box.minY > source.minY && box.minY <= target.minY { return -(source.height + 4) }
    if box.minY < source.minY && box.minY >= target.minY { return source.height + 4 }
    return 0
  }
}

struct StandardSidebar: View {
  @ObservedObject var store: CompanionStore
  @ObservedObject var ui: CompanionUI
  @Environment(\.pauseActivityAnimation) private var paused
  @State private var drag: BotDrag?
  @GestureState private var dragging = false
  @State private var frames: [CompanionTarget: CGRect] = [:]
  @State private var viewport: CGRect = .zero
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var spring: Animation? { reduce ? nil : .spring(duration: 0.24, bounce: 0.08) }

  var body: some View {
    VStack(spacing: 0) {
      SidebarChrome(ui: ui, mode: store.mode)
      ScrollViewReader { reader in
        ScrollView {
          let destination = drag?.destination(in: frames)
          let list = ForEach(store.groups) { group in
            block(group, destination: destination).id(group.id)
          }
          Group {
            if store.mode == .bots {
              // Keep the gesture owner alive while autoscrolling past its original frame.
              VStack(spacing: 4) { list }
            } else {
              LazyVStack(spacing: 4) { list }
            }
          }
          // Keep a newly inserted Working ring from starting a second animation during reveal.
          .environment(\.pauseActivityAnimation, paused || ui.sidebarReveal != nil)
          .padding(.horizontal, 12).padding(.bottom, 8)
          .animation(spring, value: store.collapsed)
          .animation(spring, value: store.retention.pinned)
          .animation(spring, value: store.retention.retained)
        }.scrollIndicators(.never, axes: [.vertical, .horizontal])
          .reclaimEmptyGroupOnBlankClick(ui)
          .frameInCompanion { viewport = $0 }
          .overlayPreferenceValue(SidebarFrameKey.self) { rows in
            if let request = ui.sidebarReveal, request.target == store.selection, !store.minimal {
              reveal(request, row: rows[request.target], reader: reader)
                .id(request.id).clipped().allowsHitTesting(false).accessibilityHidden(true)
                .onDisappear {
                  if ui.sidebarReveal == request { ui.sidebarReveal = nil }
                }
            }
          }
          .onChange(of: store.selection) { _, next in
            if let next, drag == nil { withAnimation(spring) { reader.scrollTo(next) } }
          }
          .onPreferenceChange(GroupFrameKey.self) { frames = $0 }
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
      JumpButton(ui: ui)
    }.frame(width: CompanionLayout.sidebar)
      .onChange(of: store.mode) { drag = nil }
      .onChange(of: dragging) { _, active in
        if !active && drag != nil { withAnimation(spring) { drag = nil } }
      }
  }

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

  private var scrollEdge: Edge? {
    guard let drag, !viewport.isEmpty else { return nil }
    if drag.pointerY < viewport.minY + 16 { return .top }
    if drag.pointerY > viewport.maxY - 16 { return .bottom }
    return nil
  }

  private func neighbor(at edge: Edge) -> CompanionTarget? {
    if edge == .top {
      return frames.filter { $0.value.minY < viewport.minY - 1 }.max { $0.value.minY < $1.value.minY }?.key
    }
    return frames.filter { $0.value.maxY > viewport.maxY + 1 }.min { $0.value.maxY < $1.value.maxY }?.key
  }

  private func block(_ group: CompanionGroup, destination: CompanionTarget?) -> some View {
    let collapsed = store.collapsed.contains(group.id)
    let moving = drag?.id == group.id
    let offset: CGFloat = {
      guard let drag, let destination else { return 0 }
      return moving
        ? drag.offset(in: frames)
        : drag.displacement(of: group.id, destination: destination, frames: frames)
    }()
    return VStack(spacing: 4) {
      GroupHeader(
        ui: ui, group: group, collapsed: collapsed,
        reorder: group.id.mode == .bots ? reorder(group.id) : nil)
      if !collapsed && (!group.rows.isEmpty || !group.branches.isEmpty) {
        GroupChildren(ui: ui, group: group, selected: store.selection)
          .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
      }
    }
    .glassBox(moving ? glass.overlay : .clear, radius: 10, stroke: moving ? glass.subtle : .clear)
    .shadow(color: moving ? glass.floatingShadow : .clear, radius: 8, y: 4)
    .offset(y: offset)
    .animation(moving ? nil : spring, value: destination)
    .background {
      if moving, let destination, let rect = frames[destination], let source = frames[group.id] {
        let slot = rect.minY < source.minY ? rect.minY - source.minY : rect.maxY - source.maxY
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(glass.strong, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
          .background(glass.hover, in: RoundedRectangle(cornerRadius: 10))
          .offset(y: slot).allowsHitTesting(false)
          .animation(spring, value: destination)
      }
    }
    .background {
      if group.id.mode == .bots {
        GeometryReader { proxy in
          Color.clear.preference(
            key: GroupFrameKey.self, value: [group.id: proxy.frame(in: .named("Companion"))])
        }.allowsHitTesting(false)
      }
    }
    .zIndex(moving ? 1 : 0)
  }

  private func reorder(_ id: CompanionTarget) -> AnyGesture<DragGesture.Value> {
    AnyGesture(
      DragGesture(minimumDistance: 5, coordinateSpace: .named("Companion"))
        .updating($dragging) { _, state, _ in state = true }
        .onChanged { event in
          guard let frame = frames[id] else { return }
          var current = drag ?? BotDrag(id: id, startY: frame.minY)
          current.translation = event.translation.height
          current.pointerY = event.location.y
          drag = current
        }
        .onEnded { _ in
          guard let current = drag, current.id == id else { return }
          let destination = current.destination(in: frames)
          withAnimation(spring) {
            drag = nil
            if id != destination { store.reorderBot(id, before: destination) }
          }
        })
  }
}

private struct GroupFrameKey: PreferenceKey {
  static let defaultValue: [CompanionTarget: CGRect] = [:]
  static func reduce(value: inout [CompanionTarget: CGRect], nextValue: () -> [CompanionTarget: CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}

struct MinimalSidebar: View {
  @ObservedObject var store: CompanionStore
  let ui: CompanionUI
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  var body: some View {
    VStack(spacing: 12) {
      TrafficLights(ui: ui)
      ModeStrip(ui: ui, mode: store.mode, vertical: true)
      Rectangle().fill(glass.subtle).frame(width: 24, height: 1).frame(height: 4)
      ScrollView {
        LazyVStack(spacing: 8) {
          ForEach(store.groups) { group in
            RailIcon(ui: ui, group: group, selected: store.group?.id == group.id)
          }
          IconAction("Add " + store.mode.creationLabel, "plus", side: 32, size: 12, svg: true, action: ui.add)
            .foregroundStyle(glass.tertiary)
            .clipShape(Circle()).overlay {
              Circle().strokeBorder(glass.subtle, lineWidth: 0.5).allowsHitTesting(false)
            }
            // The host picker opens from here in the minimal rail. A second click leaves it open
            // instead of closing it as an outside click and reopening it.
            .saveAnchor("sidebarAdd", in: ui)
        }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .reclaimEmptyGroupOnBlankClick(ui)
        .animation(reduce ? nil : .spring(duration: 0.24, bounce: 0.08), value: store.retention.pinned)
        .animation(reduce ? nil : .spring(duration: 0.24, bounce: 0.08), value: store.retention.retained)
      VStack(spacing: 8) {
        IconAction("Quick Jump", "search", side: 32, size: 16, svg: true, action: ui.quickJump)
          .foregroundStyle(glass.tertiary).help("Quick Jump (⌘K)")
        IconAction(
          "Toggle Minimal Rail", "sidebar-toggle", side: 32, size: 16, svg: true, action: ui.toggleMinimal
        )
        .foregroundStyle(glass.secondary)
      }
    }.padding(.vertical, 12).padding(.horizontal, 4)
      .frame(width: CompanionLayout.rail)
  }
}

private struct RailIcon: View {
  let ui: CompanionUI
  let group: CompanionGroup
  let selected: Bool
  @FocusState private var focused: Bool
  @State private var box: CGRect = .zero
  var body: some View {
    Button {
      if group.id.groupKey == nil || group.id.groupKey != ui.store.retention.retained {
        ui.store.sidebarAction()
      }
      ui.hover.enter(group.id, anchor: box, immediate: true)
    } label: {
      SidebarAvatar(row: group.header, rail: true, selected: selected).highlightOnHover(radius: 10)
    }.glassControl().accessibilityLabel(group.header.title)
      .focused($focused).onChange(of: focused) { _, active in
        if active, ui.overlay == nil { ui.hover.enter(group.id, anchor: box, immediate: true) }
      }
      .frameInCompanion { value in
        box = value
        ui.hover.updateGroupAnchor(group.id, to: value)
      }.sidebarAnchor(group.id)
      .onHover { value in
        guard ui.overlay == nil else { return }
        if value { ui.hover.enter(group.id, anchor: box) } else { ui.hover.leave(group.id) }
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
