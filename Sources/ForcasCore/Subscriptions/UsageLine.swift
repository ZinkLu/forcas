import CoreGraphics
import Foundation
import OrcaProtocol

/// A host whose numbers are old or missing.
public struct SilentHost: Equatable, Sendable {
  public let label: String
  /// False for a host that is connected but did not answer.
  public let isOffline: Bool
  /// Nil when nothing was read from it so far.
  public let readAt: Date?
}

/// One line of an account's card or of its tooltip.
public struct UsageLine: Equatable, Sendable {
  /// `5h · resets 32m`, or `5h · 12m ago` while none of its hosts can be asked.
  public let label: String
  /// When the weekly window begins again. Its label has no room for that.
  public let help: String?
  /// `84%`. A dash stands for a window that has begun again since its host was last read.
  public let value: String
  /// How full the bar is. Money has no limit to compare it with, so it has no bar.
  public let percent: Int?
}

extension Subscription {
  /// Every window of the account, then the money it has left and what it spent today.
  public func lines(at now: Date = .now) -> [UsageLine] {
    var lines = account.windows.map { line($0, at: now) }
    for left in account.balance?.entries ?? [] {
      lines.append(
        .init(label: "Balance", help: nil, value: Self.money(left.total, left.currency), percent: nil))
    }
    if let spend = account.spend {
      let tokens = spend.tokens.formatted(.number.notation(.compactName).locale(Self.english))
      let cost = spend.dollars.map { Self.money($0, "USD") + (spend.isPartial ? "+" : "") }
      lines.append(.init(label: "Today", help: nil, value: cost ?? tokens + " tokens", percent: nil))
    }
    return lines
  }

  /// The line of the window that runs out first.
  public func mainLine(at now: Date = .now) -> UsageLine? {
    let current = account.windows.filter { !isOffline || !$0.hasReset(at: now) }
    let window = OrcaQuotaWindow.fullest(of: current) ?? account.fullest
    return window.map { line($0, at: now) } ?? lines(at: now).first
  }

  var lineCount: Int {
    account.windows.count + (account.balance?.entries.count ?? 0) + (account.spend == nil ? 0 : 1)
  }

  private func line(_ window: OrcaQuotaWindow, at now: Date) -> UsageLine {
    let percent = isOffline && window.hasReset(at: now) ? nil : Int(window.percent.rounded())
    let reset = window.reset(at: now).map { "\(window.label) · resets \($0)" }
    let age = "\(window.label) · \(Self.age(readAt, at: now))"
    let isWeek = window.label == "7d" && !isOffline
    return .init(
      label: isWeek ? "7d weekly" : isOffline ? age : reset ?? window.label,
      help: isWeek || isOffline ? reset : nil,
      value: percent.map { "\($0)%" } ?? "—", percent: percent ?? 0)
  }

  /// `now` or `12m ago`.
  public static func age(_ date: Date, at now: Date = .now) -> String {
    let age = BotItemRow.age(date, at: now)
    return age == "now" ? age : age + " ago"
  }

  private static let english = Locale(identifier: "en_US")

  private static func money(_ amount: Double, _ currency: String) -> String {
    amount.formatted(.currency(code: currency).locale(english))
  }
}

extension OrcaQuotaWindow {
  /// `32m`, `1h42m`, `Thu` or `Jan 12`. A host also sends words of its own, but in its own language and
  /// time zone, so they only count when it sends no date.
  func reset(at now: Date, in zone: TimeZone = .current) -> String? {
    guard let resetsAt else {
      let words = resetDescription?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let start = words.range(of: "^resets?\\s+", options: [.regularExpression, .caseInsensitive])
      return words.isEmpty ? nil : String(words[(start?.upperBound ?? words.startIndex)...])
    }
    let minutes = Int(ceil(max(0, min(resetsAt.timeIntervalSince(now), 31_536_000)) / 60))
    switch minutes {
    case 0: return "now"
    case ..<60: return "\(minutes)m"
    case ..<1440: return "\(minutes / 60)h" + (minutes % 60 == 0 ? "" : "\(minutes % 60)m")
    default:
      let style = Date.FormatStyle(locale: Locale(identifier: "en_US_POSIX"), timeZone: zone)
      let isThisWeek = minutes < 7 * 1440
      return resetsAt.formatted(
        isThisWeek ? style.weekday(.abbreviated) : style.month(.abbreviated).day())
    }
  }
}

extension SubscriptionCenter {
  /// `4 accounts on 3 hosts`, for the accounts that the list shows.
  public static func scope(of listed: [Subscription]) -> String {
    let hosts = Set(listed.flatMap(\.logins).map(\.id)).count
    return "\(listed.count) \(listed.count == 1 ? "account" : "accounts") on \(hosts) "
      + (hosts == 1 ? "host" : "hosts")
  }

  /// `Updated 1m ago`. It names a host only when the numbers of that host are old or missing.
  public func freshness(of listed: [Subscription], at now: Date = .now) -> String {
    if refreshing { return "Updating" }
    guard let host = silent.first else {
      return listed.map(\.readAt).max().map { "Updated " + Subscription.age($0, at: now) } ?? ""
    }
    let state = silent.allSatisfy(\.isOffline) ? "offline" : "unavailable"
    guard silent.count == 1 else { return "\(silent.count) hosts \(state)" }
    return (["\(host.label) \(state)"] + (host.readAt.map { [Subscription.age($0, at: now)] } ?? []))
      .joined(separator: " · ")
  }
}

/// The heights in the Subscriptions panel. They depend only on how many lines each account has.
public enum SubscriptionMetrics {
  /// A rule between two cards, with the space around it.
  public static let rule: CGFloat = 4
  /// A longer list scrolls.
  public static let longest: CGFloat = 424

  public static func height(of card: Subscription) -> CGFloat {
    40 + CGFloat((card.lineCount + 1) / 2) * 32
  }

  /// - Parameter isHeld: One of the cards is under the pointer and has taken its rule with it.
  public static func height(of cards: [Subscription], isHeld: Bool = false) -> CGFloat {
    let rules = max(0, cards.count - (isHeld ? 2 : 1))
    return cards.reduce(CGFloat(rules) * rule) { $0 + height(of: $1) }
  }

  /// - Parameter slot: The place of the card that is held.
  public static func hasRule(above index: Int, of count: Int, slot: Int? = nil) -> Bool {
    guard index > 0 else { return false }
    guard let slot else { return true }
    return index == slot ? slot < count - 1 : index != slot + 1
  }
}

extension DragPlan where ID == Subscription.ID {
  public init?(_ id: Subscription.ID, in cards: [Subscription]) {
    self.init(
      id, among: cards.map { ($0.id, SubscriptionMetrics.height(of: $0)) }, gap: SubscriptionMetrics.rule)
  }
}
