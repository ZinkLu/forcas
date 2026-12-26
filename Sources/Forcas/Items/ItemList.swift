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
  @State private var collapsed: Set<BotItemSection.Group> = []
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var items: BotItemsStore { source.session.botItems }

  var body: some View {
    let open = items.openItem(of: bot.id)
    ZStack {
      ItemList(
        ui: ui, store: store, sourceID: source.id, items: items, bot: bot.id, showsAll: $showsAll,
        collapsed: $collapsed
      ) {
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
  @ObservedObject var ui: CompanionUI
  let store: CompanionStore
  let sourceID: String
  let items: BotItemsStore
  let bot: String
  @Binding var showsAll: Bool
  @Binding var collapsed: Set<BotItemSection.Group>
  let choose: (String) -> Void
  @State private var searching = false
  @State private var query = ""
  @FocusState private var searchFocused: Bool
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var spring: Animation? { reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.08) }

  var body: some View {
    let isFirstRead = items.board(of: bot) == nil && items.reading(bot) == .loading
    // The ages move on while the list is open.
    TimelineView(.periodic(from: .now, by: 60)) { time in
      let board = items.board(of: bot, at: time.date)
      content(board: board, at: time.date)
        .floatingGlassBar(edge: .top, spacing: 0) {
          VStack(spacing: 0) {
            header(board: board, isFirstRead: isFirstRead)
            if !searching {
              filterBar(board: board)
            }
          }
        }
    }
    .onChange(of: searchFocused) { _, active in claimEscape(active) }
    .onPreferenceChange(ItemRowFrameKey.self) { ui.itemRowTargets = $0 }
    .onDisappear {
      ui.itemRowTargets = [:]
      if searching, ui.overlay == nil { ui.onEscape = nil }
    }
  }

  private func header(board: BotItemBoard?, isFirstRead: Bool) -> some View {
    HStack(spacing: 4) {
      if searching {
        HStack(spacing: 4) {
          Glyph("search").foregroundStyle(glass.tertiary)
          TextField("Search items", text: $query).glassInput(size: 11).focused($searchFocused)
            .onSubmit {
              if let first = board?.sections(showingAll: showsAll, query: query).first?.rows.first {
                choose(first.id)
              }
            }
            .onExitCommand(perform: closeSearch)
        }.padding(.horizontal, 10).frame(height: 28)
          .liquidGlass(in: Capsule(), interactive: false, focused: searchFocused)
          .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
          .onAppear { searchFocused = true }
        GlassIconButton("Close Search", "x-close", side: 28, iconSize: 12, action: closeSearch)
      } else {
        HStack(spacing: 0) {
          BotDrawerTabs(store: store)
          Spacer(minLength: 0)
        }.frame(maxHeight: .infinity).contentShape(Rectangle()).windowDrag(ui).transition(.opacity)
        GlassIconButton("Search Items", "search", side: 28, iconSize: 12) { searching = true }
      }
    }
    .glassGroup(spacing: 6)
    .drawerHeader()
    .animation(spring, value: searching)
    .overlay(alignment: .bottom) {
      if isFirstRead { LoadingLine(label: "Loading items") }
    }
  }

  // elyx: blocks/bot-items-drawer.elyx#itemFilter
  private func filterBar(board: BotItemBoard?) -> some View {
    HStack(spacing: 4) {
      filter("Open", count: board?.open.count, all: false)
      filter("All", count: board?.total, all: true)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12).padding(.vertical, 4).frame(height: 32)
  }

  private func filter(_ title: String, count: Int?, all: Bool) -> some View {
    let isOn = showsAll == all
    return Button {
      withAnimation(spring) { showsAll = all }
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: title)
          .font(isOn ? CompanionType.caption.medium : CompanionType.caption.regular)
          .foregroundStyle(isOn ? glass.primary : glass.secondary)
        if let count, count > 0 {
          Text(verbatim: "\(count)").font(CompanionType.micro.regular).monospacedDigit()
            .foregroundStyle(isOn ? glass.secondary : glass.tertiary)
        }
      }.padding(.horizontal, 8).frame(height: 24).contentShape(Rectangle())
        .glassBox(
          isOn ? glass.selected : .clear, radius: 8,
          stroke: isOn ? glass.subtle : .clear, width: CompanionLayout.hairline
        )
        .highlightOnHover(radius: 8)
    }.glassControl().accessibilityAddTraits(isOn ? .isSelected : [])
  }

  private func content(board: BotItemBoard?, at now: Date) -> some View {
    let activeQuery = searching ? query : ""
    let sections = board?.sections(showingAll: showsAll, query: activeQuery) ?? []
    let filtering = !activeQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        ForEach(sections) { section in
          sectionBlock(section, board: board, filtering: filtering, at: now)
        }
        if board != nil, sections.isEmpty {
          note(filtering ? "No matching items" : showsAll ? "No items" : "No open items")
        }
        if case .failed(let reason) = items.reading(bot) {
          ItemProblem(text: reason ?? "Couldn’t load items", retry: { items.retry() })
        }
      }.padding(.horizontal, 8).padding(.top, 4).padding(.bottom, 12)
    }.scrollIndicators(.never, axes: [.vertical, .horizontal])
      .softScrollEdges(.top)
      .frame(maxHeight: .infinity, alignment: .top)
  }

  @ViewBuilder
  private func sectionBlock(
    _ section: BotItemSection, board: BotItemBoard?, filtering: Bool, at now: Date
  ) -> some View {
    let isExpanded = filtering || !section.isCollapsible || !collapsed.contains(section.id)
    VStack(alignment: .leading, spacing: 4) {
      ItemSectionHeader(
        section: section, expanded: isExpanded
      ) {
        toggle(section.id)
      }
      if isExpanded {
        ForEach(section.rows) { row in
          rowView(row, in: section.id, at: now)
        }
        if section.id == .closed, showsAll, !filtering, board?.hasMoreClosed == true {
          more
        }
      }
    }
  }

  @ViewBuilder
  private func rowView(_ row: BotItemRow, in group: BotItemSection.Group, at now: Date) -> some View {
    let menuOpen = ui.itemMenuUID == row.id
    let openMenu: (CGRect) -> Void = { anchor in
      let place = ItemMenuPlace(
        botID: bot, sourceID: sourceID, row: row, anchor: anchor,
        point: CGPoint(x: anchor.maxX, y: anchor.maxY))
      ui.toggle(.itemMenu(place), from: anchor)
    }
    Group {
      if group == .needsYou {
        NeedsYouItemCard(
          row: row, now: now, menuOpen: menuOpen,
          choose: { choose(row.id) },
          openWorker: { openWorker($0) },
          openMenu: openMenu)
      } else {
        ItemRow(
          row: row, now: now, menuOpen: menuOpen,
          canQuickDone: row.item.status.isOpen && row.item.status != .needsYou
            && items.access.canManageStatus,
          isUpdating: items.isUpdating(row.id),
          choose: { choose(row.id) },
          openWorker: { openWorker($0) },
          markDone: { markDone(row) },
          openMenu: openMenu)
      }
    }
    .background {
      GeometryReader { proxy in
        Color.clear.preference(
          key: ItemRowFrameKey.self,
          value: [
            row.id: ItemRowTarget(
              botID: bot, sourceID: sourceID, row: row, frame: proxy.frame(in: .named("Companion")))
          ])
      }.allowsHitTesting(false)
    }
  }

  private func toggle(_ group: BotItemSection.Group) {
    guard group.isCollapsible else { return }
    withAnimation(spring) {
      if collapsed.contains(group) { collapsed.remove(group) } else { collapsed.insert(group) }
    }
  }

  private func openWorker(_ jump: BotItemRow.WorkerJump) {
    Task { await store.openWorker(jump.link, source: sourceID) }
  }

  private func markDone(_ row: BotItemRow) {
    Task {
      if let problem = await items.setStatus(.done, of: row.id, bot: bot) {
        store.error = problem
      }
    }
  }

  private func closeSearch() {
    searchFocused = false
    searching = false
    query = ""
  }

  private func claimEscape(_ active: Bool) {
    guard active else {
      if ui.overlay == nil { ui.onEscape = nil }
      return
    }
    ui.onEscape = {
      closeSearch()
      return true
    }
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

/// Collapsible status group header aligned to the drawer's 16 pt icon rail and 36 pt reading column.
// elyx: blocks/bot-items-drawer.elyx#itemSectionHeader
private struct ItemSectionHeader: View {
  let section: BotItemSection
  let expanded: Bool
  let toggle: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if section.id == .needsYou {
      HStack(spacing: 4) {
        Text(verbatim: section.title).font(CompanionType.caption.medium).foregroundStyle(glass.primary)
        Text(verbatim: "\(section.rows.count)")
          .font(CompanionType.micro.medium).monospacedDigit()
          .foregroundStyle(glass.accentQuotaWarnInk)
          .padding(.horizontal, 6).frame(height: 16)
          .background(glass.accentNeedsYouSoft, in: Capsule())
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8).frame(height: 24)
      .accessibilityElement(children: .combine)
      .accessibilityAddTraits(.isHeader)
    } else {
      Button(action: toggle) {
        HStack(spacing: 8) {
          Glyph("chevron-down")
            .foregroundStyle(hovered ? glass.secondary : glass.tertiary)
            .rotationEffect(.degrees(expanded ? 0 : -90))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: expanded)
          HStack(spacing: 4) {
            Text(verbatim: section.title).font(CompanionType.caption.medium)
              .foregroundStyle(hovered ? glass.primary : glass.secondary)
            Text(verbatim: "\(section.rows.count)").font(CompanionType.micro.regular).monospacedDigit()
              .foregroundStyle(glass.tertiary)
          }
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).frame(height: 24).contentShape(Rectangle())
        .glassBox(hovered ? glass.hover : .clear, radius: 4)
      }.glassControl().onHover { hovered = $0 }
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    }
  }
}

/// Elevated decision card for Needs You items. Surfaces the prompt and offers a direct Answer action.
// elyx: blocks/bot-items-drawer.elyx#itemCardNeedsYou
private struct NeedsYouItemCard: View {
  let row: BotItemRow
  let now: Date
  let menuOpen: Bool
  let choose: () -> Void
  let openWorker: (BotItemRow.WorkerJump) -> Void
  let openMenu: (CGRect) -> Void
  @State private var hovered = false
  @State private var hoveredAnswer = false
  @State private var moreFrame: CGRect = .zero
  @Environment(\.glassPalette) private var glass

  private var borderColor: Color {
    if hovered || menuOpen { return glass.amber }
    return glass.increased ? glass.amber : glass.accentNeedsYouBorder
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .top, spacing: 8) {
        ItemMark(status: .needsYou).frame(height: 16)
        Text(verbatim: row.item.title)
          .font(CompanionType.label.medium).foregroundStyle(glass.primary)
          .lineLimit(2).truncationMode(.tail).multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
        ZStack(alignment: .trailing) {
          Text(verbatim: row.age(at: now))
            .font(CompanionType.micro.regular).monospacedDigit().foregroundStyle(glass.tertiary)
            .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            .opacity(hovered || menuOpen ? 0 : 1)
          if hovered || menuOpen {
            Button {
              openMenu(moreFrame)
            } label: {
              Glyph("more-dots").foregroundStyle(menuOpen ? glass.primary : glass.secondary)
                .frame(width: 20, height: 16).highlightOnHover(radius: 4)
            }.glassControl().help("More Actions").accessibilityLabel("More Actions")
              .frameInCompanion { moreFrame = $0 }
          }
        }.frame(minWidth: 20, minHeight: 16, maxHeight: 16)
      }

      if let prompt = row.questionPrompt {
        Text(verbatim: prompt)
          .font(CompanionType.caption.regular).foregroundStyle(glass.secondary)
          .lineLimit(2).truncationMode(.tail).multilineTextAlignment(.leading)
          .padding(.leading, 20).padding(.bottom, 4)
      }

      HStack(spacing: 4) {
        HStack(spacing: 4) {
          Text(verbatim: "#\(row.item.number)")
            .font(CompanionType.micro.regular).monospacedDigit().foregroundStyle(glass.tertiary)
            .fixedSize()
          if row.workers > 0 {
            ItemMetaChip.worker(row: row, openWorker: openWorker)
          }
          if let pr = row.pullRequest {
            ItemMetaChip.pullRequest(pr)
          }
        }.frame(maxWidth: .infinity, alignment: .leading)

        Button(action: choose) {
          Text("Answer").font(CompanionType.micro.medium).foregroundStyle(glass.primary)
            .padding(.horizontal, 8).frame(height: 20)
            .background(
              hoveredAnswer ? glass.accentNeedsYouBorder : glass.accentNeedsYouSoft, in: Capsule()
            )
            .overlay {
              Capsule().strokeBorder(
                glass.increased || hoveredAnswer ? glass.amber : glass.accentNeedsYouBorder,
                lineWidth: glass.increased ? 1 : CompanionLayout.hairline
              ).allowsHitTesting(false)
            }
        }.glassControl().fixedSize().onHover { hoveredAnswer = $0 }
      }.padding(.leading, 20).frame(height: 20)
    }
    .padding(8)
    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .glassBox(
      glass.sheet, radius: 12, stroke: borderColor,
      width: glass.increased || hovered || menuOpen ? 1 : CompanionLayout.hairline
    )
    .onTapGesture(perform: choose)
    .onHover { hovered = $0 }
    .help(ItemWords.hint(row))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(row.item.title)
    .accessibilityValue(ItemWords.accessibilityValue(row, at: now))
  }
}

/// Standard task row for In Progress, Waiting, Planned, Snoozed, Done and Canceled items.
// elyx: blocks/bot-items-drawer.elyx#itemRow
private struct ItemRow: View {
  let row: BotItemRow
  let now: Date
  let menuOpen: Bool
  let canQuickDone: Bool
  let isUpdating: Bool
  let choose: () -> Void
  let openWorker: (BotItemRow.WorkerJump) -> Void
  let markDone: () -> Void
  let openMenu: (CGRect) -> Void
  @State private var hovered = false
  @State private var moreFrame: CGRect = .zero
  @Environment(\.glassPalette) private var glass

  /// Gray for what nobody has to look at now.
  private var isQuiet: Bool { row.isSnoozed || !row.item.status.isOpen }
  private var isActive: Bool { hovered || menuOpen }

  var body: some View {
    let stands = row.item.status == .needsYou || row.isUnread
    HStack(alignment: .top, spacing: 8) {
      ItemMark(status: row.item.status, isQuiet: row.isSnoozed).frame(height: 16)
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .top, spacing: 4) {
          Text(verbatim: row.item.title)
            .font(stands ? CompanionType.label.medium : CompanionType.label.regular)
            .foregroundStyle(isQuiet && !row.isUnread ? glass.secondary : glass.primary)
            .lineLimit(2).truncationMode(.tail).multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
          HStack(spacing: 4) {
            if row.isUnread { ActivityDot(.unread).frame(width: 6, height: 6) }
            let age = row.age(at: now)
            if !age.isEmpty {
              Text(verbatim: age).font(CompanionType.micro.regular).monospacedDigit()
                .foregroundStyle(glass.tertiary)
            }
          }.frame(height: 16).opacity(isActive ? 0 : 1)
        }
        if row.hasContextLine {
          contextLine
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(8)
    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .glassBox(isActive ? glass.hover : .clear, radius: 8)
    .overlay(alignment: .topTrailing) {
      if isActive { hoverActions.padding(4) }
    }
    .opacity(isUpdating ? 0.6 : 1)
    .onTapGesture(perform: choose)
    .onHover { hovered = $0 }
    .help(ItemWords.hint(row))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(row.item.title)
    .accessibilityValue(ItemWords.accessibilityValue(row, at: now))
  }

  private var contextLine: some View {
    HStack(spacing: 4) {
      if let wait = row.wait {
        Text(verbatim: wait).font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
          .lineLimit(1).truncationMode(.tail)
      } else {
        Text(verbatim: "#\(row.item.number)")
          .font(CompanionType.micro.regular).monospacedDigit().foregroundStyle(glass.tertiary)
          .fixedSize()
      }
      if row.workers > 0 {
        ItemMetaChip.worker(row: row, openWorker: openWorker)
      }
      if let pr = row.pullRequest {
        ItemMetaChip.pullRequest(pr)
      } else if let web = row.primaryWebURL {
        ItemMetaChip.web(web)
      }
      Spacer(minLength: 0)
    }.frame(height: 16)
  }

  private var hoverActions: some View {
    HStack(spacing: 2) {
      if canQuickDone {
        Button(action: markDone) {
          Glyph("check").foregroundStyle(glass.secondary)
            .frame(width: 20, height: 20).highlightOnHover(radius: 4)
        }.glassControl().disabled(isUpdating).help("Mark Done").accessibilityLabel("Mark Done")
      }
      Button {
        openMenu(moreFrame)
      } label: {
        Glyph("more-dots").foregroundStyle(menuOpen ? glass.primary : glass.secondary)
          .frame(width: 20, height: 20).highlightOnHover(radius: 4)
      }.glassControl().help("More Actions").accessibilityLabel("More Actions")
        .frameInCompanion { moreFrame = $0 }
    }
    .padding(2).frame(height: 24)
    .glassBox(glass.overlay, radius: 8, stroke: glass.subtle, width: CompanionLayout.hairline)
    .shadow(color: glass.sheetShadow, radius: 4, y: 1)
  }
}

/// Compact interactive badge inside a task row for directly jumping to a live worker, PR, or URL.
// elyx: blocks/bot-items-drawer.elyx#itemMetaChip
private struct ItemMetaChip: View {
  enum Leading {
    case glyph(String)
    case agent(String?)
  }

  let leading: Leading
  let label: String
  let help: String
  let action: (() -> Void)?
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  static func worker(row: BotItemRow, openWorker: @escaping (BotItemRow.WorkerJump) -> Void) -> Self {
    let jump = row.primaryWorker
    let tip =
      if let jump, row.workers == 1 {
        "Open worker: " + jump.title
      } else {
        row.workers == 1 ? "1 worker" : "\(row.workers) workers"
      }
    return Self(
      leading: row.workers == 1 ? .agent(jump?.agent) : .glyph("bot"),
      label: "\(row.workers)", help: tip,
      action: jump.map { target in { openWorker(target) } })
  }

  static func pullRequest(_ pr: BotItemPullRequest) -> Self {
    let tip = ["Open PR #\(pr.number)", ItemWords.state(pr.state)].compactMap { $0 }.joined(separator: " · ")
    return Self(
      leading: .glyph("git-pr"), label: "#\(pr.number)", help: tip,
      action: pr.url.map { url in { ExternalLink.open(url) } })
  }

  static func web(_ web: BotItemRow.WebJump) -> Self {
    Self(leading: .glyph("port-globe"), label: web.title, help: web.url.absoluteString) {
      ExternalLink.open(web.url)
    }
  }

  var body: some View {
    if let action {
      Button(action: action) { chipBody }
        .glassControl().onHover { hovered = $0 }.help(help).fixedSize()
    } else {
      chipBody.help(help).fixedSize()
    }
  }

  private var chipBody: some View {
    HStack(spacing: 4) {
      switch leading {
      case .glyph(let name):
        Glyph(name, size: 10).foregroundStyle(hovered ? glass.primary : glass.secondary)
      case .agent(let agent):
        if let agent, CommandIcons.agent(agent) != nil || CommandIcons.registryID(agent) != nil {
          IdentityGlyph(icon: .harness(agent), size: 10).foregroundStyle(glass.agent)
        } else {
          Glyph("bot", size: 10).foregroundStyle(hovered ? glass.primary : glass.agent)
        }
      }
      Text(verbatim: label).font(CompanionType.micro.medium).monospacedDigit()
        .foregroundStyle(hovered ? glass.primary : glass.secondary)
        .lineLimit(1).truncationMode(.tail)
    }.padding(.horizontal, 4).frame(height: 16).contentShape(Rectangle())
      .glassBox(hovered ? glass.active : glass.accentPrimarySoft, radius: 4)
  }
}

/// The status in the shared 12 pt slot. Amber always means that a person or an Agent has something to do.
// elyx: blocks/bot-items-drawer.elyx#itemMark
struct ItemMark: View {
  let status: BotItemStatus
  /// On the tint of a pill the gray marks need more ink.
  var isStrong = false
  /// Snoozed open items stay quiet in gray until their wake time.
  var isQuiet = false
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
      } else if isQuiet {
        if status == .needsYou {
          Circle().fill(ink).frame(width: 6, height: 6)
        } else {
          Circle().strokeBorder(ink, lineWidth: 2).frame(width: 8, height: 8)
        }
      } else {
        ActivityDot(status == .needsYou ? .needsYou : .working)
      }
    }.frame(width: 12, height: 12).accessibilityHidden(true)
  }
}

// elyx: blocks/bot-items-drawer.elyx#itemPill
struct ItemPill: View {
  let status: BotItemStatus
  var showsChevron = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 4) {
      ItemMark(status: status, isStrong: true)
      Text(verbatim: status.label).font(CompanionType.micro.medium).foregroundStyle(glass.primary)
        .fixedSize()
      if showsChevron {
        Glyph("chevron-down", size: 10).foregroundStyle(glass.secondary)
      }
    }.padding(.leading, 4).padding(.trailing, showsChevron ? 6 : 8).frame(height: 20)
      .background(status == .needsYou ? glass.accentNeedsYouSoft : glass.accentPrimarySoft, in: Capsule())
  }
}
