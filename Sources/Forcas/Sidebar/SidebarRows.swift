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
  /// - Parameter target: Nil for a row that only looks like one of the sidebar.
  func sidebarAnchor(_ target: CompanionTarget?) -> some View {
    background {
      GeometryReader { proxy in
        Color.clear.preference(
          key: SidebarFrameKey.self,
          value: target.map { [$0: proxy.frame(in: .named("Companion"))] } ?? [:])
      }.allowsHitTesting(false)
    }
  }
}

/// The row of a Bot, a project or a host.
// elyx: controls/sidebar-row.elyx#sidebarRow
struct GroupHeader: View {
  let ui: CompanionUI
  let group: CompanionGroup
  let selected: Bool
  let folded: Bool
  /// It floats under the pointer. Its place in the list is a slot meanwhile.
  var lifted = false
  @State private var hovered = false
  @State private var more: CGRect = .zero
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var activity: CompanionActivity { group.header.visibleActivity() }
  private var folds: Bool { !group.rows.isEmpty || group.hasWorktrees }

  var body: some View {
    if lifted {
      row.background { LiftedSurface() }
    } else {
      row.rowSurface(selected: selected, hovered: hovered)
        .opacity(group.id.mode == .term && group.rows.isEmpty && !hovered ? 0.72 : 1)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .sidebarAnchor(group.id)
    }
  }

  private var row: some View {
    HStack(spacing: 8) {
      Button {
        ui.openRow(of: group)
      } label: {
        HStack(spacing: 8) {
          // Unread stands at the end of the row, where it does not hide a part of the picture.
          SidebarAvatar(row: group.header, mark: activity == .unread ? .idle : activity.mark)
            .saveAnchor("avatar", in: ui)
          HStack(spacing: 4) {
            Text(verbatim: group.header.title)
              .font(
                selected || activity == .unread ? CompanionType.label.medium : CompanionType.label.regular
              )
              .foregroundStyle(glass.primary)
              .lineLimit(1).truncationMode(.tail)
            if folds && !lifted && (folded || hovered) {
              Glyph("chevron-down")
                .foregroundStyle(hovered ? glass.secondary : glass.tertiary)
                .rotationEffect(.degrees(folded ? -90 : 0))
                .fixedSize()
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .animation(reduce ? nil : .sidebar, value: folded)
          .animation(reduce ? nil : .easeOut(duration: 0.14), value: hovered)
        }.frame(height: SidebarMetrics.header)
      }.glassControl()
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(spoken)
      tools
    }.padding(.leading, 8).padding(.trailing, 4).frame(height: SidebarMetrics.header)
  }

  private var tools: some View {
    HStack(spacing: 4) {
      if activity == .unread {
        ActivityDot(.unread).frame(width: 8, height: 8)
      }
      if group.id.mode == .projects, group.count > 0 {
        Text(verbatim: String(group.count)).font(CompanionType.micro.regular)
          .foregroundStyle(glass.inkGlassCaption)
          .accessibilityLabel(group.count == 1 ? "1 worktree" : "\(group.count) worktrees")
      }
      if hovered, group.id.mode == .bots {
        if let host = ui.store.remoteHost(of: group.id) {
          Text(verbatim: host).font(CompanionType.micro.mono).foregroundStyle(glass.inkGlassCaption)
            .lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: 72, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
        }
        RowButton("More", "more-dots", tint: glass.secondary) {
          ui.toggle(.context(group.id, CGPoint(x: more.minX, y: more.maxY + 4)), from: more)
        }.frameInCompanion { more = $0 }
      }
      LaunchButton(
        ui: ui, target: group.id, label: group.id.mode == .term ? "New Terminal" : "New", lit: hovered,
        tint: hovered
          ? glass.primary
          : selected || activity > .unread || showsTerminals ? glass.secondary : glass.tertiary,
        anchorName: "groupAction")
    }.fixedSize()
  }

  private var showsTerminals: Bool { group.id.mode == .term && !group.rows.isEmpty }

  private var spoken: String {
    [activity.label, folds ? folded ? "Collapsed" : "Expanded" : nil].compactMap { $0 }
      .joined(separator: ", ")
  }
}

extension CompanionUI {
  func openRow(of group: CompanionGroup) {
    switch store.click(on: group) {
    case .open(let target): selectSidebarGroup(target)
    case .fold:
      hover.clear()
      Task { await store.toggle(group.id) }
    }
  }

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

/// A chat or a terminal.
// elyx: controls/sidebar-subrow.elyx#botChatRow
struct SidebarLeaf: View {
  let ui: CompanionUI
  let row: CompanionRow
  let selected: Bool
  /// In a list with a keyboard cursor, whether that is on it. The sidebar has none.
  var active: Bool?
  /// Pinned non-closable Main Chat row at the top of a collapsible Bot group.
  var isMainChat = false
  /// Avoid colliding with the parent header's anchor when Main Chat is synthesized before `main` loads.
  var suppressAnchor = false
  @Environment(\.glassPalette) private var glass
  @State private var hovered = false

  var body: some View {
    let activity = row.visibleActivity(selected: selected)
    let canClose = !isMainChat && ui.store.canClose(row.id)
    HStack(spacing: 8) {
      Button {
        ui.select(row.id)
      } label: {
        HStack(spacing: 8) {
          if isMainChat {
            Glyph("bot-message-square")
              .foregroundStyle(
                selected ? glass.accent : activity == .unread ? glass.secondary : glass.tertiary)
          } else if row.id.mode == .bots && row.icon == .asset("chat-bubble") {
            Glyph("chat-bubble")
              .foregroundStyle(
                selected ? glass.accent : activity == .unread ? glass.secondary : glass.tertiary)
          } else {
            IdentityGlyph(icon: row.icon).foregroundStyle(glass.agent)
          }
          Text(verbatim: row.title)
            .font(
              row.id.isTerminal
                ? CompanionType.caption.mono
                : activity.emphasized ? CompanionType.caption.medium : CompanionType.caption.regular
            )
            .foregroundStyle(selected || activity != .idle ? glass.primary : glass.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.lineLimit(1).truncationMode(.tail).frame(height: SidebarMetrics.row)
      }.glassControl().accessibilityAddTraits(selected ? .isSelected : [])
      ZStack {
        if hovered && canClose {
          RowButton(
            row.id.isTerminal ? "Close Terminal" : "Close Chat", "x-close", tint: glass.secondary
          ) {
            ui.close(row.id)
          }.disabled(ui.store.busy)
        } else if activity != .idle {
          ActivityDot(activity.mark).saveAnchor("status", in: ui)
        }
      }.frame(width: 24, height: 24)
    }.padding(.leading, 8).padding(.trailing, 4).frame(height: SidebarMetrics.row)
      .rowSurface(selected: selected, hovered: active ?? hovered)
      .contentShape(Rectangle()).onHover { hovered = $0 }
      .sidebarAnchor(active == nil && !suppressAnchor ? row.id : nil)
  }
}

struct SidebarLeaves: View {
  let ui: CompanionUI
  let rows: [CompanionRow]
  let selected: CompanionTarget?
  var mainChatID: CompanionTarget?
  var groupID: CompanionTarget?

  var body: some View {
    VStack(spacing: SidebarMetrics.gap) {
      ForEach(rows) { row in
        let isMain = row.id == mainChatID
        let isSelected = selected == row.id || (isMain && groupID != nil && selected == groupID)
        let synthetic = isMain && row.id == groupID
        SidebarLeaf(
          ui: ui, row: row, selected: isSelected, isMainChat: isMain, suppressAnchor: synthetic
        ).id(synthetic ? AnyHashable("main:\(row.id)") : AnyHashable(row.id))
      }
    }
  }
}

/// The line that holds the rows of a group together.
struct RailLine: View {
  let ui: CompanionUI
  let color: Color
  let width: CGFloat

  var body: some View {
    RoundedRectangle(cornerRadius: 1).fill(color).frame(width: width)
      .saveAnchor("sidebarRail", in: ui).allowsHitTesting(false)
  }
}

extension View {
  /// The rows of a group, with their line below the middle of the avatar.
  func sidebarRail(_ color: Color, width: CGFloat, in ui: CompanionUI) -> some View {
    padding(.leading, 28)
      .overlay(alignment: .leading) { RailLine(ui: ui, color: color, width: width).frame(width: 36) }
      .padding(.bottom, SidebarMetrics.gap)
  }
}
