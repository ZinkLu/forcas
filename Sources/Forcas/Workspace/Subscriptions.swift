import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

struct QuotaRing: View {
  let entry: Subscription?
  var size: CGFloat = 16
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let value = entry?.percent ?? 0
    ZStack {
      Circle().strokeBorder(glass.quota, lineWidth: 1.5)
      Circle().inset(by: 0.75).trim(from: 0, to: CGFloat(value) / 100)
        .stroke(value >= 80 ? glass.warning : glass.secondary, style: .init(lineWidth: 1.5, lineCap: .round))
        .rotationEffect(.degrees(-90))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: value)
      if let entry {
        IdentityGlyph(icon: AgentLabel.icon(entry.account.provider), size: size * 0.5)
          .foregroundStyle(glass.agent)
      }
    }.frame(width: size, height: size)
  }
}

struct SubscriptionTrigger: View {
  @ObservedObject var center: SubscriptionCenter
  @ObservedObject var ui: CompanionUI
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let entry = center.pinned.first ?? center.entries.first
    let value = entry.map { "\($0.percent)%" } ?? "—"
    Button {
      ui.toggle(.subscriptions, from: ui.anchors["subscriptions"])
    } label: {
      HStack(spacing: 4) {
        QuotaRing(entry: entry)
        Text(verbatim: value).font(CompanionType.micro.regular)
          .foregroundStyle(glass.secondary).contentTransition(.numericText())
      }.frame(minWidth: 42).headerCapsule(glass, active: ui.overlay == .subscriptions)
    }.glassControl().saveAnchor("subscriptions", in: ui)
      .help("Subscriptions").accessibilityLabel("Subscriptions").accessibilityValue(value)
  }
}

/// Every account on every host. The order of the cards is that of Usage.
// elyx: blocks/subscriptions-popover.elyx#subscriptionsPopover
struct SubscriptionsPanel: View {
  static let width: CGFloat = 376

  let ui: CompanionUI
  @ObservedObject var center: SubscriptionCenter
  /// Only the accounts with an open eye.
  @State private var shownOnly = false
  /// Ages are written in minutes, so the panel does not have to know the time any better.
  @State private var now = Date.now
  @State private var carrier = RowCarrier<Subscription.ID>()
  @GestureState private var isPressed = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var spring: Animation? { reduce ? nil : .sidebar }
  private var cards: [Subscription] { shownOnly ? center.pinned : center.entries }

  var body: some View {
    let cards = cards
    VStack(spacing: 8) {
      heading
      if !cards.isEmpty { ages(of: cards) }
      PanelRule()
      if !cards.isEmpty {
        list(cards)
        PanelRule()
      }
      if center.hasFailed {
        Text("Refresh failed").font(CompanionType.caption.regular).foregroundStyle(glass.error)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).frame(height: 16)
      }
      HStack(spacing: 8) {
        Text("Show in Notch").font(CompanionType.caption.regular).foregroundStyle(glass.secondary)
        Spacer(minLength: 0)
        GlassSwitch(name: "Show in Notch", value: $center.showInPill)
      }.padding(.horizontal, 8).frame(height: 24)
        .help("Cycle accounts in the notch independently of sidebar visibility")
    }.padding(12).frame(width: Self.width).panelSurface(radius: 16)
      .task {
        if runtime, !center.refreshing { await center.refresh(ui.store.directory) }
      }
      .task {
        while !Task.isCancelled {
          now = .now
          try? await Task.sleep(for: .seconds(30))
        }
      }
  }

  private var heading: some View {
    HStack(spacing: 8) {
      Text("Subscriptions").font(CompanionType.label.medium).foregroundStyle(glass.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
      Segments(
        values: [false, true], selection: shownOnly, height: 24, width: { $0 ? 48 : 32 },
        title: { $0 ? "Shown" : "All" }
      ) { shown in
        withAnimation(spring) { shownOnly = shown }
      }.fixedSize()
      RowButton("Refresh", "refresh", tint: glass.secondary) {
        Task { await center.refresh(ui.store.directory, manual: true) }
      }.highlightOnHover(radius: 4).disabled(center.refreshing)
    }.padding(.horizontal, 8).frame(height: 24)
  }

  private func ages(of cards: [Subscription]) -> some View {
    HStack(spacing: 8) {
      Text(verbatim: SubscriptionCenter.scope(of: cards)).fixedSize()
      Spacer(minLength: 0)
      Text(verbatim: center.freshness(of: cards, at: now)).truncationMode(.middle)
    }.font(CompanionType.micro.regular).foregroundStyle(glass.secondary).lineLimit(1)
      .padding(.horizontal, 8).frame(height: 16)
  }

  // MARK: Cards

  private func list(_ cards: [Subscription]) -> some View {
    let plan = carrier.held.flatMap { DragPlan($0.id, in: cards) }
    let place = plan.flatMap(carrier.place(in:))
    // On its way to its place the card already has all of its room again, with a rule on both sides.
    let slot = carrier.held?.isLanding == false ? place : nil
    let rows = plan.flatMap { plan in place.map { plan.arranged(cards, at: $0) } } ?? cards
    let height = min(SubscriptionMetrics.longest, SubscriptionMetrics.height(of: cards, isHeld: slot != nil))
    return ScrollViewReader { reader in
      ScrollView {
        VStack(spacing: 0) {
          ForEach(Array(rows.enumerated()), id: \.element.id) { index, card in
            VStack(spacing: 0) {
              if SubscriptionMetrics.hasRule(above: index, of: rows.count, slot: slot) { PanelRule() }
              row(card)
            }.transition(.opacity)
          }
        }.animation(spring, value: place).animation(spring, value: slot)
          .frameInCompanion { carrier.listMoved(to: $0.minY) }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal]).frame(height: height)
        .overlay(alignment: .topLeading) {
          if let held = carrier.held, let plan, let card = cards.first(where: { $0.id == held.id }) {
            lifted(card, isLanding: held.isLanding, plan)
          }
        }
        .carriesRows(
          carrier, pressed: isPressed, reader: reader, animation: reduce ? nil : .easeOut(duration: 0.14))
    }
  }

  /// The card moves by everything but its eye.
  private func row(_ card: Subscription) -> some View {
    let isHeld = carrier.held?.id == card.id
    return SubscriptionCard(entry: card, now: now, isShown: isShown(card))
      .contentShape(Rectangle()).gesture(drag(card.id))
      .overlay(alignment: .topTrailing) { eye(card).padding(8) }
      .opacity(card.isOffline ? 0.72 : 1).hiddenAtOnce(isHeld)
      .background { if isHeld { DropSlot() } }
  }

  private func lifted(_ card: Subscription, isLanding: Bool, _ plan: DragPlan<Subscription.ID>) -> some View {
    let height = SubscriptionMetrics.height(of: card)
    return SubscriptionCard(entry: card, now: now, isShown: isShown(card), isLifted: true)
      .overlay(alignment: .topTrailing) { eye(card).padding(8) }
      .opacity(card.isOffline ? 0.72 : 1)
      .frame(width: isLanding ? 352 : 344, height: height).background { LiftedSurface() }
      .offset(x: isLanding ? 0 : 4, y: carrier.offset(in: plan, height: height))
      .allowsHitTesting(false).accessibilityHidden(true)
      .transition(.asymmetric(insertion: .offset(x: -4), removal: .identity))
  }

  private func eye(_ card: Subscription) -> some View {
    let isShown = isShown(card)
    return RowButton(
      isShown ? "Hide from Sidebar" : "Show in Sidebar", isShown ? "eye" : "eye-off",
      tint: isShown ? glass.primary : glass.tertiary
    ) {
      withAnimation(spring) { center.togglePin(card.id) }
    }.highlightOnHover().accessibilityValue(card.title)
  }

  private func isShown(_ card: Subscription) -> Bool { center.pinnedIDs.contains(card.id) }

  private func drag(_ id: Subscription.ID) -> some Gesture {
    carrier.gesture(
      id, pressed: $isPressed,
      .init(ui: ui, animation: spring, plan: { DragPlan($0, in: cards) }) { plan, place in
        center.move(plan.id, before: plan.follower(at: place))
      })
  }
}

/// A line across a panel. The gaps of the panel stay the same above and below it.
private struct PanelRule: View {
  var inset: CGFloat = 8
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Rectangle().fill(glass.strong).frame(height: glass.increased ? 1 : CompanionLayout.hairline)
      .padding(.horizontal, inset).frame(height: SubscriptionMetrics.rule)
  }
}

/// One account, where it is signed in and how full its windows are.
// elyx: blocks/subscriptions-popover.elyx#subscriptionsPopover.subList.cardCodex
private struct SubscriptionCard: View {
  let entry: Subscription
  let now: Date
  let isShown: Bool
  var isLifted = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let lines = entry.lines(at: now)
    VStack(spacing: 8) {
      head
      ForEach(Array(stride(from: 0, to: lines.count, by: 2)), id: \.self) { index in
        HStack(spacing: 12) {
          UsageMeter(line: lines[index])
          if index + 1 < lines.count { UsageMeter(line: lines[index + 1]) }
        }.padding(.leading, 16)
      }
    }.padding(8).opacity(isShown ? 1 : 0.52)
  }

  private var head: some View {
    HStack(spacing: 8) {
      HStack(spacing: 4) {
        Glyph("grip-vertical").foregroundStyle(isLifted ? glass.secondary : glass.tertiary)
          .opacity(isLifted ? 0.9 : 0.42)
        IdentityGlyph(icon: AgentLabel.icon(entry.account.provider)).foregroundStyle(glass.agent)
      }
      HStack(spacing: 4) {
        Text(verbatim: entry.title).font(CompanionType.caption.medium).foregroundStyle(glass.primary)
          .layoutPriority(1)
        if let owner {
          Text(verbatim: owner).font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
        }
      }.lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
      TagWidth(limit: 152) { hosts }.layoutPriority(1)
      // The eye lies on top, outside of what moves the card.
      Color.clear.frame(width: 24)
    }.frame(height: 24)
  }

  private var owner: String? {
    entry.account.email?.split(separator: "@").first.map { $0 + "@" } ?? entry.account.displayName
  }

  private var hosts: some View {
    HStack(spacing: 4) {
      Glyph(entry.logins.first?.isLocal == true ? "laptop" : "server")
      Text(verbatim: entry.hosts.joined(separator: " · ")).font(CompanionType.micro.regular)
        .lineLimit(1).truncationMode(.tail)
    }.foregroundStyle(glass.secondary).padding(.horizontal, 8).frame(height: 16)
      .background(glass.hover, in: Capsule())
      .help(entry.hosts.joined(separator: ", "))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Signed in on " + entry.hosts.joined(separator: ", "))
  }
}

/// One window and how much of it is used up.
private struct UsageMeter: View {
  let line: UsageLine
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let percent = line.percent ?? 0
    VStack(spacing: 4) {
      HStack(spacing: 4) {
        Text(verbatim: line.label).lineLimit(1).truncationMode(.tail).foregroundStyle(glass.secondary)
        Spacer(minLength: 0)
        Text(verbatim: line.value).fontWeight(percent >= 80 ? .semibold : .regular).fixedSize()
          .foregroundStyle(glass.usage(percent)).contentTransition(.numericText())
      }.font(CompanionType.micro.regular).frame(height: 16)
      ZStack(alignment: .leading) {
        if line.percent != nil {
          Capsule().fill(glass.quota)
          GeometryReader { track in
            Capsule().fill(fill(percent)).frame(width: track.size.width * CGFloat(percent) / 100)
              .animation(reduce ? nil : .easeInOut(duration: 0.32), value: percent)
          }
        }
      }.frame(height: 4)
    }.frame(maxWidth: .infinity).help(line.help ?? "")
      .accessibilityElement(children: .combine)
  }

  private func fill(_ percent: Int) -> Color {
    percent >= 90 ? glass.error : percent >= 80 ? glass.warning : glass.accentQuotaFill
  }
}

/// What stands behind a number in Usage: its window, when that begins again, and the hosts that were read.
// elyx: blocks/subscriptions-popover.elyx#usageTooltip
struct UsageTooltip: View {
  static let width: CGFloat = 200

  let entry: Subscription
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let line = entry.mainLine()
    VStack(spacing: 4) {
      HStack(spacing: 8) {
        IdentityGlyph(icon: AgentLabel.icon(entry.account.provider)).foregroundStyle(glass.agent)
        Text(verbatim: entry.title).font(CompanionType.caption.medium).foregroundStyle(glass.primary)
          .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
        Text(verbatim: line?.value ?? "—").font(CompanionType.caption.regular).fontWeight(.semibold)
          .foregroundStyle(glass.usage(entry.fill ?? 0)).fixedSize()
      }.frame(height: 20)
      if let line {
        Text(verbatim: line.help ?? line.label).lineLimit(1).truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading).frame(height: 16)
      }
      PanelRule(inset: 0)
      ForEach(entry.logins) { login in
        HStack(spacing: 8) {
          Glyph(login.isLocal ? "laptop" : "server")
          Text(verbatim: login.label).lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
          Text(verbatim: Subscription.age(login.readAt)).fixedSize()
        }.frame(height: 16)
      }
    }.font(CompanionType.micro.regular).foregroundStyle(glass.secondary)
      .padding(.horizontal, 12).padding(.vertical, 8).frame(width: Self.width).panelSurface()
  }
}

/// Places the tooltip above its account, or beside Usage on the rail.
struct UsageHint: View {
  let ui: CompanionUI
  @ObservedObject var center: SubscriptionCenter
  @ObservedObject var hover: RailHover
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let account = hover.account
    ZStack(alignment: .topLeading) {
      if let account, let entry = center.entries.first(where: { $0.id == account.id }) {
        let corner = Self.corner(for: account.anchor, usage: ui.anchors["usage"], in: ui.companion)
        UsageTooltip(entry: entry).frame(height: corner.y, alignment: .bottom).offset(x: corner.x)
          .id(entry.id).transition(.opacity)
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .allowsHitTesting(false).accessibilityHidden(true)
      .animation(reduce ? nil : .easeOut(duration: 0.12), value: account?.id)
  }

  /// The lower left corner of the tooltip.
  static func corner(for account: CGRect, usage: CGRect?, in layout: CompanionLayout) -> CGPoint {
    guard !layout.minimal else {
      return CGPoint(x: CompanionLayout.rail + 4, y: (usage ?? account).maxY)
    }
    let right = layout.size.width - 8 - UsageTooltip.width
    return CGPoint(
      x: min(right, max(8, account.minX - 8)), y: layout.size.height - CompanionLayout.footer)
  }
}
