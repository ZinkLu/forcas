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

  static func height(for target: CompanionTarget) -> CGFloat {
    16 + 28 + (target.mode == .projects ? 32 : 0) + (target.isLeaf ? 40 : 0)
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
      case .bots: ContextRow(title: "New Chat", icon: "plus", isMain: true) { ui.startChat(in: parent) }
      case .projects:
        ContextRow(title: "New Session", icon: "plus", isMain: true) { ui.create(parent) }
        ContextRow(title: "New Worktree", icon: "branch") { ui.create(parent, worktree: true) }
      case .term: ContextRow(title: "New Terminal", icon: "plus", isMain: true) { ui.create(parent) }
      }
      if target.isLeaf {
        PanelRule(width: 1)
        ContextRow(
          title: target.isTerminal ? "Close Terminal" : "Close Chat", icon: "x-close", isDestructive: true
        ) {
          ui.show(nil)
          Task { await ui.store.close(target) }
        }
      }
    }.padding(8).frame(width: Self.width).panelSurface()
  }
}

private struct ContextRow: View {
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

struct SessionList: View {
  let ui: CompanionUI
  let group: CompanionGroup
  @Environment(\.glassPalette) private var glass
  @State private var hovered: CompanionTarget?
  @State private var cursor = SessionCursor()
  @State private var pendingOnly = false
  @State private var pendingIndex = 0
  private var requests: [BotRequest] { BotRequest.list(for: ui.store.group ?? group, in: ui.store) }
  @State private var keyboardPointer: CGPoint?

  /// Read through the store, so the keys follow sessions that open or close while the list is up.
  private var targets: [CompanionTarget] { (ui.store.group ?? group).entries.map(\.id) }

  var body: some View {
    let rows = group.leaves
    let pending = requests
    let active = cursor.current(in: group.entries.map(\.id), selected: ui.store.selection)
    VStack(spacing: 4) {
      GroupHeading(
        ui: ui, group: group, selected: group.main.map { $0.id == ui.store.selection } ?? false,
        active: group.main.map { $0.id == active } ?? false
      ).frame(height: 28)
      if !pending.isEmpty {
        Button {
          pendingOnly.toggle()
          pendingIndex = 0
        } label: {
          HStack(spacing: 8) {
            ActivityDot(.needsYou)
            Text("Needs You").font(.chat(12, medium: true))
            Spacer()
            Text(verbatim: String(pending.count)).font(.chat(12))
            Glyph(pendingOnly ? "chevron-down" : "chevron-right")
          }.foregroundStyle(glass.primary).padding(.horizontal, 8).frame(height: 28).highlightOnHover()
        }.glassControl().accessibilityValue(pendingOnly ? "Expanded" : "Collapsed")
      }
      if pendingOnly && !pending.isEmpty {
        pendingList(pending)
        PillButton("Open in Orca", symbol: "arrow.up.right.square") {
          ui.show(nil)
          ui.openOrca()
        }.frame(maxWidth: .infinity, alignment: .leading).frame(height: 32)
      } else if !rows.isEmpty {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 4) {
              ForEach(rows) { row in
                session(row, selected: ui.store.selection == row.id, active: active == row.id).id(row.id)
              }
            }
          }.scrollIndicators(.never, axes: [.vertical, .horizontal])
            .frame(height: min(350, CGFloat(rows.count) * 32 - 4))
            .onAppear {
              if let selected = ui.store.selection { proxy.scrollTo(selected) }
            }
            .onChange(of: cursor) { _, next in
              if keyboardPointer != nil, let id = next.id { proxy.scrollTo(id) }
            }
        }
      }
    }.padding(8).frame(width: 268).panelSurface(radius: 16)
      .onAppear { installKeys() }
      .onChange(of: pending.map(\.id)) { _, ids in
        if ids.isEmpty { pendingOnly = false }
        pendingIndex = min(pendingIndex, max(0, ids.count - 1))
      }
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
      let count = requests.count
      if pendingOnly, count > 0 {
        pendingIndex = (pendingIndex + count + step % count) % count
      } else {
        cursor.move(step, in: targets, selected: ui.store.selection)
      }
    }
    ui.onConfirm = {
      let pending = requests
      if pendingOnly && !pending.isEmpty {
        if pending.indices.contains(pendingIndex) { pending[pendingIndex].open(in: ui) }
      } else if let target = cursor.current(in: targets, selected: ui.store.selection) {
        ui.select(target)
      }
    }
  }

  private func pendingList(_ items: [BotRequest]) -> some View {
    func group(_ i: Int) -> String? {
      i > 0 && items[i - 1].section == items[i].section ? nil : items[i].section
    }
    let headers = items.indices.compactMap(group).count
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(items.enumerated()), id: \.element.id) { index, request in
            if let heading = group(index) {
              Text(verbatim: heading).lineLimit(1).truncationMode(.tail)
                .font(.chat(11)).foregroundStyle(glass.secondary).frame(height: 24).padding(.horizontal, 8)
            }
            Button {
              request.open(in: ui)
            } label: {
              HStack(spacing: 8) {
                Glyph(request.symbol, size: 16)
                VStack(alignment: .leading, spacing: 0) {
                  if let heading = request.heading {
                    Text(verbatim: heading).font(.chat(12, medium: true)).foregroundStyle(glass.primary)
                      .frame(height: 16)
                  }
                  Text(verbatim: request.title).font(.chat(request.heading == nil ? 12 : 11)).frame(
                    height: 16)
                }.lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
                Glyph("chevron-right")
              }.padding(.horizontal, 8).frame(height: 44).foregroundStyle(glass.secondary)
                .glassBox(index == pendingIndex ? glass.hover : .clear)
            }.glassControl().id(index)
              .onContinuousHover { phase in
                if case .active = phase, keyboardPointer != NSEvent.mouseLocation {
                  keyboardPointer = nil
                  pendingIndex = index
                }
              }
          }
        }
      }.scrollIndicators(.never).frame(height: min(350, CGFloat(items.count * 44 + headers * 24)))
        .onChange(of: pendingIndex) { _, index in proxy.scrollTo(index) }
    }
  }

  private func session(_ row: CompanionRow, selected: Bool, active: Bool) -> some View {
    let pointer = hovered == row.id
    let activity = row.visibleActivity(selected: selected)
    return HStack(spacing: 4) {
      Button {
        ui.select(row.id)
      } label: {
        HStack(spacing: 8) {
          IdentityGlyph(icon: row.agent.map { AgentLabel.icon($0) } ?? row.icon)
          Text(verbatim: row.title).lineLimit(1).truncationMode(.tail)
            .font(
              row.id.isTerminal
                ? CompanionType.label.mono
                : activity.emphasized ? CompanionType.label.medium : CompanionType.label.regular
            )
            .frame(maxWidth: .infinity, alignment: .leading)
          if selected { Image(systemName: "checkmark").font(CompanionType.micro.medium) }
        }.frame(height: 28).foregroundStyle(
          selected || activity.emphasized ? glass.primary : glass.secondary)
      }.glassControl().accessibilityAddTraits(selected ? .isSelected : [])
      if pointer {
        IconAction(row.id.isTerminal ? "Close Terminal" : "Close Chat", "x", side: 20, size: 12, svg: true) {
          Task { await ui.store.close(row.id) }
        }.foregroundStyle(glass.secondary).disabled(ui.store.busy)
      } else if !row.id.isTerminal {
        ActivityDot(activity.mark).frame(width: 20)
      } else {
        Color.clear.frame(width: 20)
      }
    }.padding(.leading, 8).padding(.trailing, 4)
      .glassBox(selected ? glass.selected : active ? glass.hover : .clear)
      .contentShape(Rectangle())
      .onHover { over in
        if over { hovered = row.id } else if pointer { hovered = nil }
      }
      .onContinuousHover(coordinateSpace: .global) { phase in
        guard case .active = phase, keyboardPointer != NSEvent.mouseLocation, cursor.id != row.id else {
          return
        }
        keyboardPointer = nil
        cursor.id = row.id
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
