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
  let unread: Int

  @MainActor init(_ store: CompanionStore) {
    let state = store.snapshot.indicator
    attention = state.waitingCount > 0
    quota = !attention && store.subscriptions.showInPill && !store.subscriptions.pinned.isEmpty
    idle = state.isIdle && !quota
    unread = state.finished.count
  }

  func rect(on screen: DisplayGeometry) -> CGRect {
    screen.indicator(idle: idle, quota: quota, needsYou: attention, unread: unread)
  }
}

struct IslandIndicator: View {
  let ui: CompanionUI
  @ObservedObject var store: CompanionStore
  @ObservedObject var subscriptions: SubscriptionCenter
  @Environment(\.glassPalette) private var glass
  @State private var hovering = false
  let backed: Bool

  init(ui: CompanionUI, backed: Bool = true) {
    self.ui = ui
    self.backed = backed
    store = ui.store
    subscriptions = ui.store.subscriptions
  }

  private var state: IndicatorSnapshot { store.snapshot.indicator }

  private var split: some View {
    Rectangle().fill(glass.strong).frame(width: 1, height: 12)
  }

  private func identity(for profile: IndicatorProfile) -> CompanionRow? {
    if !profile.quota, let target = state.next(after: nil) {
      return target.mode == .bots ? store.snapshot.parent(target)?.header : store.snapshot.row(target)
    }
    let recent = [state.bot, state.agent].compactMap { $0 }
    return recent.filter { $0.activity == .working }.max { $0.updated < $1.updated }
      ?? recent.max { $0.updated < $1.updated }
  }

  var body: some View {
    let profile = IndicatorProfile(store)
    let row = identity(for: profile)
    let count = profile.attention ? state.waitingCount : profile.unread
    let mark: ActivityMark = profile.attention ? .needsYou : count > 0 ? .unread : .working
    let name =
      row?.agent.flatMap { row?.id.mode == .projects ? AgentLabel.name($0, short: true) : nil } ?? row?.title
      ?? "Forcas"
    HStack(spacing: 8) {
      if profile.idle {
        IdentityGlyph(icon: state.bot?.icon ?? .asset("bot"), size: 16)
        split
        IdentityGlyph(icon: state.agent?.icon ?? .asset("sparkles"), size: 16)
      } else {
        IdentityGlyph(icon: row?.icon ?? .asset("bot"), size: 16)
        Text(verbatim: name).font(.chat(11, medium: profile.attention))
          .foregroundStyle(glass.primary).lineLimit(1).truncationMode(.tail)
        if profile.quota {
          split
          SubscriptionTicker(items: subscriptions.pinned, paused: hovering) {
            ui.onExpand()
            ui.show(.subscriptions)
          }.fixedSize()
        } else {
          HStack(spacing: 4) {
            ActivityDot(mark)
            if count > 0 {
              Text(verbatim: count > 99 ? "99+" : String(count)).font(.chat(11, medium: profile.attention))
                .foregroundStyle(profile.attention ? glass.amber : glass.secondary)
            }
          }.fixedSize()
        }
      }
    }.foregroundStyle(glass.agent)
      .padding(.horizontal, 8)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background { if backed { Color.clear.glassSurface(.notch) } }
      .contentShape(DynamicIslandShape(top: 0, bottom: 12))
      .onTapGesture { ui.onSticky() }
      .accessibilityAction { ui.onSticky() }
      .onHover { hovering = $0 }
      .windowDrag(ui)
  }
}

struct SubscriptionTicker: View {
  let items: [Subscription]
  var paused: Bool
  let open: () -> Void
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.allowsRuntimeRequests) private var runtime
  @State private var selectedID: String?

  static func slotWidth(percentages: [Int]) -> CGFloat {
    percentages.contains(where: { $0 >= 100 }) ? 50 : 43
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
    let current = items.first { $0.id == selectedID } ?? items.first
    let width = Self.slotWidth(percentages: items.map(\.percent))
    let cycle = Cycle(ids: items.map(\.id), paused: paused || !runtime)
    Button(action: open) {
      ZStack(alignment: .leading) {
        if let entry = current {
          HStack(spacing: 4) {
            QuotaRing(entry: entry)
            Text(verbatim: "\(entry.percent)%")
              .font(CompanionType.micro.regular).fixedSize()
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
