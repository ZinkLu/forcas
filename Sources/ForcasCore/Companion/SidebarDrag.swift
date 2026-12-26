import CoreGraphics
import Foundation

/// The heights of the sidebar's rows. Each kind has one, so the place of every row can be worked out
/// without measuring rows that are out of sight.
public enum SidebarMetrics {
  public static let header: CGFloat = 32
  public static let cap: CGFloat = 24
  public static let idleToggle: CGFloat = 24
  public static let row: CGFloat = 28
  public static let gap: CGFloat = 4

  public static func height(
    of branch: CompanionBranch, folded: Set<CompanionTarget> = []
  ) -> CGFloat {
    let bottomPad: CGFloat = branch.depth == 0 ? gap : 0
    guard !folded.contains(branch.id) else { return cap + bottomPad }
    let directRows = CGFloat(branch.rows.count) * (gap + row)
    let nestedChildren = branch.children.reduce(CGFloat(0)) {
      $0 + gap + height(of: $1, folded: folded)
    }
    return cap + directRows + nestedChildren + bottomPad
  }

  public static func height(of group: CompanionGroup, folded: Bool) -> CGFloat {
    height(of: group, folded: folded, foldedNodes: [], idleExpanded: false)
  }

  public static func height(
    of group: CompanionGroup, folded: Bool, foldedNodes: Set<CompanionTarget>,
    idleExpanded: Bool
  ) -> CGFloat {
    if group.id.mode == .projects && group.branches.isEmpty && !group.idleBranches.isEmpty {
      guard idleExpanded else { return header }
      let idleHeight = group.idleBranches.reduce(CGFloat(0)) {
        $0 + gap + height(of: $1, folded: foldedNodes)
      }
      return header + idleHeight
    }
    guard !folded else { return header }
    let rows = group.rows.isEmpty ? 0 : CGFloat(group.rows.count) * (gap + row) + gap
    var total = group.branches.reduce(header + rows) {
      $0 + gap + height(of: $1, folded: foldedNodes)
    }
    if !group.branches.isEmpty && !group.idleBranches.isEmpty {
      total += gap + idleToggle
      if idleExpanded {
        total += group.idleBranches.reduce(CGFloat(0)) {
          $0 + gap + height(of: $1, folded: foldedNodes)
        }
      }
    }
    return total
  }
}

/// A held Bot, project, worktree or host. A group never leaves its level and a worktree never leaves its
/// project or parent worktree.
public typealias SidebarDrag = DragPlan<CompanionTarget>

extension SidebarDrag {
  public init?(
    _ id: CompanionTarget, in groups: [CompanionGroup], folded: Set<CompanionTarget>,
    expandedIdle: Set<CompanionTarget> = []
  ) {
    func isGroupFolded(_ group: CompanionGroup) -> Bool {
      if group.id.mode == .projects && group.branches.isEmpty && !group.idleBranches.isEmpty {
        return !expandedIdle.contains(group.id)
      }
      return folded.contains(group.id)
    }
    func groupHeight(_ group: CompanionGroup) -> CGFloat {
      SidebarMetrics.height(
        of: group, folded: isGroupFolded(group), foldedNodes: folded,
        idleExpanded: expandedIdle.contains(group.id))
    }
    var top: CGFloat = 0
    var rows = groups.map { (id: $0.id, height: groupHeight($0)) }
    if id.level == .worktrees {
      guard
        let parentIndex = groups.firstIndex(where: {
          $0.branches.contains { $0.id == id }
            || $0.branches.flatMap(\.allBranches).contains { $0.children.contains { $0.id == id } }
        })
      else {
        return nil
      }
      let projectTop = groups[..<parentIndex].reduce(SidebarMetrics.header + SidebarMetrics.gap) {
        $0 + groupHeight($1) + SidebarMetrics.gap
      }
      let project = groups[parentIndex]
      if project.branches.contains(where: { $0.id == id }) {
        top = projectTop
        rows = project.branches.map { ($0.id, SidebarMetrics.height(of: $0, folded: folded)) }
      } else {
        // Reordering nested sibling child worktrees within their parent worktree.
        guard let found = Self.findChildSiblings(id, in: project.branches, offset: projectTop, folded: folded)
        else { return nil }
        top = found.top
        rows = found.siblings
      }
    }
    // A held row folds. On every level its slot is as tall as a header.
    self.init(id, among: rows, from: top, gap: SidebarMetrics.gap, slot: SidebarMetrics.header)
  }

  private static func findChildSiblings(
    _ target: CompanionTarget, in branches: [CompanionBranch], offset: CGFloat,
    folded: Set<CompanionTarget>
  ) -> (top: CGFloat, siblings: [(id: CompanionTarget, height: CGFloat)])? {
    var cursor = offset
    for branch in branches {
      if !folded.contains(branch.id) {
        let childrenTop =
          cursor + SidebarMetrics.cap + CGFloat(branch.rows.count) * (SidebarMetrics.gap + SidebarMetrics.row)
          + SidebarMetrics.gap
        if branch.children.contains(where: { $0.id == target }) {
          return (
            childrenTop,
            branch.children.map { ($0.id, SidebarMetrics.height(of: $0, folded: folded)) }
          )
        }
        if let deeper = findChildSiblings(target, in: branch.children, offset: childrenTop, folded: folded) {
          return deeper
        }
      }
      cursor += SidebarMetrics.height(of: branch, folded: folded) + SidebarMetrics.gap
    }
    return nil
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
    let folds = !group.rows.isEmpty || !group.branches.isEmpty || !group.idleBranches.isEmpty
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
