import Foundation

/// Everything the notch shows: up to three avatars, and beside them one slot with two pages.
public struct NotchContent: Equatable, Sendable {
  /// Newest first. Only VoiceOver may speak their names.
  public let avatars: [CompanionRow]
  public let workers: Int
  public let rings: [Subscription]
  /// Nil hides the slot and its hairline.
  public let page: SlotPage?
  public var canTurn: Bool { workers > 0 && !rings.isEmpty }

  /// - Parameters:
  ///   - usage: Every account in card order. The eyes of the sidebar do not count here.
  ///   - showsUsage: Show in Notch.
  public init(
    avatars: [CompanionRow], workers: Int, usage: [Subscription], showsUsage: Bool, preferred: SlotPage
  ) {
    self.avatars = avatars
    self.workers = workers
    rings = showsUsage ? Self.rings(usage) : []
    page = SlotPage.shown(preferred: preferred, workers: workers, rings: rings.count)
  }

  /// Promotes Bots that sent a new reply while folded straight to the front (newest reply first),
  /// followed by whoever waits for the person, Bots at work, and Bots with news. With nothing active
  /// the latest Bot stays, without a mark.
  /// - Parameter waiting: Chats in projects that need the person. No other chat of a project gets here.
  /// - Parameter promotedBots: Bot header targets (`.bot(source:bot:chat: nil)`) ordered newest-reply first.
  public static func avatars(
    bots: [CompanionRow], waiting: [CompanionRow] = [], promotedBots: [CompanionTarget] = [],
    limit: Int = 3
  ) -> [CompanionRow] {
    let recent = bots.sorted { $0.updated > $1.updated }
    var chosen: [CompanionRow] = []
    var pickedHeaders = Set<CompanionTarget>()
    for header in promotedBots {
      guard chosen.count < limit else { break }
      guard let match = bots.first(where: { $0.id.botHeader == header }),
        pickedHeaders.insert(header).inserted
      else { continue }
      chosen.append(match)
    }
    let remaining = limit - chosen.count
    if remaining > 0 {
      let restBots = recent.filter { row in
        guard let header = row.id.botHeader else { return true }
        return !pickedHeaders.contains(header)
      }
      let active = restBots.filter { $0.activity != .idle } + waiting.filter { $0.activity == .needsYou }
      if !active.isEmpty {
        let ranked = active.sorted { ($0.activity, $0.updated) > ($1.activity, $1.updated) }
          .prefix(remaining).sorted { $0.updated > $1.updated }
        chosen.append(contentsOf: ranked)
      } else if chosen.isEmpty {
        chosen.append(contentsOf: recent.prefix(1))
      }
    }
    return chosen
  }

  /// The first cards. One further down that is almost used up takes the last place, unless the account there
  /// is fuller still.
  public static func rings(_ ordered: [Subscription], limit: Int = 4) -> [Subscription] {
    let shown = Array(ordered.prefix(limit))
    let hidden = ordered.dropFirst(limit).filter { $0.percent >= 80 }
    guard let last = shown.last, let urgent = hidden.max(by: { $0.percent < $1.percent }),
      urgent.percent > last.percent
    else { return shown }
    return shown.dropLast() + [urgent]
  }
}

public enum SlotPage: String, Sendable {
  case workers, usage

  public var other: Self { self == .workers ? .usage : .workers }

  /// The page the person chose, or the other one while that has nothing to show.
  public static func shown(preferred: Self, workers: Int, rings: Int) -> Self? {
    switch (workers > 0, rings > 0) {
    case (true, true): preferred
    case (true, false): .workers
    case (false, true): .usage
    case (false, false): nil
    }
  }
}

/// One scroll gesture turns one page.
public struct SlotPager: Equatable, Sendable {
  public enum Phase: Sendable { case began, changed, ended, momentum, unphased }

  private var travel: CGFloat = 0
  private var turned = false
  private var lastEvent: TimeInterval = -.infinity
  private var lastTurn: TimeInterval = -.infinity

  public init() {}

  /// - Parameters:
  ///   - precise: `NSEvent.hasPreciseScrollingDeltas`. A plain wheel turns a page with each notch.
  ///   - time: `NSEvent.timestamp`.
  /// - Returns: Whether the page turns now.
  public mutating func turns(
    dx: CGFloat, dy: CGFloat, phase: Phase, precise: Bool, time: TimeInterval
  ) -> Bool {
    let step = abs(dy) >= abs(dx) ? dy : dx
    let pause = time - lastEvent
    lastEvent = time
    switch phase {
    case .momentum:
      return false
    case .ended:
      reset()
      return false
    case .unphased where !precise:
      guard step != 0, time - lastTurn >= 0.18 else { return false }
      lastTurn = time
      return true
    case .began:
      reset()
    case .unphased where pause > 0.15:
      reset()
    case .changed, .unphased:
      break
    }
    guard !turned else { return false }
    travel += step
    guard abs(travel) >= 24 else { return false }
    turned = true
    return true
  }

  private mutating func reset() {
    travel = 0
    turned = false
  }
}
