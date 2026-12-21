import ForcasChatUI
import ForcasCore
import SwiftUI

struct SidebarFrameKey: PreferenceKey {
  static let defaultValue: [CompanionTarget: CGRect] = [:]
  static func reduce(value: inout [CompanionTarget: CGRect], nextValue: () -> [CompanionTarget: CGRect]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}

extension View {
  func sidebarAnchor(_ target: CompanionTarget) -> some View {
    background {
      GeometryReader { proxy in
        Color.clear.preference(
          key: SidebarFrameKey.self, value: [target: proxy.frame(in: .named("Companion"))])
      }.allowsHitTesting(false)
    }
  }
}

/// Use the same Orca artwork and activity marks in both densities. The avatar mask
/// belongs to the artwork only, so the halo can extend past the bottom corner.
struct SidebarAvatar: View {
  let row: CompanionRow
  var rail = false
  var selected = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    artwork
      .overlay(alignment: .bottomTrailing) {
        if row.id.mode != .term, row.activity >= .working {
          ActivityDot(row.activity.mark)
            .scaleEffect(row.activity == .working ? 0.85 : 0.75)
            .frame(width: 8, height: 8)
            .background(Glass(scheme).shell, in: Circle())
            .offset(x: rail ? -2 : 0, y: rail ? -2 : 0)
        }
      }
  }

  @ViewBuilder private var artwork: some View {
    let glass = Glass(scheme)
    if case .bot(nil, let avatar, _) = row.icon, avatar == nil || avatar == "bot" {
      let alert = row.activity == .needsYou && !rail
      let tile: Color = alert ? glass.amber.opacity(glass.dark ? 0.15 : 0.095) : glass.hover
      let fill: Color = rail ? (selected ? glass.selected : row.activity == .idle ? .clear : tile) : tile
      let stroke: Color = alert ? glass.attentionEdge : rail && !selected ? .clear : glass.subtle
      Glyph("bot", size: rail ? 16 : 12)
        .foregroundStyle(
          alert
            ? glass.amber
            : selected ? glass.primary : rail && row.activity == .idle ? glass.tertiary : glass.secondary
        )
        .frame(width: rail ? 40 : 24, height: rail ? 40 : 24)
        .glassBox(fill, radius: rail ? 12 : 8, stroke: stroke)
    } else {
      Avatar(row: row, size: rail ? 40 : 24, highlighted: selected, pip: false)
    }
  }
}

struct GroupTools: View {
  let ui: CompanionUI
  let group: CompanionGroup
  var hovered = false
  var compact = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let glass = Glass(scheme)
    HStack(spacing: compact ? 8 : 4) {
      if group.id.mode == .projects {
        HStack(spacing: 4) {
          Glyph("branch", size: 10).foregroundStyle(glass.tertiary)
          Text(verbatim: String(group.count)).font(CompanionType.micro.mono)
            .foregroundStyle(compact ? glass.tertiary : glass.secondary)
        }
        .padding(.horizontal, compact ? 8 : 4).frame(height: 20)
        .glassBox(glass.hover, radius: compact ? 10 : 4, stroke: compact ? .clear : glass.subtle)
        .accessibilityLabel("\(group.count) worktrees")
      }
      if group.id.mode == .term && (group.pinned || hovered || compact) {
        PinAction(ui: ui, target: group.id, pinned: group.pinned, side: compact ? 20 : 16)
          .transition(.opacity.combined(with: .scale(scale: 0.8)))
      }
      IconAction(
        group.id.mode == .term ? "New Terminal" : group.id.mode == .bots ? "New Chat" : "New Session",
        "plus", side: compact ? 24 : 20, size: 12, svg: true
      ) { ui.create(group.id) }
      .foregroundStyle(hovered || compact ? glass.secondary : glass.tertiary)
      .glassBox(compact ? glass.hover : .clear, radius: 12)
      .saveAnchor("groupAction", in: ui)
    }
    .fixedSize()
    .animation(reduce ? nil : .spring(duration: 0.2, bounce: 0.08), value: hovered)
  }
}

struct PinAction: View {
  let ui: CompanionUI
  let target: CompanionTarget
  let pinned: Bool
  var side: CGFloat = 16
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let glass = Glass(scheme)
    IconAction(pinned ? "Unpin Group" : "Pin Group", "pin", side: side, size: 10, svg: true) {
      ui.show(nil)
      withAnimation(reduce ? nil : .spring(duration: 0.24, bounce: 0.08)) {
        ui.store.togglePin(target)
      }
    }
    .foregroundStyle(glass.tertiary)
    .glassBox(pinned ? .clear : glass.hover, radius: 4)
  }
}

struct GroupHeader: View {
  let ui: CompanionUI
  let group: CompanionGroup
  let collapsed: Bool
  var reorder: AnyGesture<DragGesture.Value>?
  @State private var hovered = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    let selected = ui.store.selection == group.id
    let emptyHost = group.id.mode == .term && group.rows.isEmpty && !group.pinned
    HStack(spacing: 8) {
      if let reorder {
        disclosure.highPriorityGesture(reorder)
      } else {
        disclosure
      }
      GroupTools(ui: ui, group: group, hovered: hovered)
    }
    .padding(.horizontal, 8).frame(height: 32)
    .glassBox(selected && !emptyHost ? glass.selected : hovered ? glass.hover : .clear)
    .opacity(emptyHost && !hovered ? 0.72 : 1)
    .contentShape(Rectangle())
    .onHover { hovered = $0 }
    .sidebarAnchor(group.id)
  }

  private var disclosure: some View {
    let selected = ui.store.selection == group.id
    let strong = selected || (collapsed && group.header.activity == .unread)
    let expandable = !group.rows.isEmpty || !group.branches.isEmpty
    return Button {
      if expandable {
        ui.hover.clear()
        Task { await ui.store.toggle(group.id) }
      } else {
        ui.selectSidebarGroup(group.id)
      }
    } label: {
      HStack(spacing: 8) {
        SidebarAvatar(row: group.header, selected: selected)
          .saveAnchor("avatar", in: ui)
        Text(verbatim: group.header.title)
          .font(strong ? CompanionType.label.medium : CompanionType.label.regular).lineLimit(1)
          .foregroundStyle(Glass(scheme).primary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }.frame(height: 32)
    }.glassControl()
      .accessibilityValue(expandable ? (collapsed ? "Collapsed" : "Expanded") : "")
  }
}

extension CompanionUI {
  func selectSidebarGroup(_ target: CompanionTarget) {
    // Revisiting the retained group itself must not reclaim it.
    if let key = target.groupKey, key == store.retention.retained {
      show(nil)
      Task { await store.select(target, sidebar: false) }
    } else {
      select(target)
    }
  }
}

struct SidebarLeaf: View {
  let ui: CompanionUI
  let row: CompanionRow
  let selected: Bool
  @Environment(\.colorScheme) private var scheme
  @State private var hover = false

  var body: some View {
    let glass = Glass(scheme)
    let strong = selected || row.activity == .unread
    HStack(spacing: 8) {
      Button {
        ui.select(row.id)
      } label: {
        HStack(spacing: 8) {
          if row.id.mode == .bots {
            Glyph("chat-bubble").foregroundStyle(selected ? glass.primary : glass.tertiary)
          } else {
            IdentityGlyph(icon: row.icon).foregroundStyle(glass.agent)
          }
          Text(verbatim: row.title)
            .font(
              row.id.isTerminal
                ? CompanionType.caption.mono
                : strong ? CompanionType.caption.medium : CompanionType.caption.regular
            )
            .truncationMode(.tail).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: 28).foregroundStyle(strong ? glass.primary : glass.secondary)
      }.glassControl().accessibilityAddTraits(selected ? .isSelected : [])
      ZStack {
        if hover {
          IconAction(
            row.id.isTerminal ? "Close Terminal" : "Close Chat", "x-close", side: 20, size: 12, svg: true
          ) {
            Task { await ui.store.close(row.id) }
          }.foregroundStyle(glass.secondary).disabled(ui.store.busy)
        } else if !row.id.isTerminal {
          ActivityDot(row.activity.mark).saveAnchor("status", in: ui)
        }
      }.frame(width: 20, height: 20)
    }.padding(.horizontal, 8).frame(height: 28)
      .glassBox(selected ? glass.selected : hover ? glass.hover : .clear)
      .contentShape(Rectangle()).onHover { hover = $0 }.sidebarAnchor(row.id)
  }
}

struct GroupChildren: View {
  let ui: CompanionUI
  let group: CompanionGroup
  let selected: CompanionTarget?
  var compact = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    VStack(spacing: compact ? 12 : 8) {
      if !group.rows.isEmpty {
        if compact {
          rows(group.rows)
        } else {
          rows(group.rows).padding(.leading, 8)
            .overlay(alignment: .leading) { rail(glass.subtle) }
            .padding(.leading, 20)
        }
      }
      ForEach(group.branches) { branch in
        VStack(spacing: 2) {
          WorktreeCap(ui: ui, branch: branch)
          if !branch.rows.isEmpty { rows(branch.rows) }
        }
        .padding(.leading, compact ? 9 : 8)
        .overlay(alignment: .leading) { rail(glass.rail(branch.rail)) }
        .padding(.leading, compact ? 4 : 20)
      }
    }
    .padding(.top, compact && group.branches.isEmpty ? 0 : 2)
    .padding(.bottom, compact ? (group.branches.isEmpty ? 0 : 2) : 4)
  }

  private func rows(_ items: [CompanionRow]) -> some View {
    VStack(spacing: 2) {
      ForEach(items) { row in
        SidebarLeaf(ui: ui, row: row, selected: selected == row.id)
      }
    }
  }

  private func rail(_ color: Color) -> some View {
    Capsule().fill(color).frame(width: 1).allowsHitTesting(false)
      .saveAnchor("sidebarRail", in: ui)
  }
}
