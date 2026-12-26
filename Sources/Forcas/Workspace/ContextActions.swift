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

  static func height(for target: CompanionTarget, canClose: Bool? = nil) -> CGFloat {
    let closable = canClose ?? target.isLeaf
    let hasSecond = target.mode == .projects || (target.mode == .bots && !target.isLeaf)
    return 16 + 28 + (hasSecond ? 32 : 0) + (closable ? 40 : 0)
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
    let canClose = ui.store.canClose(target)
    VStack(spacing: 4) {
      switch parent.mode {
      case .bots:
        if !target.isLeaf {
          ContextRow(title: "Main Chat", icon: "bot-message-square") {
            let main = ui.store.snapshot.parent(parent)?.main?.id ?? parent
            ui.select(main)
          }
        }
        ContextRow(title: "New Chat", icon: "plus", isMain: true) { ui.startChat(in: parent) }
      case .projects:
        ContextRow(title: "New Session", icon: "plus", isMain: true) { ui.create(parent) }
        ContextRow(title: "New Worktree", icon: "branch") { ui.create(parent, worktree: true) }
      case .term: ContextRow(title: "New Terminal", icon: "plus", isMain: true) { ui.create(parent) }
      }
      if canClose {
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
        Glyph(icon).foregroundStyle(isDestructive ? glass.error : isMain ? glass.primary : glass.secondary)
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

  /// Worktrees that have sessions to display in a grouped project switcher.
  private func sections(in group: CompanionGroup) -> [CompanionBranch] {
    guard group.id.mode == .projects else { return [] }
    return group.branches.flatMap(\.allBranches).filter { !$0.rows.isEmpty }
  }

  private func listHeight(rows: Int, headers: Int) -> CGFloat {
    let items = rows + headers
    guard items > 0 else { return 0 }
    return min(
      maxListHeight,
      CGFloat(rows) * SidebarMetrics.row + CGFloat(headers) * SidebarMetrics.cap
        + CGFloat(max(0, items - 1)) * SidebarMetrics.gap)
  }

  var body: some View {
    let current = liveGroup
    let rows = current.leaves
    let groups = sections(in: current)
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
              if !groups.isEmpty {
                ForEach(groups) { branch in
                  SessionWorktreeHeading(branch: branch)
                  ForEach(branch.rows) { row in
                    sessionRow(row, selection: selection, active: active)
                  }
                }
              } else {
                ForEach(rows) { row in
                  sessionRow(row, selection: selection, active: active)
                }
              }
            }
          }.scrollIndicators(.never, axes: [.vertical, .horizontal])
            .frame(height: listHeight(rows: rows.count, headers: groups.count))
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

  private func sessionRow(
    _ row: CompanionRow, selection: CompanionTarget?, active: CompanionTarget?
  ) -> some View {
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

/// Non-interactive worktree section heading inside the grouped project session switcher.
// elyx: blocks/sheet-header.elyx#sessionListProjects
private struct SessionWorktreeHeading: View {
  let branch: CompanionBranch
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      Glyph(branch.isMain ? "repo" : "branch")
        .foregroundStyle(glass.rail(branch.rail, line: true))
      Text(verbatim: branch.title)
        .font(branch.isBranchTitle ? CompanionType.caption.mono : CompanionType.caption.regular)
        .foregroundStyle(glass.secondary)
        .lineLimit(1).truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
      if let pr = branch.pullRequest {
        PullRequestTag(pr: pr).fixedSize()
      }
      if branch.showsHost {
        TagWidth(limit: 68) { HostTag(title: branch.host) }.fixedSize()
      }
    }
    .padding(.leading, 8 + CGFloat(min(branch.depth, 2) * 12))
    .padding(.trailing, 4)
    .frame(height: SidebarMetrics.cap)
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
