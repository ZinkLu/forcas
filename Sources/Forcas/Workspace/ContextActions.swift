import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI

/// What a right click on a row of the sidebar offers.
// elyx: blocks/sidebar.elyx#rowContextPopover
struct ContextActions: View {
  let ui: CompanionUI
  let target: CompanionTarget

  static let width: CGFloat = 176

  static func height(for target: CompanionTarget, canRename: Bool = false) -> CGFloat {
    16 + 28 + (target.mode == .projects ? 32 : 0) + (target.isLeaf ? 40 : 0)
      + (target.botHeader == target ? 72 : 0) + (canRename ? 32 : 0)
  }

  private var parent: CompanionTarget {
    switch target {
    case .worktree(let source, let key, _): .worktree(source: source, key: key, tab: nil)
    case .bot(let source, let bot, _): .bot(source: source, bot: bot, chat: nil)
    case .terminal(let host, _): .host(host)
    default: target
    }
  }

  var body: some View {
    let parent = parent
    VStack(spacing: 4) {
      switch parent.mode {
      case .bots:
        ContextRow(title: "New Chat", icon: "plus", isMain: true) { ui.startChat(in: parent) }
        if target == parent {
          ContextRow(title: "Change Avatar…", icon: "pencil") { ui.manageBot(parent) }
          PanelRule(width: 1)
          ContextRow(title: "Delete Bot…", icon: "trash", isDestructive: true) {
            ui.manageBot(parent, deleting: true)
          }
        }
      case .projects:
        ContextRow(title: "New Session", icon: "plus", isMain: true) { ui.create(parent) }
        ContextRow(title: "New Worktree", icon: "branch") { ui.create(parent, worktree: true) }
      case .term: ContextRow(title: "New Terminal", icon: "plus", isMain: true) { ui.create(parent) }
      }
      if target.isLeaf {
        if let item = ui.store.renameItem(for: target) {
          ContextRow(title: "Rename…", icon: "pencil") { ui.show(.rename(RenameForm(item))) }
            .disabled(ui.store.busy)
        }
        PanelRule(width: 1)
        ContextRow(
          title: target.isTerminal ? "Close Terminal" : "Close Chat", icon: "x-close", isDestructive: true
        ) {
          ui.show(nil)
          ui.close(target)
        }
      }
    }.padding(8).frame(width: Self.width).panelSurface()
  }
}

/// One line of a menu at the pointer.
struct ContextRow: View {
  let title: String
  let icon: String
  var isMain = false
  var isDestructive = false
  let action: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let type = CompanionType.caption
    Button(action: action) {
      HStack(spacing: 8) {
        Glyph(icon, fallback: icon).foregroundStyle(
          isDestructive ? glass.error : isMain ? glass.primary : glass.secondary)
        Text(verbatim: title).font(isMain ? type.medium : type.regular)
          .foregroundStyle(isDestructive ? glass.error : glass.primary).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
      }.padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
        .rowSurface(selected: hovered, hovered: false)
    }.glassControl().onHover { hovered = $0 }
  }
}

/// The session that ↑, ↓ and Return act on in the session list. It starts on the open session.
struct SessionCursor: Equatable {
  var id: CompanionTarget?

  func current(in rows: [CompanionTarget], selected: CompanionTarget?) -> CompanionTarget? {
    if let id, rows.contains(id) { return id }
    if let selected, rows.contains(selected) { return selected }
    return rows.first
  }

  mutating func move(_ step: Int, in rows: [CompanionTarget], selected: CompanionTarget?) {
    guard !rows.isEmpty else {
      id = nil
      return
    }
    let index = current(in: rows, selected: selected).flatMap { rows.firstIndex(of: $0) } ?? 0
    id = rows[(index + step % rows.count + rows.count) % rows.count]
  }
}

/// The chats or terminals of the open group, in the rows and the order of the sidebar.
// elyx: blocks/sheet-header.elyx#sessionListPopover
struct SessionList: View {
  static let width: CGFloat = 240

  let ui: CompanionUI
  let group: CompanionGroup
  var maxListHeight: CGFloat = 348
  @State private var cursor = SessionCursor()
  @State private var keyboardPointer: CGPoint?
  @Environment(\.allowsRuntimeRequests) private var runtime

  /// Always reads the latest group snapshot so freshly loaded chats appear immediately.
  private var liveGroup: CompanionGroup {
    ui.store.snapshot.groups(group.id.mode).first { $0.id == group.id } ?? group
  }

  /// Read through the store, so the keys follow sessions that open or close while the list is up.
  private var targets: [CompanionTarget] { (ui.store.group ?? liveGroup).entries.map(\.id) }

  var body: some View {
    let current = liveGroup
    let rows = current.leaves
    let selection = ui.store.selection
    let active = cursor.current(in: current.entries.map(\.id), selected: selection)
    VStack(spacing: SidebarMetrics.gap) {
      GroupHeading(
        ui: ui, group: current, selected: current.main.map { $0.id == selection } ?? false,
        active: current.main.map { $0.id == active } ?? false
      ).frame(height: 28)
      if !rows.isEmpty {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: SidebarMetrics.gap) {
              ForEach(rows) { row in
                SidebarLeaf(ui: ui, row: row, selected: selection == row.id, active: active == row.id)
                  .id(row.id)
                  .onContinuousHover(coordinateSpace: .global) { phase in
                    guard case .active = phase, keyboardPointer != NSEvent.mouseLocation,
                      cursor.id != row.id
                    else { return }
                    keyboardPointer = nil
                    cursor.id = row.id
                  }
              }
            }
          }.scrollIndicators(.never, axes: [.vertical, .horizontal])
            .frame(height: min(maxListHeight, CGFloat(rows.count) * 32 - 4))
            .onAppear {
              if let selection { proxy.scrollTo(selection) }
            }
            .onChange(of: cursor) { _, next in
              if keyboardPointer != nil, let id = next.id { proxy.scrollTo(id) }
            }
        }
      }
    }.padding(8).frame(width: Self.width).panelSurface(radius: 16)
      .task(id: group.id) {
        if runtime { await ui.store.loadChildren(group.id) }
      }
      .onAppear { installKeys() }
      .onDisappear {
        guard ui.overlay == .sessionList else { return }
        ui.onNavigate = nil
        ui.onConfirm = nil
      }
  }

  /// ↑ and ↓ move through the sessions and Return opens one. The window routes these keys here
  /// first, so they never reach a composer that still holds the keyboard behind the list.
  private func installKeys() {
    ui.onNavigate = { step in
      // Scrolling a keyboard selection under a stationary pointer must not reselect that row.
      keyboardPointer = NSEvent.mouseLocation
      cursor.move(step, in: targets, selected: ui.store.selection)
    }
    ui.onConfirm = {
      if let target = cursor.current(in: targets, selected: ui.store.selection) { ui.select(target) }
    }
  }
}

/// A group without an open session has one button. The header says where it is.
// elyx: screens/companion-new-task.elyx#projectEmptyWorktree.contentCanvas.emptyCanvas
struct GroupContext: View {
  let ui: CompanionUI
  let target: CompanionTarget

  private var title: String {
    switch target {
    case .bot: "New Chat"
    case .project: "New Session"
    default: "New Terminal"
    }
  }

  var body: some View {
    ActionButton(title: title, width: 120) {
      if case .bot = target {
        ui.startChat(in: target)
      } else {
        ui.create(target, tool: title == "New Terminal" ? .terminal : .agent)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
