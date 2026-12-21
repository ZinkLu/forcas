import Foundation

public enum CompanionWindowMode: Equatable, Sendable {
  case standard, minimal, withFileDrawer
}

public enum CompanionMode: String, CaseIterable, Hashable, Sendable {
  case bots = "Bots"
  case projects = "Projects"
  case term = "Term"
}

/// User navigation consumes a retained empty group. Refreshes, timers and focus changes never do.
public struct GroupRetention: Equatable, Sendable {
  public enum Key: Hashable, Sendable, Codable {
    case worktree(source: String, host: String, id: String)
    case host(String)
  }
  public private(set) var pinned: [Key]
  public private(set) var retained: Key?
  public private(set) var generation: UInt64 = 0

  public init(pinned: [Key] = []) {
    var seen = Set<Key>()
    self.pinned = pinned.filter { seen.insert($0).inserted }
  }
  public func visible(_ key: Key, count: Int) -> Bool {
    count > 0 || pinned.contains(key) || key == retained
  }
  public func ordered<Element>(_ items: [Element], key: (Element) -> Key) -> [Element] {
    items.sorted { (pinned.firstIndex(of: key($0)) ?? Int.max) < (pinned.firstIndex(of: key($1)) ?? Int.max) }
  }
  @discardableResult
  public mutating func sidebarAction() -> UInt64 {
    generation &+= 1
    retained = nil
    return generation
  }
  public mutating func didClose(_ key: Key, remaining: Int, action: UInt64) {
    guard action == generation else { return }
    retained = remaining == 0 && !pinned.contains(key) ? key : nil
  }
  public mutating func toggle(_ key: Key, count: Int) {
    sidebarAction()
    if let index = pinned.firstIndex(of: key) {
      pinned.remove(at: index)
      if count == 0 { retained = key }
    } else {
      pinned.insert(key, at: 0)
    }
  }
}

/// Stable read markers use the runtime and session together, not the row title or sort order.
public struct ReadMarkers: Equatable, Sendable {
  private var opened: [String: Double] = [:]
  private var working = Set<String>()
  private var completed: [String: Double] = [:]
  public private(set) var finished: [String: Double] = [:]
  public init() {}
  func tracks(_ id: String) -> Bool { working.contains(id) || finished[id] != nil }
  public mutating func observe(
    id: String, running: Bool, settled: Bool, updated: Double, visible: Bool,
    completion: Double? = nil, failed: Bool = false
  ) {
    if running {
      working.insert(id)
      finished[id] = nil
    } else if failed {
      working.remove(id)
      finished[id] = nil
    } else if settled {
      let wasWorking = working.remove(id) != nil
      // A short turn can start and finish between two index snapshots. Never
      // promote old history on startup, or infer activity from a title change.
      let newer = completion.map { $0 > (completed[id] ?? opened[id] ?? $0) } == true
      if (wasWorking || newer) && updated > (opened[id] ?? 0) { finished[id] = updated }
      if let completion { completed[id] = max(completed[id] ?? 0, completion) }
    }
    if visible { open(id, at: updated) }
  }
  public mutating func open(_ id: String, at stamp: Double) {
    opened[id] = max(stamp, opened[id] ?? 0)
    finished[id] = nil
  }
  public func unread(_ id: String, at stamp: Double, hostUnseen: Bool = false) -> Bool {
    (finished[id] != nil || hostUnseen) && (opened[id] == nil || (opened[id] ?? 0) < stamp)
  }
}
