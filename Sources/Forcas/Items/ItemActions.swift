import AppKit
import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// Where an item's row action menu opened in window coordinates.
struct ItemMenuPlace: Equatable {
  let botID: String
  let sourceID: String
  let row: BotItemRow
  /// The button or row frame that opened the menu.
  let anchor: CGRect?
  let point: CGPoint
}

/// Where the detail status pill menu opened in window coordinates.
struct ItemStatusPlace: Equatable {
  let botID: String
  let sourceID: String
  let item: BotItem
  let anchor: CGRect
}

/// One live item row's screen hit-test geometry in `"Companion"` coordinates.
struct ItemRowTarget: Equatable {
  let botID: String
  let sourceID: String
  let row: BotItemRow
  let frame: CGRect
}

struct ItemRowFrameKey: PreferenceKey {
  static let defaultValue: [String: ItemRowTarget] = [:]
  static func reduce(value: inout [String: ItemRowTarget], nextValue: () -> [String: ItemRowTarget]) {
    value.merge(nextValue(), uniquingKeysWith: { _, new in new })
  }
}

/// Custom Elyx action menu for a Bot task item row (triggered via hover More button or right click).
/// Provides direct jumps to linked chats, workers, PRs, URLs, and clean status/snooze management.
// elyx: blocks/bot-items-drawer.elyx#itemRowMenu
struct ItemActionMenu: View {
  enum EntryKind: Hashable {
    case inspect
    case openChat
    case openWorker
    case openPR
    case openWeb
    case status(BotItemStatus)
    case snooze
    case unsnooze
    case openInOrca
  }

  struct Entry: Identifiable {
    let id: EntryKind
    let title: String
    let icon: Icon
    var note: String?
    var isEmphasized = false
    var isApart = false
    let run: @MainActor () -> Void

    enum Icon {
      case glyph(String)
      case agent(String?)
      case status(BotItemStatus)
    }
  }

  static let width: CGFloat = 192

  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let place: ItemMenuPlace
  @State private var cursor = ListCursor<EntryKind>()
  @Environment(\.glassPalette) private var glass

  private var items: BotItemsStore? { store.workspaceSource(place.sourceID)?.session.botItems }

  private var entries: [Entry] {
    let row = place.row
    let item = row.item
    var result: [Entry] = []

    if let chat = row.chat, ui.canJumpToItemChat(chat, bot: place.botID, source: place.sourceID) {
      let chatTitle = chat.title ?? (chat.kind == .home ? "Main Chat" : nil)
      result.append(
        Entry(
          id: .openChat, title: "Open Chat", icon: .glyph("chat-bubble"), note: chatTitle,
          isEmphasized: true
        ) {
          ui.show(nil)
          ui.openItemChat(chat, bot: place.botID, source: place.sourceID)
        })
    }

    if let worker = row.primaryWorker {
      result.append(
        Entry(
          id: .openWorker, title: worker.title, icon: .agent(worker.agent),
          note: worker.isRunning ? "Live" : nil
        ) {
          ui.show(nil)
          Task { await store.openWorker(worker.link, source: place.sourceID) }
        })
    }

    if let pr = row.pullRequest, let url = pr.url {
      result.append(
        Entry(
          id: .openPR, title: "Open PR #\(pr.number)", icon: .glyph("git-pr"),
          note: ItemWords.state(pr.state)
        ) {
          ui.show(nil)
          ExternalLink.open(url)
        })
    }

    if let web = row.primaryWebURL {
      result.append(
        Entry(id: .openWeb, title: web.title, icon: .glyph("port-globe")) {
          ui.show(nil)
          ExternalLink.open(web.url)
        })
    }

    if result.isEmpty {
      result.append(
        Entry(
          id: .inspect, title: item.status == .needsYou ? "Answer" : "Open Details",
          icon: .glyph("chevron-right"), isEmphasized: item.status == .needsYou
        ) {
          ui.show(nil)
          items?.open(item.uid, of: place.botID)
        })
    }

    if items?.access.canManageStatus == true {
      var statusStarts = true
      func appendStatus(_ title: String, to next: BotItemStatus) {
        result.append(
          Entry(
            id: .status(next), title: title, icon: .status(next), isApart: statusStarts
          ) {
            ui.show(nil)
            performStatus(next)
          })
        statusStarts = false
      }

      if item.status.isOpen {
        appendStatus("Mark Done", to: .done)
        if item.status != .working { appendStatus("In Progress", to: .working) }
        if item.status != .planned { appendStatus("Planned", to: .planned) }
        if let lastEvent = item.othersLastEventId {
          if row.isSnoozed {
            result.append(
              Entry(id: .unsnooze, title: "Unsnooze", icon: .glyph("item-waiting"), isApart: statusStarts) {
                ui.show(nil)
                performSnooze(until: nil, othersLastEventId: lastEvent)
              })
          } else {
            result.append(
              Entry(id: .snooze, title: "Snooze 1d", icon: .glyph("item-waiting"), isApart: statusStarts) {
                ui.show(nil)
                performSnooze(until: Self.tomorrowMorning(), othersLastEventId: lastEvent)
              })
          }
          statusStarts = false
        }
        appendStatus("Cancel", to: .canceled)
      } else {
        appendStatus("Reopen", to: .working)
        appendStatus("Planned", to: .planned)
      }
    }

    result.append(
      Entry(id: .openInOrca, title: "Open in Orca", icon: .glyph("external-open"), isApart: true) {
        ui.show(nil)
        ui.openItem(item.number, of: place.botID)
      })
    return result
  }

  static func origin(_ place: ItemMenuPlace, in size: CGSize, estimatedHeight: CGFloat = 240) -> CGPoint {
    let x = max(8, min(place.point.x - width + 24, size.width - 8 - width))
    guard let anchor = place.anchor else {
      return CGPoint(x: x, y: max(8, min(place.point.y, size.height - 8 - estimatedHeight)))
    }
    let below = anchor.maxY + 4
    let y =
      below + estimatedHeight > size.height - 8
      ? max(8, anchor.minY - 4 - estimatedHeight)
      : below
    return CGPoint(x: x, y: y)
  }

  var body: some View {
    let list = entries
    VStack(spacing: 4) {
      ForEach(list) { entry in
        if entry.isApart { PanelRule() }
        menuRow(entry)
      }
    }.padding(8).frame(width: Self.width).panelSurface()
      .dropdownKeys(.itemMenu(place), in: ui) { step in
        cursor.move(step, in: list.map(\.id))
      } confirm: {
        if let entry = list.first(where: { $0.id == cursor.id }) { entry.run() }
      }
  }

  private func menuRow(_ entry: Entry) -> some View {
    let isHovered = cursor.id == entry.id
    return Button(action: entry.run) {
      HStack(spacing: 8) {
        leadingIcon(entry.icon, active: isHovered || entry.isEmphasized)
        Text(verbatim: entry.title)
          .font(entry.isEmphasized ? CompanionType.caption.medium : CompanionType.caption.regular)
          .foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let note = entry.note {
          Text(verbatim: note).font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
            .lineLimit(1).truncationMode(.tail).frame(maxWidth: 64, alignment: .trailing)
        }
      }.padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
        .rowSurface(selected: isHovered, hovered: false)
    }.glassControl().onHover { inside in
      if inside { cursor.id = entry.id } else if cursor.id == entry.id { cursor.id = nil }
    }
  }

  @ViewBuilder private func leadingIcon(_ icon: Entry.Icon, active: Bool) -> some View {
    switch icon {
    case .glyph(let name):
      Glyph(name).foregroundStyle(active ? glass.primary : glass.secondary)
    case .agent(let agent):
      if let agent, CommandIcons.agent(agent) != nil || CommandIcons.registryID(agent) != nil {
        IdentityGlyph(icon: .harness(agent)).foregroundStyle(glass.agent)
      } else {
        Glyph("bot").foregroundStyle(glass.agent)
      }
    case .status(let status):
      ItemMark(status: status, isStrong: active)
    }
  }

  private func performStatus(_ status: BotItemStatus) {
    guard let items else { return }
    Task {
      if let problem = await items.setStatus(status, of: place.row.id, bot: place.botID) {
        store.error = problem
      }
    }
  }

  private func performSnooze(until: Date?, othersLastEventId: String) {
    guard let items else { return }
    Task {
      if let problem = await items.snooze(
        place.row.id, othersLastEventId: othersLastEventId, until: until, bot: place.botID)
      {
        store.error = problem
      }
    }
  }

  private static func tomorrowMorning(from now: Date = .now) -> Date {
    let calendar = Calendar.current
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
      let nineAM = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow),
      nineAM > now
    {
      return nineAM
    }
    return now.addingTimeInterval(86_400)
  }
}

/// Custom Elyx status picker popover anchored below the detail page's status pill.
struct ItemStatusMenu: View {
  static let width: CGFloat = 176
  private static let choices: [BotItemStatus] = [.working, .planned, .done, .canceled]

  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let place: ItemStatusPlace
  @State private var cursor = ListCursor<BotItemStatus>()
  @Environment(\.glassPalette) private var glass

  private var visibleStatuses: [BotItemStatus] {
    if Self.choices.contains(place.item.status) { return Self.choices }
    return [place.item.status] + Self.choices
  }

  static func origin(_ place: ItemStatusPlace, in size: CGSize) -> CGPoint {
    let x = max(8, min(place.anchor.maxX - width, size.width - 8 - width))
    let height: CGFloat = 16 + 28 * 5 + 16
    let below = place.anchor.maxY + 4
    let y = below + height > size.height - 8 ? max(8, place.anchor.minY - 4 - height) : below
    return CGPoint(x: x, y: y)
  }

  var body: some View {
    let statuses = visibleStatuses
    VStack(spacing: 4) {
      ForEach(statuses, id: \.self) { status in
        if status == .done, statuses.first != .done { PanelRule() }
        statusRow(status)
      }
    }.padding(8).frame(width: Self.width).panelSurface()
      .dropdownKeys(.itemStatus(place), in: ui) { step in
        cursor.move(step, in: statuses)
      } confirm: {
        if let picked = cursor.id { choose(picked) }
      }
  }

  private func statusRow(_ status: BotItemStatus) -> some View {
    let isCurrent = status == place.item.status
    let isActive = cursor.id == status
    let isSelectable = Self.choices.contains(status) && !isCurrent
    return Button {
      choose(status)
    } label: {
      HStack(spacing: 8) {
        ItemMark(status: status, isStrong: isCurrent || isActive)
        Text(verbatim: status.label)
          .font(isCurrent ? CompanionType.caption.medium : CompanionType.caption.regular)
          .foregroundStyle(glass.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
        if isCurrent {
          Glyph("check").foregroundStyle(glass.primary)
        }
      }.padding(.horizontal, 8).frame(height: 28).contentShape(Rectangle())
        .rowSurface(selected: isActive, hovered: false)
    }.glassControl(disabled: 1).disabled(!isSelectable).onHover { inside in
      if inside, isSelectable { cursor.id = status } else if cursor.id == status { cursor.id = nil }
    }.accessibilityAddTraits(isCurrent ? .isSelected : [])
  }

  private func choose(_ status: BotItemStatus) {
    ui.show(nil)
    guard status != place.item.status, Self.choices.contains(status),
      let items = store.workspaceSource(place.sourceID)?.session.botItems
    else { return }
    Task {
      if let problem = await items.setStatus(status, of: place.item.uid, bot: place.botID) {
        store.error = problem
      }
    }
  }
}

extension CompanionUI {
  /// Item row whose custom action menu is currently open.
  var itemMenuUID: String? {
    if case .itemMenu(let place)? = overlay { return place.row.id }
    return nil
  }

  /// Resolves a right-click point in window coordinates to an item row menu placement.
  func itemMenu(at point: CGPoint) -> ItemMenuPlace? {
    guard let target = itemRowTargets.values.first(where: { $0.frame.contains(point) }) else {
      return nil
    }
    return ItemMenuPlace(
      botID: target.botID, sourceID: target.sourceID, row: target.row, anchor: target.frame, point: point)
  }
}
