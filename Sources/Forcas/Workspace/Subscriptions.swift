import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

struct QuotaRing: View {
  let entry: Subscription?
  var size: CGFloat = 16
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let glass = Glass(scheme)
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
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    let entry = center.pinned.first ?? center.entries.first
    let value = entry.map { "\($0.percent)%" } ?? "—"
    Button {
      ui.toggle(.subscriptions)
    } label: {
      HStack(spacing: 4) {
        QuotaRing(entry: entry)
        Text(verbatim: value).font(CompanionType.micro.mono)
          .foregroundStyle(glass.secondary).contentTransition(.numericText())
      }.headerCapsule(glass, active: ui.overlay == .subscriptions)
    }.glassControl().saveAnchor("subscriptions", in: ui)
      .help("Subscriptions").accessibilityLabel("Subscriptions").accessibilityValue(value)
  }
}

struct SubscriptionsPanel: View {
  @ObservedObject private var directory: WorkspaceDirectory
  @ObservedObject var center: SubscriptionCenter
  @State private var pinnedOnly = false
  @Namespace private var filter
  @Environment(\.colorScheme) private var scheme
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var glass: Glass { Glass(scheme) }
  private var spring: Animation? { reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.86) }
  private var hostCount: Int { runtime ? directory.sources.count : center.hostCount }

  init(ui: CompanionUI, center: SubscriptionCenter) {
    directory = ui.store.directory
    self.center = center
  }

  var body: some View {
    let items = pinnedOnly ? center.pinned : center.entries
    VStack(spacing: 8) {
      heading
      divider
      if !items.isEmpty {
        ViewThatFits(in: .vertical) {
          rows(items).fixedSize(horizontal: false, vertical: true)
          ScrollView { rows(items) }
            .scrollIndicators(.never, axes: [.vertical, .horizontal]).frame(height: 424)
        }.frame(maxHeight: 424)
        divider
      }
      HStack(spacing: 4) {
        Glyph("pin", size: 10).foregroundStyle(glass.tertiary)
        Text(verbatim: "Show in Pill (\(center.pinned.count))").font(CompanionType.caption.regular)
          .contentTransition(.numericText())
        Spacer(minLength: 0)
        GlassSwitch(name: "Show in Pill", value: $center.showInPill)
      }.foregroundStyle(glass.secondary).padding(.horizontal, 4).frame(height: 24)
    }.fixedSize(horizontal: false, vertical: true).padding(12).frame(width: 376)
      .panelSurface(radius: 16)
      .task {
        if runtime, !center.refreshing { await center.refresh(directory) }
      }
  }

  private var heading: some View {
    HStack(spacing: 8) {
      Text("Subscriptions").font(CompanionType.label.medium).foregroundStyle(glass.primary)
      HStack(spacing: 4) {
        Glyph("server", size: 10)
        Text(verbatim: "\(hostCount) " + (hostCount == 1 ? "Host" : "Hosts"))
          .font(CompanionType.micro.regular)
      }.padding(.horizontal, 8).frame(height: 20).foregroundStyle(glass.tertiary)
        .background(glass.hover, in: Capsule())
      Spacer(minLength: 0)
      HStack(spacing: 2) {
        segment(false)
        segment(true)
      }.padding(2).background(glass.track, in: Capsule())
      IconAction("Refresh", "refresh-cw", size: 12, svg: true) {
        Task { await center.refresh(directory, manual: true) }
      }.foregroundStyle(glass.tertiary).disabled(center.refreshing)
    }.padding(.horizontal, 4).frame(height: 24).lineLimit(1)
  }

  private func segment(_ pinned: Bool) -> some View {
    let active = pinnedOnly == pinned
    return Button {
      withAnimation(spring) { pinnedOnly = pinned }
    } label: {
      Text(pinned ? "Pinned" : "All").font(active ? CompanionType.micro.medium : CompanionType.micro.regular)
        .foregroundStyle(active ? glass.primary : glass.tertiary)
        .padding(.horizontal, 8).frame(height: 20)
        .background {
          if active {
            Capsule().fill(glass.thumb).shadow(color: .black.opacity(0.035), radius: 1, y: 1)
              .matchedGeometryEffect(id: "filter", in: filter)
          }
        }.highlightOnHover(radius: 10)
    }.glassControl().accessibilityAddTraits(active ? .isSelected : [])
  }

  private var divider: some View {
    Rectangle().fill(glass.subtle).frame(height: CompanionLayout.hairline).frame(height: 1)
  }

  private func rows(_ items: [Subscription]) -> some View {
    VStack(spacing: 0) {
      ForEach(items) { item in
        if item.id != items.first?.id { divider.padding(.horizontal, 8).frame(height: 8) }
        SubscriptionRow(entry: item, pinned: center.pinnedIDs.contains(item.id)) {
          withAnimation(spring) { center.togglePin(item.id) }
        }
      }
    }
  }
}

struct SubscriptionRow: View {
  let entry: Subscription
  let pinned: Bool
  let toggle: () -> Void
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private var glass: Glass { Glass(scheme) }

  var body: some View {
    let account = entry.account
    VStack(spacing: 8) {
      HStack(spacing: 8) {
        IdentityGlyph(icon: AgentLabel.icon(account.provider), size: 14)
          .foregroundStyle(glass.agent).frame(width: 16, alignment: .leading)
        HStack(spacing: 4) {
          Text(verbatim: entry.title).font(CompanionType.caption.medium).foregroundStyle(glass.primary)
            .layoutPriority(1)
          if let owner = account.email?.split(separator: "@").first.map({ String($0) + "@" })
            ?? account.displayName
          {
            Text(verbatim: owner).font(CompanionType.micro.mono).foregroundStyle(glass.tertiary)
          }
        }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        hostBadge
        IconAction(pinned ? "Unpin" : "Pin", "pin", side: 20, size: 10, svg: true, action: toggle)
          .foregroundStyle(pinned ? glass.accent : glass.tertiary)
          .glassBox(pinned ? glass.subtle : .clear, radius: 4)
          .accessibilityValue(entry.title)
      }.frame(height: 20)
      Grid(horizontalSpacing: 12, verticalSpacing: 8) {
        ForEach(Array(stride(from: 0, to: account.windows.count, by: 2)), id: \.self) { i in
          GridRow {
            let paired = account.windows.indices.contains(i + 1)
            measure(account.windows[i]).gridCellColumns(paired ? 1 : 2)
            if paired { measure(account.windows[i + 1]) }
          }
        }
      }
    }.padding(.vertical, 8).padding(.horizontal, 12)
  }

  private var hostBadge: some View {
    let label = entry.hosts.joined(separator: " · ")
    return HStack(spacing: 4) {
      Glyph(entry.hosts.first == "Local" ? "laptop" : "server", size: 10)
      Text(verbatim: label).font(CompanionType.micro.regular).lineLimit(1).truncationMode(.middle)
    }.foregroundStyle(glass.tertiary).padding(.horizontal, 8).frame(height: 16)
      .background(glass.hover, in: Capsule()).frame(maxWidth: 136, alignment: .trailing).fixedSize()
      .help(label)
  }

  private func measure(_ quota: OrcaQuotaWindow) -> some View {
    let high = quota.percent >= 80
    return VStack(spacing: 4) {
      HStack(spacing: 4) {
        Text(verbatim: Self.label(quota)).font(CompanionType.micro.regular).lineLimit(1).foregroundStyle(
          glass.tertiary)
        Spacer(minLength: 0)
        Text(verbatim: "\(Int(quota.percent.rounded()))%")
          .font(CompanionType.micro.mono.weight(high ? .medium : .regular))
          .foregroundStyle(high ? glass.amber : glass.secondary).contentTransition(.numericText())
      }.frame(height: 14)
      GeometryReader { bounds in
        Capsule().fill(glass.quota).overlay(alignment: .leading) {
          Capsule().fill(high ? glass.warning : glass.secondary.opacity(0.8))
            .frame(width: bounds.size.width * CGFloat(min(100, max(0, quota.percent))) / 100)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.32), value: quota.percent)
        }
      }.frame(height: 4)
    }.help(Self.resetLabel(quota))
  }

  static func label(_ quota: OrcaQuotaWindow) -> String {
    quota.label == "7d" ? "7d weekly" : resetLabel(quota)
  }

  private static func resetLabel(_ quota: OrcaQuotaWindow) -> String {
    if let text = quota.resetDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
      let prefix = text.lowercased().hasPrefix("reset") ? "" : "resets "
      return quota.label + " · " + prefix + text
    }
    guard let date = quota.resetsAt else { return quota.label }
    let minutes = Int(ceil(max(0, min(date.timeIntervalSinceNow, 31_536_000)) / 60))
    let reset: String
    if minutes < 60 {
      reset = "\(minutes)m"
    } else if minutes < 1440 {
      reset = "\(minutes/60)h" + (minutes % 60 == 0 ? "" : "\(minutes%60)m")
    } else {
      reset = date.formatted(.dateTime.locale(Locale(identifier: "en_US_POSIX")).weekday(.abbreviated))
    }
    return quota.label + " · resets " + reset
  }
}
