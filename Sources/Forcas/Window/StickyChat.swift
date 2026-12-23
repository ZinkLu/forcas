import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// The small panel that unfolds from the notch: the rail, chat-switcher popovers, active chat, and quick
/// reply. Everything else is behind Expand.
// elyx: blocks/notch-dock.elyx#stickyPanel
struct StickyChat: View {
  /// The black strip beside the camera housing. It has the switcher pill and Expand in place of the header.
  struct Band: Equatable {
    let height: CGFloat
    let housing: CGFloat
  }

  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var session: ForcasStore
  var band: Band?
  /// The panel stands still. Until then nothing here takes the keyboard.
  var ready = true
  @Environment(\.glassPalette) private var glass
  @Environment(\.effectiveGlassTier) private var tier
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    GeometryReader { proxy in
      let size = proxy.size
      VStack(spacing: 0) {
        if let band { StickyBand(ui: ui, store: store, band: band) }
        HStack(spacing: 0) {
          StickyRail(ui: ui, store: store)
          VStack(spacing: 0) {
            if band == nil {
              StickyHeader(ui: ui, store: store)
                .modifier(TerminalHeader(terminal: session.terminal, isOn: store.showsTerminal))
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
              .overlay(alignment: .top) { problem }
          }
          .background(tier == .solid ? glass.ink(0xFFFFFF, 0x13151A) : .clear)
          .overlay(alignment: .leading) {
            Rectangle().fill(glass.increased ? glass.strong : glass.hairline)
              .frame(width: glass.increased ? 1 : CompanionLayout.hairline)
              .allowsHitTesting(false)
          }
        }
      }
      .overlay {
        StickyPopovers(
          ui: ui, store: store, hover: ui.hover, size: size, topInset: band?.height ?? 0)
      }
    }
    .coordinateSpace(name: "Companion")
    .onContinuousHover(coordinateSpace: .named("Companion")) { phase in
      switch phase {
      case .active(let point):
        if ui.hover.group != nil || ui.hover.launch != nil { ui.hover.track(point) }
      case .ended:
        ui.hover.track(.init(x: -100, y: -100))
      }
    }
    .onChange(of: store.mode) { ui.hover.clear() }
    .font(CompanionType.body.regular).focusEffectDisabled().tint(glass.accent)
    .onChange(of: scheme, initial: true) { store.terminalMode = scheme == .dark ? .dark : .light }
  }

  @ViewBuilder private var content: some View {
    if store.showsTerminal {
      ShownTerminal(ui: ui, store: store, session: session, watches: true)
    } else if let id = store.shownSession, id == session.activeSessionId {
      SessionChat(ui: ui, session: session, draft: session.activeDraft, isCompact: true, isReady: ready)
        .id(SurfaceID(store))
    } else if !session.connectionStatus.isConnected {
      note(session.connectionStatus.badgeText)
    } else if let problem = session.lastErrorMessage {
      note(problem)
    } else if store.shownSession != nil || store.selection?.isLeaf == true {
      ProgressView().controlSize(.small)
    } else {
      note("No Chat Selected")
    }
  }

  private func note(_ text: String) -> some View {
    Text(verbatim: text).font(CompanionType.label.regular).foregroundStyle(glass.secondary)
      .multilineTextAlignment(.center).lineLimit(3).padding(16)
  }

  @ViewBuilder private var problem: some View {
    if let issue = store.error {
      HStack(spacing: 8) {
        Text(verbatim: issue).font(CompanionType.caption.regular).foregroundStyle(glass.primary).lineLimit(2)
        IconAction("Dismiss", "x-close", side: 20, size: 12, svg: true) { store.error = nil }
      }.padding(.horizontal, 12).frame(minHeight: 32).panelSurface().padding(8)
    }
  }
}

/// The chat's title, used in the drag preview.
struct PanelTitle: View {
  @ObservedObject var store: CompanionStore
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      if let agent = store.panelAgent {
        IdentityGlyph(icon: AgentLabel.icon(agent)).foregroundStyle(glass.agent)
      }
      Text(verbatim: store.panelTitle).font(CompanionType.label.medium).foregroundStyle(glass.secondary)
        .lineLimit(1).truncationMode(.tail)
    }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
  }
}

/// Leaves the Worker for the chat that started it.
private struct StickyBack: View {
  let store: CompanionStore
  var onBlack = false

  var body: some View {
    if onBlack {
      IconAction("Back to Chat", "arrow-left", side: 20, size: 12, svg: true) {
        Task { await store.closeWorker() }
      }
    } else {
      GlassIconButton("Back to Chat", "arrow-left", side: 26, iconSize: 12) {
        Task { await store.closeWorker() }
      }
    }
  }
}

/// Interactive title capsule that opens the chat-switcher popover for the active Bot, Project, or Host.
private struct StickyTitleSwitcher: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  var onBlack = false
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  private var isOpen: Bool { ui.overlay == .sessionList }

  private var helpText: String {
    switch store.group?.id.mode ?? store.mode {
    case .bots: "Switch Chat"
    case .projects: "Switch Session"
    case .term: "Switch Terminal"
    }
  }

  var body: some View {
    Group {
      if onBlack {
        Button {
          ui.toggle(.sessionList)
        } label: {
          label.frame(height: 22)
            .background(.white.opacity(isOpen ? 0.22 : hovered ? 0.16 : 0.10), in: Capsule())
            .contentShape(Capsule())
        }.glassControl()
      } else {
        Button {
          ui.toggle(.sessionList)
        } label: {
          label.frame(height: 26)
            .background(
              isOpen ? glass.glassSegmentSelected : hovered ? glass.glassSegmentHover : .clear,
              in: Capsule()
            )
            .contentShape(Capsule())
        }
        .liquidGlassControl()
        .liquidGlass(in: Capsule(), interactive: true)
      }
    }
    .onHover { hovered = $0 }
    .saveAnchor("sessions", in: ui)
    .help(helpText)
    .accessibilityLabel(helpText)
    .accessibilityValue(store.panelTitle)
  }

  private var label: some View {
    HStack(spacing: 6) {
      if let agent = store.panelAgent, store.workerView != nil || store.group?.id.mode == .projects {
        IdentityGlyph(icon: AgentLabel.icon(agent)).foregroundStyle(glass.agent)
      } else if let group = store.group {
        if group.id.mode == .term {
          IdentityGlyph(icon: group.header.icon).foregroundStyle(glass.secondary)
        } else {
          Avatar(row: group.header, size: onBlack ? 14 : 16)
        }
      }
      if !onBlack, store.workerView == nil, let group = store.group, group.id.mode == .bots {
        Text(verbatim: group.header.title)
          .font(CompanionType.caption.medium)
          .foregroundStyle(glass.secondary)
          .lineLimit(1).truncationMode(.tail)
        Text(verbatim: "·")
          .font(CompanionType.caption.regular)
          .foregroundStyle(glass.tertiary)
      }
      Text(verbatim: store.panelTitle)
        .font(onBlack ? CompanionType.caption.medium : CompanionType.label.medium)
        .foregroundStyle(glass.primary)
        .lineLimit(1).truncationMode(.tail)
        .layoutPriority(1)
      Glyph("chevron-down", size: 10)
        .foregroundStyle(isOpen || hovered ? glass.primary : glass.tertiary)
        .rotationEffect(.degrees(isOpen ? 180 : 0))
    }
    .padding(.leading, 6).padding(.trailing, 8)
  }
}

// elyx: blocks/notch-dock.elyx#stickyHeader
private struct StickyHeader: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      HStack(spacing: 6) {
        if store.workerView != nil { StickyBack(store: store) }
        StickyTitleSwitcher(ui: ui, store: store)
      }.frame(maxWidth: .infinity, alignment: .leading)
      ExpandButton(ui: ui)
    }
    .glassGroup(spacing: 8)
    .padding(.leading, store.workerView == nil ? 12 : 8)
    .padding(.trailing, 8)
    .frame(height: 40)
    .overlay(alignment: .bottom) {
      Rectangle().fill(glass.increased ? glass.strong : glass.hairline)
        .frame(height: CompanionLayout.hairline)
        .allowsHitTesting(false)
    }
  }
}

/// Always dark, like the housing. A click beside the switcher pill and Expand folds the panel.
// elyx: blocks/notch-dock.elyx#stickyHardware
private struct StickyBand: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let band: StickyChat.Band

  var body: some View {
    HStack(spacing: 0) {
      HStack(spacing: 4) {
        if store.workerView != nil { StickyBack(store: store, onBlack: true) }
        StickyTitleSwitcher(ui: ui, store: store, onBlack: true)
      }.padding(.leading, 10).padding(.trailing, 8).frame(maxWidth: .infinity, alignment: .leading)
      Color.clear.frame(width: band.housing)
      ExpandButton(ui: ui, onBlack: true).padding(.trailing, 10).padding(.leading, 8)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .frame(height: band.height)
    .background(.black)
    .contentShape(Rectangle())
    .onTapGesture { ui.onSticky() }
    .environment(\.colorScheme, .dark)
  }
}

/// Opens the window on the same chat.
// elyx: blocks/notch-dock.elyx#expandButton
struct ExpandButton: View {
  let ui: CompanionUI
  var onBlack = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Group {
      if onBlack {
        Button {
          ui.onExpand()
        } label: {
          label.frame(height: 22).background(.white.opacity(0.12), in: Capsule())
        }.glassControl()
      } else {
        Button {
          ui.onExpand()
        } label: {
          label.frame(height: 26).contentShape(Capsule())
        }.liquidGlassControl().liquidGlass(in: Capsule(), interactive: true)
      }
    }.fixedSize().help("Open Window ⌘O").accessibilityLabel("Expand")
  }

  private var label: some View {
    HStack(spacing: 4) {
      Glyph("move-diagonal")
      Text("Expand").font(CompanionType.caption.medium).fixedSize()
    }.foregroundStyle(glass.primary).padding(.leading, 8).padding(.trailing, 10)
  }
}

/// The three modes and their avatars. Hovering or clicking any Bot, Project, or Host icon opens a
/// cascading chat-switcher popover so any specific chat can be selected directly.
// elyx: blocks/notch-dock.elyx#stickyRail
private struct StickyRail: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(spacing: 0) {
      ModeStrip(ui: ui, mode: store.mode, rail: true)
      Rectangle().fill(glass.increased ? glass.strong : glass.subtle)
        .frame(width: 24, height: CompanionLayout.hairline).frame(height: 10)
      FadingScroll(axis: .vertical, leading: 18, trailing: 18) {
        VStack(spacing: 4) {
          ForEach(store.snapshot.railGroups(store.mode)) { group in
            StickyRailItem(ui: ui, group: group, selected: store.group?.id == group.id)
          }
        }.frame(width: CompanionLayout.rail).padding(.bottom, 8)
      }
    }.padding(.top, 8).frame(width: CompanionLayout.rail).frame(maxHeight: .infinity, alignment: .top)
  }
}

private struct StickyRailItem: View {
  let ui: CompanionUI
  let group: CompanionGroup
  let selected: Bool
  @ObservedObject private var hover: RailHover
  @State private var hovered = false
  @State private var box: CGRect = .zero

  init(ui: CompanionUI, group: CompanionGroup, selected: Bool) {
    self.ui = ui
    self.group = group
    self.selected = selected
    hover = ui.hover
  }

  private var isPopoverOpen: Bool { hover.group?.id == group.id }

  var body: some View {
    let activity = group.header.visibleActivity()
    let name = [group.header.title, activity.label].compactMap { $0 }.joined(separator: " · ")
    Button {
      if ui.overlay != nil { ui.show(nil) }
      ui.hover.togglePinned(group.id, anchor: box)
    } label: {
      SidebarAvatar(row: group.header, size: 18, mark: activity.mark)
        .frame(width: 28, height: 28)
        .rowSurface(selected: selected, hovered: hovered || isPopoverOpen)
        .contentShape(Rectangle())
    }
    .glassControl()
    .frameInCompanion { value in
      box = value
      ui.hover.updateGroupAnchor(group.id, to: value)
    }
    .onHover { inside in
      hovered = inside
      guard ui.overlay == nil else { return }
      if inside { ui.hover.enter(group.id, anchor: box) } else { ui.hover.leave(group.id) }
    }
    .help(name)
    .accessibilityLabel(Text(verbatim: name))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

// MARK: - Chat Switcher Popovers

/// Hosts the header chat-switcher popover (`.sessionList`) and the 36 pt icon-rail cascading popover
/// (`hover.group`) inside StickyChat, clamped to the floating panel so popovers are never clipped.
private struct StickyPopovers: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var hover: RailHover
  let size: CGSize
  let topInset: CGFloat
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var railGroup: CompanionGroup? {
    guard let target = hover.group else { return nil }
    return store.snapshot.groups(target.id.mode).first { $0.id == target.id }
      ?? store.groups.first { $0.id == target.id }
  }

  private var headerEntrance: AnyTransition {
    reduce ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
  }

  private var railEntrance: AnyTransition {
    reduce
      ? .opacity
      : .opacity.combined(with: .scale(scale: 0.96, anchor: .leading)).combined(with: .offset(x: -6))
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      if ui.overlay == .sessionList {
        let top = max(topInset + 4, (ui.anchors["sessions"]?.maxY ?? (topInset + 36)) + 4)
        let width: CGFloat = 256
        let desiredX = ui.anchors["sessions"]?.minX ?? (CompanionLayout.rail + 12)
        let x = floor(max(CompanionLayout.rail + 6, min(size.width - 8 - width, desiredX)))
        let maxListHeight = max(120, size.height - top - 64)
        StickyHeaderSwitcherPopover(ui: ui, store: store, width: width, maxListHeight: maxListHeight)
          .frameInCompanion { frame in
            guard ui.overlay == .sessionList else { return }
            ui.overlayFrame = frame
          }
          .offset(x: x, y: top)
          .transition(headerEntrance)
      } else if let target = hover.group, let group = railGroup {
        let width: CGFloat = group.id.mode == .projects ? 256 : 240
        let minTop = topInset + 8
        let maxListHeight = max(120, size.height - minTop - 68)
        StickyClampedBeside(
          x: CompanionLayout.rail + 4,
          preferredTop: target.anchor.minY - 8,
          minTop: minTop,
          container: size
        ) {
          StickyGroupChatList(
            ui: ui, store: store, group: group, width: width, maxListHeight: maxListHeight,
            bindsKeys: hover.isGroupPinned, overlayOwner: nil
          )
          .frameInCompanion { frame in
            guard hover.group?.id == group.id else { return }
            hover.groupPanel = frame
          }
          .onHover(perform: hover.inside)
        }
        .transition(railEntrance)
      }
    }
    .frame(width: size.width, height: size.height, alignment: .topLeading)
    .animation(reduce ? nil : .sidebar, value: ui.overlay == .sessionList)
    .animation(reduce ? nil : .sidebar, value: hover.group?.id)
    .onChange(of: railGroup?.id) { _, next in
      if next == nil && hover.group != nil { hover.clear() }
    }
  }
}

/// Top header switcher popover: shows the active group's full chat/session list, or all available groups
/// in the current mode if no group is currently selected.
private struct StickyHeaderSwitcherPopover: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let width: CGFloat
  let maxListHeight: CGFloat
  @State private var allListHeight: CGFloat = 0
  @Environment(\.glassPalette) private var glass

  var body: some View {
    if let group = store.group {
      StickyGroupChatList(
        ui: ui, store: store, group: group, width: width, maxListHeight: maxListHeight,
        bindsKeys: true, overlayOwner: .sessionList
      )
    } else {
      let groups = store.snapshot.railGroups(store.mode)
      VStack(alignment: .leading, spacing: 6) {
        if groups.isEmpty {
          Text("No Chats Available")
            .font(CompanionType.caption.regular)
            .foregroundStyle(glass.secondary)
            .padding(.horizontal, 8).frame(height: 28)
        } else {
          ScrollView {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(groups) { group in
                VStack(alignment: .leading, spacing: SidebarMetrics.gap) {
                  HStack(spacing: 6) {
                    Avatar(row: group.header, size: 16)
                    Text(verbatim: group.header.title)
                      .font(CompanionType.caption.medium)
                      .foregroundStyle(glass.secondary)
                      .lineLimit(1).truncationMode(.tail)
                  }.padding(.horizontal, 6)
                  if let main = group.main {
                    StickyMainChatRow(
                      title: "Main Chat",
                      activity: main.visibleActivity(selected: store.selection == main.id),
                      selected: store.selection == main.id,
                      active: false
                    ) { ui.select(main.id) }
                  } else if group.id.mode == .bots {
                    StickyMainChatRow(
                      title: "Main Chat",
                      activity: group.header.visibleActivity(selected: store.selection == group.id),
                      selected: store.selection == group.id,
                      active: false
                    ) { ui.select(group.id) }
                  }
                  ForEach(group.leaves) { row in
                    SidebarLeaf(ui: ui, row: row, selected: store.selection == row.id)
                  }
                }
              }
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              allListHeight = $0
            }
          }
          .scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(height: min(maxListHeight, max(SidebarMetrics.row, allListHeight)))
        }
      }
      .padding(8)
      .frame(width: width)
      .stickyPopoverSurface()
    }
  }
}

/// Shared chat/session/terminal list for both the header switcher and the 36 pt rail cascading popover.
/// Lists Main Chat + all side chats for Bots, worktree-grouped chats for Projects, and terminals for Hosts.
private struct StickyGroupChatList: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let group: CompanionGroup
  let width: CGFloat
  let maxListHeight: CGFloat
  let bindsKeys: Bool
  let overlayOwner: CompanionOverlay?
  @State private var cursor = SessionCursor()
  @State private var keyboardPointer: CGPoint?
  @State private var listHeight: CGFloat = 0
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime

  /// Always reads from the live snapshot so newly fetched chats appear immediately.
  private var liveGroup: CompanionGroup {
    store.snapshot.groups(group.id.mode).first { $0.id == group.id } ?? group
  }

  private var targets: [CompanionTarget] {
    let current = liveGroup
    var items: [CompanionTarget] = []
    if current.id.mode == .bots {
      items.append(current.main?.id ?? current.id)
    }
    items.append(contentsOf: current.leaves.map(\.id))
    return items
  }

  var body: some View {
    let current = liveGroup
    let selection = store.selection
    let rows = targets
    let active = bindsKeys ? cursor.current(in: rows, selected: selection) : nil
    VStack(spacing: 6) {
      header(current)
      Rectangle().fill(glass.increased ? glass.strong : glass.subtle)
        .frame(height: CompanionLayout.hairline)
      if current.id.mode == .bots || !current.leaves.isEmpty {
        ScrollViewReader { proxy in
          ScrollView {
            list(current, selection: selection, active: active)
              .fixedSize(horizontal: false, vertical: true)
              .onGeometryChange(for: CGFloat.self) {
                $0.size.height
              } action: {
                listHeight = $0
              }
          }
          .scrollIndicators(.never, axes: [.vertical, .horizontal])
          .frame(height: min(maxListHeight, max(SidebarMetrics.row, listHeight)))
          .onAppear {
            if let selection, rows.contains(selection) { proxy.scrollTo(selection) }
          }
          .onChange(of: cursor) { _, next in
            if keyboardPointer != nil, let id = next.id { proxy.scrollTo(id) }
          }
        }
      } else {
        Text(emptyLabel(for: current.id.mode))
          .font(CompanionType.caption.regular)
          .foregroundStyle(glass.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 8)
          .frame(height: SidebarMetrics.row)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(8)
    .frame(width: width)
    .stickyPopoverSurface()
    .task(id: group.id) {
      if runtime { await store.loadChildren(group.id) }
    }
    .onChange(of: group.id) { _, _ in
      cursor = SessionCursor()
    }
    .onChange(of: bindsKeys, initial: true) { _, shouldBind in
      if shouldBind { installKeys() }
    }
    .onDisappear {
      if let overlayOwner, ui.overlay != overlayOwner { return }
      if overlayOwner == nil, ui.hover.group?.id != group.id { return }
      ui.onNavigate = nil
      ui.onConfirm = nil
    }
  }

  private func header(_ current: CompanionGroup) -> some View {
    HStack(spacing: 8) {
      if current.id.mode == .term {
        IdentityGlyph(icon: current.header.icon).foregroundStyle(glass.secondary)
      } else {
        Avatar(row: current.header, size: 18)
      }
      Text(verbatim: current.header.title)
        .font(CompanionType.label.medium)
        .foregroundStyle(glass.primary)
        .lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      if current.id.mode == .projects {
        Text(verbatim: String(current.count))
          .font(CompanionType.micro.regular)
          .foregroundStyle(glass.inkOnGlass)
          .accessibilityLabel(current.count == 1 ? "1 worktree" : "\(current.count) worktrees")
      }
      if current.id.mode == .bots {
        RowButton("New Chat", "plus", lit: true, tint: glass.secondary) {
          ui.startChat(in: current.id)
        }
      } else if current.id.mode == .term {
        RowButton("New Terminal", "plus", lit: true, tint: glass.secondary) {
          ui.create(current.id)
        }
      }
    }
    .padding(.leading, 4).padding(.trailing, 2)
    .frame(height: 26)
  }

  @ViewBuilder
  private func list(
    _ current: CompanionGroup, selection: CompanionTarget?, active: CompanionTarget?
  ) -> some View {
    VStack(spacing: SidebarMetrics.gap) {
      if current.id.mode == .bots {
        let mainTarget = current.main?.id ?? current.id
        let isMainSelected = current.carries(selection)
        let mainActivity = (current.main ?? current.header).visibleActivity(selected: isMainSelected)
        StickyMainChatRow(
          title: "Main Chat",
          activity: mainActivity,
          selected: isMainSelected,
          active: active == mainTarget
        ) {
          ui.select(mainTarget)
        }
        .id(mainTarget)
        .onContinuousHover(coordinateSpace: .global) { phase in
          trackHover(phase, target: mainTarget)
        }
      }
      if !current.rows.isEmpty {
        ForEach(current.rows) { row in
          leafRow(row, selection: selection, active: active)
        }
      }
      ForEach(current.branches) { branch in
        VStack(alignment: .leading, spacing: SidebarMetrics.gap) {
          HStack(spacing: 6) {
            Circle().fill(glass.rail(branch.rail, line: true)).frame(width: 6, height: 6)
            Text(verbatim: branch.title)
              .font(CompanionType.micro.mono)
              .foregroundStyle(glass.inkGlassCaption)
              .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            TagWidth(limit: 68) { HostTag(title: branch.host) }
          }
          .padding(.horizontal, 6)
          .frame(height: 20)
          if !branch.rows.isEmpty {
            VStack(spacing: SidebarMetrics.gap) {
              ForEach(branch.rows) { row in
                leafRow(row, selection: selection, active: active)
              }
            }
            .padding(.leading, 10)
            .overlay(alignment: .leading) {
              RoundedRectangle(cornerRadius: 1)
                .fill(glass.rail(branch.rail, line: true))
                .frame(width: 2)
                .padding(.leading, 3)
                .allowsHitTesting(false)
            }
          }
        }
      }
    }
  }

  private func leafRow(
    _ row: CompanionRow, selection: CompanionTarget?, active: CompanionTarget?
  ) -> some View {
    SidebarLeaf(
      ui: ui, row: row, selected: selection == row.id, active: bindsKeys ? (active == row.id) : nil
    )
    .id(row.id)
    .onContinuousHover(coordinateSpace: .global) { phase in
      trackHover(phase, target: row.id)
    }
  }

  private func trackHover(_ phase: HoverPhase, target: CompanionTarget) {
    guard bindsKeys, case .active = phase, keyboardPointer != NSEvent.mouseLocation, cursor.id != target
    else { return }
    keyboardPointer = nil
    cursor.id = target
  }

  private func installKeys() {
    ui.onNavigate = { step in
      keyboardPointer = NSEvent.mouseLocation
      cursor.move(step, in: targets, selected: store.selection)
    }
    ui.onConfirm = {
      if let target = cursor.current(in: targets, selected: store.selection) { ui.select(target) }
    }
  }

  private func emptyLabel(for mode: CompanionMode) -> String {
    switch mode {
    case .bots: "No Chats"
    case .projects: "No Sessions"
    case .term: "No Terminals"
    }
  }
}

/// Selectable row for a Bot's Main Chat inside StickyChat switchers.
private struct StickyMainChatRow: View {
  let title: String
  let activity: CompanionActivity
  let selected: Bool
  let active: Bool
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: action) {
      HStack(spacing: 8) {
        Glyph("chat-bubble")
          .foregroundStyle(
            selected ? glass.accent : activity == .unread ? glass.secondary : glass.tertiary)
        Text(verbatim: title)
          .font(
            selected || activity.emphasized ? CompanionType.caption.medium : CompanionType.caption.regular
          )
          .foregroundStyle(selected || activity != .idle ? glass.primary : glass.secondary)
          .lineLimit(1).truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
        if activity != .idle {
          ActivityDot(activity.mark)
        }
      }
      .padding(.horizontal, 8)
      .frame(height: SidebarMetrics.row)
      .rowSurface(selected: selected, hovered: active || hovered, inPanel: true)
      .contentShape(Rectangle())
    }
    .glassControl()
    .onHover { hovered = $0 }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// Places a rail popover beside the 36 pt icon rail and clamps it strictly inside StickyChat bounds.
private struct StickyClampedBeside: Layout {
  let x: CGFloat
  let preferredTop: CGFloat
  let minTop: CGFloat
  let container: CGSize

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    container
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      let maxTop = max(minTop, container.height - 8 - size.height)
      let top = floor(max(minTop, min(maxTop, preferredTop)))
      let left = floor(min(x, max(8, container.width - 8 - size.width)))
      subview.place(at: .init(x: bounds.minX + left, y: bounds.minY + top), proposal: .init(size))
    }
  }
}

private struct StickyPopoverSurface: ViewModifier {
  @Environment(\.glassPalette) private var glass

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
    content
      .clipShape(shape)
      .contentShape(shape)
      .background { Color.clear.contentShape(shape).onTapGesture {} }
      .liquidGlass(in: shape, interactive: false, fallback: .panel)
      .shadow(color: glass.panelShadow, radius: 12, y: 6)
      .focusEffectDisabled()
  }
}

private extension View {
  /// System-native Liquid Glass surface for StickyChat floating popovers.
  func stickyPopoverSurface() -> some View {
    modifier(StickyPopoverSurface())
  }
}
