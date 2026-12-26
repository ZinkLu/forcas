import Foundation

/// The order a person dragged things into: Bots, projects, the worktrees of a project, and hosts.
/// Nothing else moves a row. Rows that are hidden or offline keep their place.
public struct SidebarOrder: Equatable, Sendable {
  public enum Level: String, CaseIterable, Sendable {
    case bots, projects, worktrees, hosts
    var key: String { "companion." + rawValue }
  }

  private var lists: [Level: [String]] = [:]

  public init() {}

  func ids(_ level: Level) -> [String] { lists[level] ?? [] }

  /// Rows that were never dragged follow in the order given.
  func arranged<Element>(_ items: [Element], _ level: Level, id: (Element) -> String) -> [Element] {
    guard let saved = lists[level], !saved.isEmpty else { return items }
    let places = Dictionary(saved.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
    return items.enumerated().sorted {
      (places[id($0.element)] ?? .max, $0.offset) < (places[id($1.element)] ?? .max, $1.offset)
    }.map(\.element)
  }

  /// `id` takes the place of `other`.
  /// - Parameter shown: The siblings on screen, in their present order.
  mutating func move(_ id: String, onto other: String, among shown: [String], _ level: Level) {
    guard id != other, let from = shown.firstIndex(of: id), let to = shown.firstIndex(of: other) else {
      return
    }
    var next = shown
    next.insert(next.remove(at: from), at: to)
    var all = ids(level)
    var known = Set(all)
    all += shown.filter { known.insert($0).inserted }
    // Only the places of the rows on screen are dealt out again.
    let siblings = Set(shown)
    var dealt = next.makeIterator()
    lists[level] = all.map { siblings.contains($0) ? dealt.next() ?? $0 : $0 }
  }

  @MainActor
  init(_ preferences: any PreferencesStoring) {
    for level in Level.allCases { lists[level] = preferences.stringArray(forKey: level.key) }
  }

  @MainActor
  func save(_ level: Level, to preferences: any PreferencesStoring) {
    preferences.save(ids(level), key: level.key)
  }

  /// Version 3 pinned worktrees and hosts to the top. They keep that place, and the pins are gone.
  @MainActor
  mutating func adoptPins(from preferences: any PreferencesStoring) {
    let key = "companion.pins"
    guard let saved = preferences.stringArray(forKey: key), !saved.isEmpty else { return }
    var seen = Set<GroupRetention.Key>()
    let pins = saved.compactMap {
      try? JSONDecoder().decode(GroupRetention.Key.self, from: Data($0.utf8))
    }.filter { seen.insert($0).inserted }
    for (level, ids) in [
      (Level.worktrees, pins.compactMap { if case .worktree = $0 { $0.orderKey } else { nil } }),
      (.hosts, pins.compactMap { if case .host = $0 { $0.orderKey } else { nil } })
    ] where !ids.isEmpty {
      lists[level] = ids + self.ids(level).filter { !ids.contains($0) }
      save(level, to: preferences)
    }
    preferences.save([String](), key: key)
  }
}

extension GroupRetention.Key {
  var orderKey: String {
    switch self {
    case .worktree(let source, let host, let id): [source, host, id].joined(separator: "\u{1f}")
    case .host(let id): id
    }
  }
}

extension CompanionTarget {
  var level: SidebarOrder.Level {
    switch self {
    case .bot: .bots
    case .project: .projects
    case .worktree: .worktrees
    case .host, .terminal: isInFolder ? .projects : .hosts
    }
  }

  var orderKey: String {
    switch self {
    case .bot(let source, let bot, _): source + "\u{1f}" + bot
    case .project(let source, let id):
      // One project can be on several hosts, and any of them can be the first.
      switch WorkspaceProjectGroup.ID(source: source, project: id) {
      case .shared(let project): project
      case .scoped(let source, let project): source + "\u{1f}" + project
      }
    case .worktree: groupKey?.orderKey ?? ""
    case .host(let id), .terminal(let id, _): id
    }
  }
}

extension CompanionStore {
  /// A dragged row takes the place of another on the same level. A worktree stays in its project.
  public func reorder(_ item: CompanionTarget, onto other: CompanionTarget) {
    let level = item.level
    guard level == other.level else { return }
    let shown: [String]
    switch level {
    case .bots: shown = snapshot.bots.map(\.id.orderKey)
    case .projects: shown = snapshot.projects.map(\.id.orderKey)
    case .hosts: shown = snapshot.terminals.map(\.id.orderKey)
    case .worktrees:
      guard let parent = snapshot.parent(item), parent.id == snapshot.parent(other)?.id else { return }
      if parent.branches.contains(where: { $0.id == item })
        && parent.branches.contains(where: { $0.id == other })
      {
        shown = parent.branches.map(\.id.orderKey)
      } else if let owner = parent.branches.flatMap(\.allBranches).first(where: { branch in
        branch.children.contains { $0.id == item } && branch.children.contains { $0.id == other }
      }) {
        shown = owner.children.map(\.id.orderKey)
      } else {
        return
      }
    }
    var next = order
    next.move(item.orderKey, onto: other.orderKey, among: shown, level)
    guard next != order else { return }
    sidebarAction()
    order = next
    order.save(level, to: preferences)
    rebuild()
  }
}
