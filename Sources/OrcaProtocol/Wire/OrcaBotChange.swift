import Foundation

/// What one `botsChanged` notice is about. Whatever a host leaves out widens it, and so does a kind of change
/// this build doesn't know, so nothing new goes unread.
public struct OrcaBotChange: Equatable, Sendable {
  public enum Kind: String, CaseIterable, Sendable {
    case bot, chats, status, workers, automations, threads, lookAround, groups, access, settings, items
  }

  /// The rows of a Bot's list to read again.
  public enum Rows: Equatable, Sendable {
    case none
    case all
    /// `workers`: also every loaded row that links a Worker.
    case some(Set<String>, workers: Bool)
  }

  /// Empty: anything can have changed.
  let kinds: [String]
  /// Nil: every Bot.
  let bots: [String]?
  /// Each kind's own Bots, when they differ. A kind it leaves out is about every Bot.
  let kindBots: [String: [String]]?
  let items: [String: [String]]
  let readsItems: Bool

  public init(_ raw: JSONValue) {
    kinds = raw["kinds"]?.stringArrayValue ?? []
    bots = raw["botIds"]?.stringArrayValue
    kindBots = raw["kindBots"]?.objectValue?.compactMapValues(\.stringArrayValue)
    items = raw["itemUids"]?.objectValue?.compactMapValues(\.stringArrayValue) ?? [:]
    readsItems = raw["namesItems"] == true
  }

  public func concerns(_ bot: String, _ interest: Set<Kind>) -> Bool {
    guard !kinds.isEmpty else { return bots?.contains(bot) ?? true }
    return kinds.contains { kind in
      guard Kind(rawValue: kind).map(interest.contains) ?? true else { return false }
      let named = kindBots.map { $0[kind] } ?? bots
      return named?.contains(bot) ?? true
    }
  }

  public func rows(of bot: String) -> Rows {
    guard concerns(bot, [.items, .workers]) else { return .none }
    guard !kinds.isEmpty, kinds.allSatisfy({ Kind(rawValue: $0) != nil }) else { return .all }
    let workers = kinds.contains(Kind.workers.rawValue) && concerns(bot, .workers)
    if workers, !readsItems { return .all }
    guard kinds.contains(Kind.items.rawValue), concerns(bot, .items) else {
      return .some([], workers: workers)
    }
    guard let named = items[bot] else { return .all }
    return .some(Set(named), workers: workers)
  }

  /// Whether any of these items can have changed, for a reader that doesn't know their Bots.
  public func touches(_ uids: Set<String>) -> Bool {
    guard kinds.isEmpty || kinds.contains(where: { Kind(rawValue: $0).map { $0 == .items } ?? true }) else {
      return false
    }
    guard kinds.contains(Kind.items.rawValue), kinds.allSatisfy({ Kind(rawValue: $0) != nil }),
      let named = kindBots.map({ $0[Kind.items.rawValue] }) ?? bots, !named.isEmpty,
      named.allSatisfy({ items[$0] != nil })
    else { return true }
    return !uids.isDisjoint(with: named.flatMap { items[$0] ?? [] })
  }

  private func concerns(_ bot: String, _ kind: Kind) -> Bool {
    (kindBots.map { $0[kind.rawValue] } ?? bots)?.contains(bot) ?? true
  }
}

extension OrcaBotChange.Rows {
  /// Two notices read together.
  public func joined(with other: Self) -> Self {
    switch (self, other) {
    case (.all, _), (_, .all): .all
    case (.none, let rows), (let rows, .none): rows
    case (.some(let left, let a), .some(let right, let b)): .some(left.union(right), workers: a || b)
    }
  }
}
