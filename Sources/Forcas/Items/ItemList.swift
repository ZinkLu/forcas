import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// What a Bot works on, and the page of one item in the same place. The list stays as it was behind the page.
// elyx: blocks/bot-items-drawer.elyx#rightDrawerItems
struct ItemsDrawer: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var store: CompanionStore
  let source: WorkspaceSource
  let bot: OrcaBot
  @State private var showsAll = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var items: BotItemsStore { source.session.botItems }

  var body: some View {
    let open = items.openItem(of: bot.id)
    ZStack {
      ItemList(ui: ui, store: store, items: items, bot: bot.id, showsAll: $showsAll) {
        items.open($0, of: bot.id)
      }
      .opacity(open == nil ? 1 : 0).offset(x: open == nil || reduceMotion ? 0 : -24)
      .allowsHitTesting(open == nil).accessibilityHidden(open != nil)
      if let open {
        ItemDetail(ui: ui, store: store, source: source, bot: bot, uid: open) {
          items.open(nil, of: bot.id)
        }.id(open)
          .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 24)))
      }
    }.animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.1), value: open)
      .drawerSurface(ui)
  }
}

private struct ItemList: View {
  let ui: CompanionUI
  let store: CompanionStore
  let items: BotItemsStore
  let bot: String
  @Binding var showsAll: Bool
  let choose: (String) -> Void
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let isFirstRead = items.board(of: bot) == nil && items.reading(bot) == .loading
    // The ages move on while the list is open.
    TimelineView(.periodic(from: .now, by: 60)) { time in
      content(at: time.date)
    }
    .floatingGlassBar(edge: .top, spacing: 0) {
      HStack(spacing: 0) {
        BotDrawerTabs(store: store)
        Spacer(minLength: 0)
      }
      .glassGroup(spacing: 6)
      .frame(maxHeight: .infinity).contentShape(Rectangle()).windowDrag(ui).drawerHeader()
      .overlay(alignment: .bottom) {
        if isFirstRead { LoadingLine(label: "Loading items") }
      }
    }
  }

  private func content(at now: Date) -> some View {
    let board = items.board(of: bot, at: now)
    let rows = (showsAll ? board?.all : board?.open) ?? []
    return ScrollView {
      LazyVStack(spacing: 0) {
        HStack(spacing: 12) {
          filter("Open", count: board?.open.count, all: false)
          filter("All", count: board?.total, all: true)
          Spacer(minLength: 0)
        }.padding(.horizontal, 8).padding(.top, 4).frame(height: 32)
        ForEach(rows) { row in
          ItemRow(row: row, now: now) { choose(row.id) }
        }
        if board != nil, rows.isEmpty { note(showsAll ? "No items" : "No open items") }
        if showsAll, board?.hasMoreClosed == true { more }
        if case .failed(let reason) = items.reading(bot) {
          ItemProblem(text: reason ?? "Couldn’t load items", retry: { items.retry() })
        }
      }.padding(.horizontal, 8).padding(.bottom, 8)
    }.scrollIndicators(.never, axes: [.vertical, .horizontal])
      .softScrollEdges(.top)
      .frame(maxHeight: .infinity, alignment: .top)
  }

  /// Weight and ink alone say which one is on, so the switch above stays the only control with a shape.
  // elyx: blocks/bot-items-drawer.elyx#itemFilter
  private func filter(_ title: String, count: Int?, all: Bool) -> some View {
    let isOn = showsAll == all
    return Button {
      showsAll = all
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: title).font(isOn ? CompanionType.caption.medium : CompanionType.caption.regular)
          .foregroundStyle(isOn ? glass.primary : glass.secondary)
        if let count, count > 0 {
          Text(verbatim: "\(count)").font(CompanionType.micro.regular).monospacedDigit()
            .foregroundStyle(glass.secondary)
        }
      }.frame(height: 24).contentShape(Rectangle())
    }.glassControl().accessibilityAddTraits(isOn ? .isSelected : [])
  }

  private func note(_ text: String) -> some View {
    Text(verbatim: text).font(CompanionType.caption.regular).foregroundStyle(glass.secondary)
      .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).frame(height: 28)
  }

  // elyx: blocks/bot-items-drawer.elyx#itemShowMore
  private var more: some View {
    let isReading = items.isReadingOlder(bot)
    return Button {
      Task { await items.readOlder(bot) }
    } label: {
      Text(verbatim: isReading ? "Loading…" : "Show More").font(CompanionType.caption.regular)
        .foregroundStyle(glass.secondary).padding(.horizontal, 28)
        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 28).highlightOnHover()
    }.glassControl().disabled(isReading)
  }
}

/// A read that failed. What was read before stays above it.
struct ItemProblem: View {
  let text: String
  let retry: () -> Void
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 4) {
      Text(verbatim: text).font(CompanionType.caption.regular).foregroundStyle(glass.error).lineLimit(3)
        .frame(maxWidth: .infinity, alignment: .leading)
      IconAction("Retry", "refresh", size: 12, svg: true, action: retry).foregroundStyle(glass.secondary)
    }.padding(.leading, 8).padding(.vertical, 4)
  }
}

// elyx: blocks/bot-items-drawer.elyx#itemRow
private struct ItemRow: View {
  let row: BotItemRow
  let now: Date
  let choose: () -> Void
  @Environment(\.glassPalette) private var glass

  /// Gray for what nobody has to look at now.
  private var isQuiet: Bool { row.isSnoozed || !row.item.status.isOpen }

  var body: some View {
    let stands = row.item.status == .needsYou || row.isUnread
    Button(action: choose) {
      HStack(alignment: .top, spacing: 8) {
        ItemMark(status: row.item.status).frame(height: 16)
        VStack(alignment: .leading, spacing: 0) {
          Text(verbatim: row.item.title)
            .font(stands ? CompanionType.label.medium : CompanionType.label.regular)
            .foregroundStyle(isQuiet && !row.isUnread ? glass.secondary : glass.primary)
            .lineLimit(2).truncationMode(.tail).multilineTextAlignment(.leading)
          Text(verbatim: ItemWords.facts(row, at: now)).font(CompanionType.caption.regular)
            .monospacedDigit().foregroundStyle(glass.secondary).lineLimit(1).truncationMode(.head)
            .frame(height: 16)
        }.frame(maxWidth: .infinity, alignment: .leading)
        if row.item.status == .needsYou {
          Glyph("chevron-right").foregroundStyle(glass.tertiary).frame(height: 16)
            .accessibilityHidden(true)
        }
      }.padding(8).contentShape(Rectangle()).highlightOnHover()
    }.glassControl().help(ItemWords.hint(row))
      .accessibilityLabel(row.item.title)
      .accessibilityValue([row.item.status.label, ItemWords.facts(row, at: now)].joined(separator: ", "))
  }
}

/// The status in the shared 12 pt slot. Amber always means that a person or an Agent has something to do.
// elyx: blocks/bot-items-drawer.elyx#itemMark
struct ItemMark: View {
  let status: BotItemStatus
  /// On the tint of a pill the gray marks need more ink.
  var isStrong = false
  @Environment(\.glassPalette) private var glass

  static func icon(_ status: BotItemStatus) -> String? {
    switch status {
    case .needsYou, .working, .planned: nil
    case .waiting: "item-waiting"
    case .done: "check"
    case .canceled: "item-cancelled"
    }
  }

  var body: some View {
    let ink = isStrong ? glass.secondary : glass.tertiary
    Group {
      if let icon = Self.icon(status) {
        Glyph(icon).foregroundStyle(ink)
      } else if status == .planned {
        Circle().strokeBorder(ink, lineWidth: 1).frame(width: 8, height: 8)
      } else {
        ActivityDot(status == .needsYou ? .needsYou : .working)
      }
    }.frame(width: 12, height: 12).accessibilityHidden(true)
  }
}

// elyx: blocks/bot-items-drawer.elyx#itemPill
struct ItemPill: View {
  let status: BotItemStatus
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 4) {
      ItemMark(status: status, isStrong: true)
      Text(verbatim: status.label).font(CompanionType.micro.medium).foregroundStyle(glass.primary)
        .fixedSize()
    }.padding(.leading, 4).padding(.trailing, 8).frame(height: 20)
      .background(status == .needsYou ? glass.accentNeedsYouSoft : glass.accentPrimarySoft, in: Capsule())
  }
}
