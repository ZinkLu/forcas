import Foundation
import OrcaProtocol

/// Pure projection engine for organizing a project's worktrees into a clear, stable visual hierarchy:
/// - Resolves parent-child worktree nesting with cycle protection
/// - Assigns deterministic rail colors (main checkout = rail 0; children inherit parent family)
/// - Disambiguates host tags (remote always shown; Local shown only when colliding with a remote sibling)
/// - Sorts siblings calmly (pinned > main > attention > recency for idle, with manual drag order overriding)
/// - Partitions active trees from idle/empty worktrees without orphaning active children
public enum WorktreeDisplay {
  public struct Input: Sendable {
    public let id: CompanionTarget
    public let source: String
    public let key: OrcaWorkspace.Key
    public let title: String
    public let baseBranch: OrcaBranch?
    public let host: String
    public let isMain: Bool
    public let isPinned: Bool
    public let isBranchTitle: Bool
    public let pullRequest: OrcaLinkedPR?
    public let parentWorktreeId: String?
    public let childWorktreeIds: [String]
    public let instanceId: String?
    public let parentInstanceId: String?
    public let lastActivityAt: Double
    public let manualOrder: Double?
    public let rows: [CompanionRow]

    public init(
      id: CompanionTarget, source: String, key: OrcaWorkspace.Key, title: String,
      baseBranch: OrcaBranch? = nil, host: String, isMain: Bool = false, isPinned: Bool = false,
      isBranchTitle: Bool = true, pullRequest: OrcaLinkedPR? = nil, parentWorktreeId: String? = nil,
      childWorktreeIds: [String] = [], instanceId: String? = nil, parentInstanceId: String? = nil,
      lastActivityAt: Double = 0, manualOrder: Double? = nil, rows: [CompanionRow] = []
    ) {
      self.id = id
      self.source = source
      self.key = key
      self.title = title
      self.baseBranch = baseBranch
      self.host = host
      self.isMain = isMain
      self.isPinned = isPinned
      self.isBranchTitle = isBranchTitle
      self.pullRequest = pullRequest
      self.parentWorktreeId = parentWorktreeId
      self.childWorktreeIds = childWorktreeIds
      self.instanceId = instanceId
      self.parentInstanceId = parentInstanceId
      self.lastActivityAt = lastActivityAt
      self.manualOrder = manualOrder
      self.rows = rows
    }
  }

  public struct Result: Equatable, Sendable {
    /// Active (or retained) root worktree trees shown directly below the project header.
    public let active: [CompanionBranch]
    /// Idle/empty worktrees tucked into the project's collapsible idle disclosure section.
    public let idle: [CompanionBranch]
    /// All worktrees in display order (flattened preorder) for pickers and Quick Jump.
    public let all: [CompanionBranch]
    public let totalCount: Int
  }

  /// Deterministic rail color index: main checkout uses rail 0 (indigo), feature worktrees hash stably
  /// across rails 1 and 2 (teal / plum) so colors never shift when siblings open, close, or reorder.
  public static func stableRail(isMain: Bool, key: String) -> Int {
    guard !isMain else { return 0 }
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in key.utf8 {
      hash ^= UInt64(byte)
      hash &*= 1_099_511_628_211
    }
    return 1 + Int(hash % 2)
  }

  public static func organize(
    _ inputs: [Input], order: SidebarOrder = SidebarOrder(),
    isRetained: (CompanionTarget) -> Bool = { _ in false }
  ) -> Result {
    guard !inputs.isEmpty else {
      return Result(active: [], idle: [], all: [], totalCount: 0)
    }

    // 1. Host badge disambiguation: remote worktrees always display their host; Local displays only when
    //    a same-named worktree also exists on a remote host within the same project.
    let remoteTitles = Set(inputs.filter { $0.host != "Local" }.map { $0.title.lowercased() })
    func showsHost(_ input: Input) -> Bool {
      input.host != "Local" || remoteTitles.contains(input.title.lowercased())
    }

    // 2. Resolve parent-child edges within the same (source, host) namespace.
    struct ScopeKey: Hashable {
      let source: String
      let host: String
      let id: String
    }
    var byWorktree: [ScopeKey: Int] = [:]
    var byInstance: [ScopeKey: Int] = [:]
    for (index, item) in inputs.enumerated() {
      byWorktree[ScopeKey(source: item.source, host: item.key.host, id: item.key.worktree)] = index
      if let inst = item.instanceId {
        byInstance[ScopeKey(source: item.source, host: item.key.host, id: inst)] = index
      }
    }
    var parentOf = [Int?](repeating: nil, count: inputs.count)
    for (index, item) in inputs.enumerated() {
      if let pid = item.parentWorktreeId,
        let parent = byWorktree[ScopeKey(source: item.source, host: item.key.host, id: pid)],
        parent != index
      {
        parentOf[index] = parent
        continue
      }
      if let pInst = item.parentInstanceId,
        let parent = byInstance[ScopeKey(source: item.source, host: item.key.host, id: pInst)],
        parent != index
      {
        parentOf[index] = parent
      }
    }
    for (parentIndex, item) in inputs.enumerated() {
      for childID in item.childWorktreeIds {
        guard let childIndex = byWorktree[ScopeKey(source: item.source, host: item.key.host, id: childID)],
          childIndex != parentIndex, parentOf[childIndex] == nil
        else { continue }
        parentOf[childIndex] = parentIndex
      }
    }
    // Break any cycles symmetrically so cyclic nodes cleanly become roots instead of arbitrary parents.
    var cyclic = Set<Int>()
    for index in inputs.indices {
      var seen = Set<Int>([index])
      var cursor = parentOf[index]
      while let current = cursor {
        if !seen.insert(current).inserted {
          if current == index { cyclic.insert(index) }
          break
        }
        cursor = parentOf[current]
      }
    }
    for index in cyclic { parentOf[index] = nil }

    var childrenByParent: [Int: [Int]] = [:]
    var roots: [Int] = []
    for index in inputs.indices {
      if let parent = parentOf[index] {
        childrenByParent[parent, default: []].append(index)
      } else {
        roots.append(index)
      }
    }

    // 3. Build full ordered hierarchy (inheriting parent rail hue and computing rolled-up status).
    struct Node {
      let index: Int
      let input: Input
      let branch: CompanionBranch
      let isDirectlyVisible: Bool
      let hasVisibleDescendant: Bool
      var isActiveSubtree: Bool { isDirectlyVisible || hasVisibleDescendant }
    }

    func sortSiblings(_ nodes: [Node]) -> [Node] {
      let byDefault = nodes.sorted { lhs, rhs in
        if lhs.input.isPinned != rhs.input.isPinned { return lhs.input.isPinned }
        if lhs.input.isMain != rhs.input.isMain { return lhs.input.isMain }
        let aNeeds = lhs.branch.activity == .needsYou
        let bNeeds = rhs.branch.activity == .needsYou
        if aNeeds != bNeeds { return aNeeds }
        if let aOrd = lhs.input.manualOrder, let bOrd = rhs.input.manualOrder, aOrd != bOrd {
          return aOrd < bOrd
        }
        if lhs.input.lastActivityAt != rhs.input.lastActivityAt {
          return lhs.input.lastActivityAt > rhs.input.lastActivityAt
        }
        return lhs.index < rhs.index
      }
      return order.arranged(byDefault, .worktrees, id: \.branch.id.orderKey)
    }

    func buildNode(_ index: Int, depth: Int, inheritedRail: Int?) -> Node {
      let item = inputs[index]
      let rail = inheritedRail ?? stableRail(isMain: item.isMain, key: item.id.orderKey)
      let childNodes = sortSiblings(
        (childrenByParent[index] ?? []).map { buildNode($0, depth: depth + 1, inheritedRail: rail) })
      let rowUpdated = item.rows.map(\.updated).max() ?? 0
      let childUpdated = childNodes.map(\.branch.updated).max() ?? 0
      let updated = max(item.lastActivityAt, rowUpdated, childUpdated)
      let parentTarget = parentOf[index].map { inputs[$0].id }
      let branch = CompanionBranch(
        item.id, title: item.title, baseBranch: item.baseBranch, host: item.host,
        showsHost: showsHost(item), rail: rail, isMain: item.isMain, isPinned: item.isPinned,
        isBranchTitle: item.isBranchTitle, pullRequest: item.pullRequest, depth: depth,
        parentID: parentTarget, children: childNodes.map(\.branch), updated: updated, rows: item.rows)
      let direct = !item.rows.isEmpty || isRetained(item.id)
      let childVisible = childNodes.contains(where: \.isActiveSubtree)
      return Node(
        index: index, input: item, branch: branch, isDirectlyVisible: direct,
        hasVisibleDescendant: childVisible)
    }

    let orderedRoots = sortSiblings(roots.map { buildNode($0, depth: 0, inheritedRail: nil) })

    // 4. Partition into active trees vs idle trees.
    //    Active roots keep active/retained children nested directly beneath them; idle children of an
    //    active parent are surfaced in the idle section so the active section stays clutter-free.
    var activeBranches: [CompanionBranch] = []
    var idleBranches: [CompanionBranch] = []

    func splitActive(_ branch: CompanionBranch, detachedIdle: inout [CompanionBranch]) -> CompanionBranch? {
      var activeKids: [CompanionBranch] = []
      for child in branch.children {
        if let kept = splitActive(child, detachedIdle: &detachedIdle) {
          activeKids.append(kept)
        } else {
          detachedIdle.append(withDepth(child, depth: 0, parentID: nil))
        }
      }
      let visible = !branch.rows.isEmpty || isRetained(branch.id) || !activeKids.isEmpty
      guard visible else { return nil }
      return CompanionBranch(
        branch.id, title: branch.title, baseBranch: branch.baseBranch, host: branch.host,
        showsHost: branch.showsHost, rail: branch.rail, isMain: branch.isMain, isPinned: branch.isPinned,
        isBranchTitle: branch.isBranchTitle, pullRequest: branch.pullRequest, depth: branch.depth,
        parentID: branch.parentID, children: activeKids, updated: branch.updated, rows: branch.rows)
    }

    func withDepth(_ branch: CompanionBranch, depth: Int, parentID: CompanionTarget?) -> CompanionBranch {
      let kids = branch.children.map { withDepth($0, depth: depth + 1, parentID: branch.id) }
      return CompanionBranch(
        branch.id, title: branch.title, baseBranch: branch.baseBranch, host: branch.host,
        showsHost: branch.showsHost, rail: branch.rail, isMain: branch.isMain, isPinned: branch.isPinned,
        isBranchTitle: branch.isBranchTitle, pullRequest: branch.pullRequest, depth: depth,
        parentID: parentID, children: kids, updated: branch.updated, rows: branch.rows)
    }

    var detachedIdle: [CompanionBranch] = []
    for root in orderedRoots {
      if root.isActiveSubtree, let kept = splitActive(root.branch, detachedIdle: &detachedIdle) {
        activeBranches.append(kept)
      } else {
        idleBranches.append(root.branch)
      }
    }
    idleBranches.append(contentsOf: detachedIdle)

    let allFlat = orderedRoots.flatMap(\.branch.allBranches)
    return Result(
      active: activeBranches, idle: idleBranches, all: allFlat, totalCount: allFlat.count)
  }
}
