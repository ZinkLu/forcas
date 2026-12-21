import ForcasChatUI
import ForcasCore
import SwiftUI

struct DynamicIslandShape: Shape {
  var top: CGFloat
  var bottom: CGFloat
  var animatableData: AnimatablePair<CGFloat, CGFloat> {
    get { .init(top, bottom) }
    set {
      top = newValue.first
      bottom = newValue.second
    }
  }

  func path(in rect: CGRect) -> Path {
    let limit = min(rect.width, rect.height) / 2
    let upper = min(limit, max(0, top))
    let lower = min(limit, max(0, bottom))
    return Path(
      roundedRect: rect,
      cornerRadii: .init(
        topLeading: upper, bottomLeading: lower,
        bottomTrailing: lower, topTrailing: upper), style: .continuous)
  }
}

struct IndicatorProfile: Equatable {
  let idle: Bool
  let quota: Bool
  let attention: Bool

  @MainActor init(_ store: CompanionStore) {
    let subscriptions = store.subscriptions
    quota = subscriptions.showInPill && !subscriptions.pinned.isEmpty
    idle = store.snapshot.indicator.isIdle && !quota
    attention = store.snapshot.indicator.waitingCount > 0
  }

  func rect(on screen: DisplayGeometry, floating: Bool) -> CGRect {
    screen.indicator(idle: idle, quota: quota, floating: floating, needsYou: attention)
  }
}

/// A single material sits behind both the panel and the indicator throughout the morph.
struct IslandMaterial: View {
  let companion: CGFloat
  let notch: CGFloat
  let profile: IndicatorProfile
  @Environment(\.colorScheme) private var scheme
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.accessibilityReduceTransparency) private var reduce

  var body: some View {
    let glass = Glass(scheme)
    let blur = runtime && !reduce
    let pill = profile.idle ? glass.ink(0xF7F9FD, 0x191B21, 0.72, 0.74) : glass.pill
    ZStack {
      if blur && notch < 1 {
        Frost(behind: true)
      } else if reduce {
        glass.shell
      }
      if companion + notch < 1 {
        pill
          .overlay {
            if profile.attention && !profile.quota {
              glass.ink(0xFFF9EF, 0x2A2114, 0.45)
            }
          }
          .opacity(1 - companion - notch)
      }
      if companion > 0 { glass.shell.opacity((blur ? 0.78 : 1) * companion) }
      if notch > 0 { glass.notchBackground.opacity(notch) }
    }.allowsHitTesting(false)
  }
}

struct IslandIndicator: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var subscriptions: SubscriptionCenter
  let notchWidth: CGFloat
  let hosted: Bool
  @Environment(\.colorScheme) private var scheme
  @State private var hovering = false

  init(ui: CompanionUI, notchWidth: CGFloat = 0, hosted: Bool = false) {
    self.ui = ui
    store = ui.store
    subscriptions = ui.store.subscriptions
    self.notchWidth = notchWidth
    self.hosted = hosted
  }

  private var notch: Bool { notchWidth > 0 }
  private var glass: Glass { Glass(scheme) }
  private var profile: IndicatorProfile { IndicatorProfile(store) }
  private var state: IndicatorSnapshot { store.snapshot.indicator }
  private var emphasis: Bool { profile.attention && !profile.quota }
  private var edge: Color {
    if emphasis { return glass.attentionEdge }
    return notch ? .clear : glass.pillEdge
  }
  private var split: some View {
    Rectangle().fill(notch ? Color.white.opacity(0.14) : (emphasis ? glass.attentionEdge : glass.subtle))
      .frame(width: 1, height: 12)
  }

  var body: some View {
    GeometryReader { geometry in
      let radius: CGFloat = notch ? 16 : geometry.size.height / 2
      let outline = DynamicIslandShape(top: notch ? 0 : radius, bottom: radius)
      Group {
        if notch { wings(width: geometry.size.width) } else { floating }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background {
        if !hosted { IslandMaterial(companion: 0, notch: notch ? 1 : 0, profile: profile) }
        Color.clear.contentShape(outline).onTapGesture { ui.onExpand() }
      }
      .clipShape(outline)
      .overlay {
        outline.stroke(edge, lineWidth: 1).clipShape(outline).allowsHitTesting(false)
        if !notch {
          Capsule().inset(by: 0.5).strokeBorder(
            LinearGradient(colors: [glass.shellHighlight, .clear], startPoint: .top, endPoint: .center),
            lineWidth: CompanionLayout.hairline
          ).allowsHitTesting(false)
        }
      }
      .contentShape(outline)
      .onHover { hovering = $0 }
      .windowDrag(ui)
    }
  }

  private func wings(width: CGFloat) -> some View {
    let wing = max(0, (width - notchWidth) / 2)
    return HStack(spacing: 0) {
      HStack(spacing: 8) {
        side(bot: true)
        if profile.quota {
          split
          ticker
        }
      }.padding(.leading, 12).padding(.trailing, profile.idle ? 0 : 8)
        .frame(width: wing, alignment: .leading).clipped()
      Circle().fill(glass.ink(0x151820, 0x151820))
        .overlay { Circle().strokeBorder(.white.opacity(0.14), lineWidth: 0.75) }
        .frame(width: 8, height: 8).frame(width: notchWidth).allowsHitTesting(false)
      HStack(spacing: 8) {
        side(bot: false)
        badge
      }.padding(.leading, profile.idle ? 0 : 8).padding(.trailing, 12)
        .frame(width: wing, alignment: .trailing).clipped()
    }
  }

  private var floating: some View {
    // Share the extra width of a three-digit meter across the five gaps, preserving native
    // text sizes and the two 12-point status marks when a completion count is also present.
    let full = subscriptions.pinned.contains { $0.percent >= 100 }
    let gap: CGFloat = profile.quota && full ? 6.5 : 8
    return HStack(spacing: gap) {
      side(bot: true).layoutPriority(1)
      split
      side(bot: false)
      if profile.quota {
        split
        ticker
      }
      badge
    }.frame(maxWidth: .infinity, alignment: .center)
      .padding(.leading, 12).padding(.trailing, profile.idle ? 12 : 8)
  }

  private func side(bot: Bool) -> some View {
    let row = bot ? state.bot : state.agent
    let title = bot ? row?.title : row.flatMap { store.snapshot.parent($0.id)?.header.title } ?? row?.title
    return Button {
      ui.onExpand()
      if let row { ui.select(row.id) } else { ui.mode(bot ? .bots : .projects) }
    } label: {
      HStack(spacing: 4) {
        if !profile.idle, let row, row.activity != .idle { ActivityDot(row.activity.mark) }
        if !bot || !profile.quota || title == nil {
          if profile.idle || row == nil {
            Glyph(bot ? "bot" : "sparkles")
              .foregroundStyle(
                notch ? glass.notchInk.opacity(0.56) : (bot ? glass.secondary : glass.tertiary))
          } else if let row {
            icon(row, bot: bot)
              .foregroundStyle(notch ? glass.notchInk.opacity(0.56) : (bot ? glass.tertiary : glass.agent))
          }
        }
        if !profile.idle, let title {
          Text(verbatim: title).font(notch ? CompanionType.caption.regular : CompanionType.label.regular)
            .lineLimit(1).allowsTightening(true).truncationMode(.tail)
            .foregroundStyle(notch ? glass.notchInk : glass.primary)
        }
      }.frame(minHeight: 24).padding(.vertical, 2)
    }.glassControl().accessibilityLabel(title ?? (bot ? "Bots" : "Projects"))
  }

  @ViewBuilder private func icon(_ row: CompanionRow, bot: Bool) -> some View {
    if !bot, case .asset(let name) = row.icon {
      Glyph(name, fallback: "bubble.left")
    } else {
      IdentityGlyph(icon: row.icon)
    }
  }

  @ViewBuilder private var badge: some View {
    let attention = profile.attention
    let count = attention ? state.waitingCount : state.finished.count
    if count > 0 {
      let fill =
        attention
        ? (notch ? Glass(.dark).amber : glass.amber) : (notch ? Color.white.opacity(0.14) : glass.hover)
      let ink =
        attention
        ? (notch ? glass.ink(0x0F1015, 0x0F1015) : glass.inverted)
        : (notch ? glass.notchInk : glass.secondary)
      Button {
        let target = state.next(after: store.selection)
        ui.onExpand()
        if let target { ui.select(target) }
      } label: {
        HStack(spacing: 4) {
          if !attention {
            Image(systemName: "checkmark").font(.system(size: 8, weight: .medium)).frame(
              width: 10, height: 10)
          }
          Text(verbatim: count > 99 ? "99+" : String(count))
            .font(notch ? CompanionType.micro.regular : CompanionType.caption.regular)
        }.padding(.horizontal, 8).frame(height: 20)
          .foregroundStyle(ink).background(fill, in: Capsule())
          .padding(.vertical, 4)
      }.glassControl().fixedSize()
        .accessibilityLabel((attention ? "Needs you" : "Done") + " \(count)")
    }
  }

  private var ticker: some View {
    SubscriptionTicker(items: subscriptions.pinned, paused: hovering, notch: notch) {
      ui.onExpand()
      ui.show(.subscriptions)
    }.fixedSize()
  }
}

private struct IndicatorQuotaRing: View {
  let entry: Subscription
  let notch: Bool
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let glass = Glass(notch ? .dark : scheme)
    let tint = entry.percent >= 80 ? (notch ? glass.amber : glass.warning) : glass.tertiary
    let fraction = CGFloat(min(100, max(0, entry.percent))) / 100
    ZStack {
      Circle().inset(by: 1.4).stroke(tint.opacity(0.2), lineWidth: 1.35)
      Circle().inset(by: 1.4).trim(from: 0, to: fraction)
        .stroke(tint, style: .init(lineWidth: 1.35, lineCap: .round)).rotationEffect(.degrees(-90))
      Glyph(CommandIcons.agent(entry.account.provider) ?? "gauge", size: 8)
        .foregroundStyle(notch ? glass.notchInk : glass.agent)
    }.frame(width: 16, height: 16).accessibilityHidden(true)
  }
}

struct SubscriptionTicker: View {
  let items: [Subscription]
  var paused: Bool
  var notch = false
  let open: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.allowsRuntimeRequests) private var runtime
  @State private var selectedID: String?

  // SF Mono 10 occupies just over 6 points per character. Reserve the widest reading across
  // the pin set, so moving to another provider never shifts either label or the priority count.
  static func slotWidth(percentages: [Int]) -> CGFloat {
    percentages.contains(where: { $0 >= 100 }) ? 45 : 39
  }

  struct Cycle: Equatable {
    let ids: [String]
    let paused: Bool

    func next(after id: String?) -> String? {
      guard !ids.isEmpty else { return nil }
      let index = id.flatMap(ids.firstIndex(of:)) ?? 0
      return ids[paused ? index : (index + 1) % ids.count]
    }
  }

  var body: some View {
    let glass = Glass(notch ? .dark : scheme)
    let current = items.first { $0.id == selectedID } ?? items.first
    let width = Self.slotWidth(percentages: items.map(\.percent))
    let cycle = Cycle(ids: items.map(\.id), paused: paused || !runtime)
    Button(action: open) {
      ZStack(alignment: .leading) {
        if let entry = current {
          HStack(spacing: 4) {
            IndicatorQuotaRing(entry: entry, notch: notch)
            Text(verbatim: "\(entry.percent)%")
              .font(CompanionType.micro.mono).fixedSize()
              .foregroundStyle(entry.percent >= 80 ? glass.amber : glass.secondary)
          }.frame(height: 16).id(entry.id)
            .transition(
              .asymmetric(
                insertion: .offset(y: 18).combined(with: .opacity),
                removal: .offset(y: -18).combined(with: .opacity)))
        }
      }.frame(width: width, height: 18, alignment: .leading).clipped().padding(.vertical, 5)
    }.glassControl().accessibilityLabel("Subscriptions")
      .accessibilityValue(current.map { "\($0.title) \($0.percent)%" } ?? "")
      .task(id: cycle) {
        guard cycle.ids.count > 1, !cycle.paused else { return }
        while !Task.isCancelled {
          do { try await Task.sleep(for: .milliseconds(3800)) } catch { return }
          guard !Task.isCancelled else { return }
          withAnimation(reduce ? nil : .spring(response: 0.42, dampingFraction: 0.88)) {
            selectedID = cycle.next(after: selectedID)
          }
        }
      }
  }
}
