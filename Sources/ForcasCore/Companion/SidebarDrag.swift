import CoreGraphics
import Foundation

/// The heights of the sidebar's rows. Each kind has one, so the place of every row can be worked out
/// without measuring rows that are out of sight.
public enum SidebarMetrics {
  public static let header: CGFloat = 32
  public static let cap: CGFloat = 24
  public static let row: CGFloat = 28
  public static let gap: CGFloat = 4

  public static func height(of branch: CompanionBranch) -> CGFloat {
    cap + CGFloat(branch.rows.count) * (gap + row) + gap
  }

  public static func height(of group: CompanionGroup, folded: Bool) -> CGFloat {
    guard !folded else { return header }
    let rows = group.rows.isEmpty ? 0 : CGFloat(group.rows.count) * (gap + row) + gap
    return group.branches.reduce(header + rows) { $0 + gap + height(of: $1) }
  }
}

/// The places that a held Bot, project, worktree or host can land in. They are those of its siblings,
/// so a group never leaves its level and a worktree never leaves its project.
public struct SidebarDrag: Equatable, Sendable {
  public let id: CompanionTarget
  /// The place that it has now.
  public let home: Int
  private let siblings: [CompanionTarget]
  /// The top of every place, measured in the list.
  private let tops: [CGFloat]

  public init?(_ id: CompanionTarget, in groups: [CompanionGroup], folded: Set<CompanionTarget>) {
    func height(_ group: CompanionGroup) -> CGFloat {
      SidebarMetrics.height(of: group, folded: folded.contains(group.id))
    }
    var top: CGFloat = 0
    var blocks: [(id: CompanionTarget, height: CGFloat)]
    if id.level == .worktrees {
      guard let parent = groups.firstIndex(where: { $0.branches.contains { $0.id == id } }) else {
        return nil
      }
      top = groups[..<parent].reduce(SidebarMetrics.header + SidebarMetrics.gap) {
        $0 + height($1) + SidebarMetrics.gap
      }
      blocks = groups[parent].branches.map { ($0.id, SidebarMetrics.height(of: $0)) }
    } else {
      blocks = groups.map { ($0.id, height($0)) }
    }
    guard let home = blocks.firstIndex(where: { $0.id == id }) else { return nil }
    self.id = id
    self.home = home
    siblings = blocks.map(\.id)
    blocks.remove(at: home)
    var tops = [top]
    for block in blocks {
      top += block.height + SidebarMetrics.gap
      tops.append(top)
    }
    self.tops = tops
  }

  /// The place closest to a row that floats with its top at `top`.
  public func place(at top: CGFloat) -> Int {
    tops.indices.min { abs(tops[$0] - top) < abs(tops[$1] - top) } ?? home
  }

  public func top(of place: Int) -> CGFloat { tops[place] }

  /// The sibling whose place this is, for `CompanionStore.reorder(_:onto:)`.
  public func sibling(at place: Int) -> CompanionTarget { siblings[place] }

  /// The rows as they would be with the held one at `place`.
  public func arranged<Row: Identifiable>(_ rows: [Row], at place: Int) -> [Row]
  where Row.ID == CompanionTarget {
    guard rows.count == siblings.count, let from = rows.firstIndex(where: { $0.id == id }) else {
      return rows
    }
    var next = rows
    next.insert(next.remove(at: from), at: place)
    return next
  }

  /// The next sibling above or below what the list shows, to scroll to while the row is held at the edge.
  public func sibling(beyond shown: ClosedRange<CGFloat>, above: Bool, at place: Int) -> CompanionTarget? {
    let others = siblings.filter { $0 != id }
    // The slot is as tall as a header on every level, with the gap after it.
    func top(_ index: Int) -> CGFloat {
      tops[index] + (index < place ? 0 : SidebarMetrics.header + SidebarMetrics.gap)
    }
    if above { return others.indices.last { top($0) < shown.lowerBound - 1 }.map { others[$0] } }
    return others.indices.first {
      top($0) + tops[$0 + 1] - tops[$0] - SidebarMetrics.gap > shown.upperBound + 1
    }.map { others[$0] }
  }
}

/// What a click on the row of a Bot, a project or a host does.
public enum SidebarClick: Equatable, Sendable {
  case open(CompanionTarget)
  case fold
}

extension CompanionStore {
  /// A Bot's row opens its Main Chat. Clicked again, it folds the Bot's other chats and brings them back.
  /// Projects and hosts have nothing of their own to open, so they only fold.
  public func click(on group: CompanionGroup) -> SidebarClick {
    let folds = !group.rows.isEmpty || !group.branches.isEmpty
    guard case .bot = group.id else { return folds ? .fold : .open(group.id) }
    let isShown = group.carries(selection) && files.document == nil && workerView == nil
    return isShown && folds ? .fold : .open(group.main?.id ?? group.id)
  }

  /// The name of the paired host that a Bot lives on, also while it is offline. Nil for this Mac.
  public func remoteHost(of target: CompanionTarget) -> String? {
    if let host = source(target.owner) { return host.isLocal ? nil : host.label }
    return snapshot.hosts.first { $0.source == target.owner && !$0.isSSH && !$0.local }?.title
  }
}
