import AppKit
import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// One item in place of the list. Title and status come from the list, the rest fills in behind them.
// elyx: blocks/bot-item-detail.elyx#rightDrawerItemProgress
struct ItemDetail: View {
  @ObservedObject var ui: CompanionUI
  let store: CompanionStore
  let source: WorkspaceSource
  let bot: OrcaBot
  let uid: String
  let back: () -> Void
  /// Why a linked file did not open.
  @State private var problem: LinkedFile?
  @State private var showsAllLinks = false
  /// The question that got the last answer from here.
  @State private var answered: BotItemQuestion?
  @State private var hoveredBack = false
  @State private var statusFrame: CGRect = .zero
  @Environment(\.glassPalette) private var glass

  private var items: BotItemsStore { source.session.botItems }

  var body: some View {
    let page = items.page(of: uid)
    let item = page?.item ?? items.board(of: bot.id)?.all.first { $0.id == uid }?.item
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if let item { summary(item) }
        if let page { question(page) }
        if let goal = item?.doneMeans { block("Done means") { goalText(goal) } }
        if let page {
          let chat = linkedChat(of: page.item)
          if chat != nil || !page.chips.isEmpty { block("Links") { links(page, chat: chat) } }
          if !page.activity.isEmpty { block("Activity") { activity(page) } }
        }
        if case .failed(let reason) = items.readingPage(of: uid) {
          ItemProblem(text: reason ?? "Couldn’t load this item", retry: { items.retry() })
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 16)
    }.scrollIndicators(.never, axes: [.vertical, .horizontal])
      .softScrollEdges(.top)
      .floatingGlassBar(edge: .top, spacing: 0) { header(item) }
      .onAppear(perform: claimEscape)
      // Every overlay takes Escape for itself and leaves nothing behind.
      .onChange(of: ui.overlay == nil) { _, isClear in if isClear { claimEscape() } }
      .onDisappear { if ui.overlay == nil { ui.onEscape = nil } }
  }

  /// A field keeps its own Escape, the composer beside the drawer included.
  private func claimEscape() {
    ui.onEscape = {
      guard !(NSApp.keyWindow?.firstResponder is NSText) else { return false }
      back()
      return true
    }
  }

  private func header(_ item: BotItem?) -> some View {
    HStack(spacing: 6) {
      Button(action: back) {
        HStack(spacing: 4) {
          Glyph("arrow-left").foregroundStyle(hoveredBack ? glass.primary : glass.secondary)
          Text("Items").font(CompanionType.label.medium).foregroundStyle(glass.primary)
        }.padding(.leading, 8).padding(.trailing, 10).frame(height: 28).contentShape(Capsule())
      }.liquidGlassControl()
        .liquidGlass(in: Capsule(), interactive: true)
        .onHover { hoveredBack = $0 }
        .help("Back to Items").accessibilityLabel("Back to Items")
      Spacer(minLength: 4)
      if let item { statusControl(item) }
    }
    .glassGroup(spacing: 6)
    .frame(maxHeight: .infinity).contentShape(Rectangle()).windowDrag(ui).drawerHeader()
    .overlay(alignment: .bottom) {
      if items.readingPage(of: uid) == .loading, items.page(of: uid) == nil {
        LoadingLine(label: "Loading item")
      }
    }
  }

  private func summary(_ item: BotItem) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: item.title).font(CompanionType.body.medium).foregroundStyle(glass.primary)
        .lineLimit(3).truncationMode(.tail).textSelection(.enabled).help(item.title)
      HStack(spacing: 8) {
        TimelineView(.periodic(from: .now, by: 60)) { time in
          let age = BotItemRow.age(item.activity(at: time.date), at: time.date)
          Text(verbatim: ["#\(item.number)", age].filter { !$0.isEmpty }.joined(separator: " · "))
            .font(CompanionType.caption.regular).monospacedDigit().foregroundStyle(glass.secondary)
        }
        Spacer(minLength: 0)
        IconAction("Open in Orca", "external-open", size: 12, svg: true) { openOrca(item) }
          .foregroundStyle(glass.tertiary).frame(height: 16)
      }
    }.padding(.leading, 8)
  }

  private func openOrca(_ item: BotItem) { ui.openItem(item.number, of: bot.id) }

  @ViewBuilder private func statusControl(_ item: BotItem) -> some View {
    if items.access.canManageStatus {
      Button {
        let place = ItemStatusPlace(botID: bot.id, sourceID: source.id, item: item, anchor: statusFrame)
        ui.toggle(.itemStatus(place), from: statusFrame)
      } label: {
        ItemPill(status: item.status, showsChevron: true).contentShape(Capsule())
      }.glassControl()
        .frameInCompanion { statusFrame = $0 }
        .help("Change Status")
        .accessibilityLabel("Status: \(item.status.label)")
    } else {
      ItemPill(status: item.status)
    }
  }

  private func linkedChat(of item: BotItem) -> BotItem.Chat? {
    guard let chat = item.chat, ui.canJumpToItemChat(chat, bot: bot.id, source: source.id) else {
      return nil
    }
    return chat
  }

  @ViewBuilder private func question(_ page: BotItemPageView) -> some View {
    if let question = page.question {
      ItemQuestionForm(
        question: question, status: status(of: question), canAnswer: items.access.canAnswer,
        submit: { picks in
          answered = question
          Task { await items.send(picks, to: question, of: uid) }
        },
        openOrca: { openOrca(page.item) }
      ).id(question.eventId)
    } else if page.asksElsewhere {
      notice("Answer this one in Orca", page.item).padding(.horizontal, 8)
    }
  }

  /// A question that took the place of the answered one says so, until it gets an answer itself.
  private func status(of question: BotItemQuestion) -> BotItemAnswerStatus? {
    if let status = items.answer(to: question, of: uid) { return status }
    guard let answered, answered.eventId != question.eventId,
      items.answer(to: answered, of: uid)?.problem == .changed
    else { return nil }
    return .failed(.changed)
  }

  private func block<Content: View>(
    _ title: String, @ViewBuilder _ content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: title).font(CompanionType.caption.medium).foregroundStyle(glass.secondary)
      content()
    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
  }

  private func goalText(_ text: String) -> some View {
    Text(verbatim: text).font(CompanionType.caption.regular).foregroundStyle(glass.primary)
      .lineLimit(4).truncationMode(.tail).textSelection(.enabled).help(text)
  }

  private func notice(_ text: String, _ item: BotItem) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: text).font(CompanionType.caption.regular).foregroundStyle(glass.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Button("Open in Orca") { openOrca(item) }.buttonStyle(ChatActionStyle(.compact)).fixedSize()
    }
  }

  // MARK: - Links

  @ViewBuilder private func links(_ page: BotItemPageView, chat: BotItem.Chat?) -> some View {
    let hidden = showsAllLinks ? 0 : page.chips.count - BotItemChip.preview
    ChipFlow(limit: .infinity) {
      if let chat {
        ItemChatChip(chat: chat) { ui.openItemChat(chat, bot: bot.id, source: source.id) }
      }
      ForEach(hidden > 0 ? Array(page.chips.prefix(BotItemChip.preview)) : page.chips) { chip in
        ItemLink(chip: chip) { follow(chip) }
      }
      if hidden > 0 {
        Button {
          showsAllLinks = true
        } label: {
          Text(verbatim: "+\(hidden)").font(CompanionType.caption.regular).monospacedDigit()
            .foregroundStyle(glass.secondary).padding(.horizontal, 8).frame(height: 24).highlightOnHover()
        }.glassControl().help("Show All").accessibilityLabel("Show \(hidden) more links")
      }
    }
    if let text = problem?.problem {
      if problem == .outside {
        notice(text, page.item)
      } else {
        Text(verbatim: text).font(CompanionType.caption.regular).foregroundStyle(glass.error)
      }
    }
  }

  private func follow(_ chip: BotItemChip) {
    problem = nil
    switch chip.target {
    case .worker(let link, _, _):
      if let link { Task { await store.openWorker(link, source: source.id) } }
    case .pullRequest(let url, _): if let url { ExternalLink.open(url) }
    case .web(let url): ExternalLink.open(url)
    case .file(let path):
      Task {
        let result = await store.openLinkedFile(path)
        problem = result == .opened ? nil : result
      }
    }
  }

  // MARK: - Activity

  private func activity(_ page: BotItemPageView) -> some View {
    TimelineView(.periodic(from: .now, by: 60)) { time in
      VStack(alignment: .leading, spacing: 0) {
        ForEach(page.activity) { trace in
          ItemEvent(
            fact: [ItemWords.fact(trace.content, bot: bot.name), BotItemRow.age(trace.at, at: time.date)]
              .filter { !$0.isEmpty }.joined(separator: " · "),
            text: ItemWords.text(trace.content), isLast: trace.id == page.activity.last?.id)
        }
      }
    }
  }
}

// elyx: blocks/bot-item-detail.elyx#itemEvent
private struct ItemEvent: View {
  let fact: String
  let text: String?
  let isLast: Bool
  @Environment(\.glassPalette) private var glass

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(verbatim: fact).foregroundStyle(glass.secondary).monospacedDigit().lineLimit(2)
      if let text {
        Text(verbatim: text).foregroundStyle(glass.primary).lineLimit(4).truncationMode(.tail)
          .textSelection(.enabled).help(text)
      }
    }.font(CompanionType.caption.regular).padding(.leading, 20).padding(.bottom, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(alignment: .topLeading) {
        ZStack(alignment: .top) {
          if !isLast {
            Rectangle().fill(glass.strong).frame(width: 1).frame(maxHeight: .infinity).padding(.top, 8)
          }
          Circle().fill(glass.tertiary).frame(width: 4, height: 4).padding(.top, 6)
        }.frame(width: 12).accessibilityHidden(true)
      }
  }
}

/// One linked thing. Only a Worker carries a mark for its state.
// elyx: blocks/bot-item-detail.elyx#itemLink
private struct ItemLink: View {
  let chip: BotItemChip
  let open: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  private var help: String {
    switch chip.target {
    case .worker(let link, _, _): link == nil ? chip.title + " · Never started" : chip.title
    case .pullRequest(_, let state):
      [chip.title, ItemWords.state(state)].compactMap { $0 }.joined(separator: " · ")
    case .file(let path): path
    case .web(let url): url.absoluteString
    }
  }

  var body: some View {
    Button(action: open) {
      HStack(spacing: 4) {
        icon
        Text(verbatim: chip.title).font(CompanionType.caption.regular).foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail)
        if case .worker(_, let state, _) = chip.target { mark(state) }
      }.padding(.horizontal, 8).frame(height: 24).contentShape(Rectangle())
        .glassBox(hovered && chip.isEnabled ? glass.active : glass.accentPrimarySoft)
    }.glassControl().disabled(!chip.isEnabled).onHover { hovered = $0 }.help(help)
  }

  @ViewBuilder private var icon: some View {
    switch chip.target {
    case .worker(_, _, let agent):
      if let agent, CommandIcons.agent(agent) != nil || CommandIcons.registryID(agent) != nil {
        IdentityGlyph(icon: .harness(agent)).foregroundStyle(glass.agent)
      } else {
        Glyph("bot").foregroundStyle(glass.agent)
      }
    case .pullRequest: Glyph("git-pr").foregroundStyle(glass.secondary)
    case .file: FileIcon(kind: FileKind(name: chip.title))
    case .web: Glyph("port-globe").foregroundStyle(glass.secondary)
    }
  }

  @ViewBuilder private func mark(_ state: BotItemLink.Worker.State) -> some View {
    switch state {
    case .working: ActivityDot(.working).frame(width: 12, height: 12).accessibilityLabel("Working")
    case .completed: Glyph("check").foregroundStyle(glass.secondary).accessibilityLabel("Completed")
    case .failed: Glyph("alert-circle").foregroundStyle(glass.error).accessibilityLabel("Failed")
    case .stopped: Glyph("minus").foregroundStyle(glass.secondary).accessibilityLabel("Stopped")
    // The record could not be read, which says nothing about the work.
    case .unknown, .missing: EmptyView()
    }
  }
}

/// Direct jump chip to the Bot chat where this item lives.
// elyx: blocks/bot-item-detail.elyx#itemLinkChat
private struct ItemChatChip: View {
  let chat: BotItem.Chat
  let open: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  private var title: String { chat.title ?? (chat.kind == .home ? "Main Chat" : "Chat") }

  var body: some View {
    Button(action: open) {
      HStack(spacing: 4) {
        Glyph("chat-bubble").foregroundStyle(glass.secondary)
        Text(verbatim: title).font(CompanionType.caption.regular).foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail)
      }.padding(.horizontal, 8).frame(height: 24).contentShape(Rectangle())
        .glassBox(hovered ? glass.active : glass.accentPrimarySoft)
    }.glassControl().onHover { hovered = $0 }.help("Open chat: " + title)
  }
}

/// Chips from left to right, in as many lines as they need.
struct ChipFlow: Layout {
  var limit: CGFloat = 176
  var gap: CGFloat = 4

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let frames = frames(subviews.map { size($0, within: proposal.width) }, within: proposal.width)
    return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let frames = frames(subviews.map { size($0, within: bounds.width) }, within: bounds.width)
    for (view, frame) in zip(subviews, frames) {
      view.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size))
    }
  }

  private func size(_ view: LayoutSubview, within width: CGFloat?) -> CGSize {
    let most = min(limit, width ?? limit)
    let ideal = view.sizeThatFits(.unspecified)
    return ideal.width <= most ? ideal : view.sizeThatFits(ProposedViewSize(width: most, height: nil))
  }

  func frames(_ sizes: [CGSize], within width: CGFloat?) -> [CGRect] {
    let width = width ?? .infinity
    var (x, y, line) = (CGFloat.zero, CGFloat.zero, CGFloat.zero)
    return sizes.map { size in
      if x > 0, x + size.width > width {
        x = 0
        y += line + gap
        line = 0
      }
      defer {
        x += size.width + gap
        line = max(line, size.height)
      }
      return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
  }
}
