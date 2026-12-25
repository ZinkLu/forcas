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
    let count = group.sidebarRows.count
    let rows = count == 0 ? 0 : CGFloat(count) * (gap + row) + gap
    return group.branches.reduce(header + rows) { $0 + gap + height(of: $1) }
  }
}

/// A held Bot, project, worktree or host. A group never leaves its level and a worktree never leaves its
/// project.
public typealias SidebarDrag = DragPlan<CompanionTarget>

extension SidebarDrag {
  public init?(_ id: CompanionTarget, in groups: [CompanionGroup], folded: Set<CompanionTarget>) {
    func height(_ group: CompanionGroup) -> CGFloat {
      SidebarMetrics.height(of: group, folded: folded.contains(group.id))
    }
    var top: CGFloat = 0
    var rows = groups.map { (id: $0.id, height: height($0)) }
    if id.level == .worktrees {
      guard let parent = groups.firstIndex(where: { $0.branches.contains { $0.id == id } }) else {
        return nil
      }
      top = groups[..<parent].reduce(SidebarMetrics.header + SidebarMetrics.gap) {
        $0 + height($1) + SidebarMetrics.gap
      }
      rows = groups[parent].branches.map { ($0.id, SidebarMetrics.height(of: $0)) }
    }
    // A held row folds. On every level its slot is as tall as a header.
    self.init(id, among: rows, from: top, gap: SidebarMetrics.gap, slot: SidebarMetrics.header)
  }
}

/// What a click on the row of a Bot, a project or a host does.
public enum SidebarClick: Equatable, Sendable {
  case open(CompanionTarget)
  case fold
}

extension CompanionStore {
  /// Clicking any collapsible top-level row folds or unfolds its group across Bots, Projects and Term.
  /// Bots without side chats stay a single row that opens Main Chat directly.
  public func click(on group: CompanionGroup) -> SidebarClick {
    let folds = !group.rows.isEmpty || !group.branches.isEmpty
    if folds { return .fold }
    if case .bot = group.id { return .open(group.main?.id ?? group.id) }
    return .open(group.id)
  }

  /// The name of the paired host that a Bot lives on, also while it is offline. Nil for this Mac.
  public func remoteHost(of target: CompanionTarget) -> String? {
    if let host = source(target.owner) { return host.isLocal ? nil : host.label }
    return snapshot.hosts.first { $0.source == target.owner && !$0.isSSH && !$0.local }?.title
  }
}
