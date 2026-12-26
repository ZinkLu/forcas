import CoreGraphics
import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class WorktreeDisplayTests: XCTestCase {
  private func key(_ id: String, host: String = "local") -> OrcaWorkspace.Key {
    .init(host: host, worktree: id)
  }

  private func target(_ id: String, host: String = "local", source: String = "mac") -> CompanionTarget {
    .worktree(source: source, key: key(id, host: host), tab: nil)
  }

  private func chatRow(
    _ tree: String, id: String, activity: CompanionActivity = .idle, updated: Double = 0,
    host: String = "local", source: String = "mac"
  ) -> CompanionRow {
    .init(
      .worktree(source: source, key: key(tree, host: host), tab: .chat(id)),
      title: id, icon: .asset("claude"), activity: activity, updated: updated, agent: "claude")
  }

  private func termRow(
    _ tree: String, id: String, activity: CompanionActivity = .needsYou, host: String = "local",
    source: String = "mac"
  ) -> CompanionRow {
    .init(
      .worktree(source: source, key: key(tree, host: host), tab: .pane(id)),
      title: id, icon: .asset("swift"), activity: activity)
  }

  func testOrcaWorkspaceParsesHierarchyPRArchivedAndTitleKinds() throws {
    let archived = OrcaWorkspace([
      "worktreeId": "old", "hostId": "local", "isArchived": true, "displayName": "old"
    ])
    XCTAssertNil(archived, "Archived worktrees must be excluded from the sidebar index")

    let main = try XCTUnwrap(
      OrcaWorkspace([
        "worktreeId": "wt-main", "hostId": "local", "branch": "refs/heads/main",
        "displayName": "main", "isMainWorktree": true, "isPinned": false,
        "worktreeInstanceId": "inst-main", "lastActivityAt": 1_700_000_000_000
      ]))
    XCTAssertTrue(main.isMain)
    XCTAssertTrue(main.isBranchTitle)
    XCTAssertEqual(main.instanceId, "inst-main")
    XCTAssertEqual(main.lastActivityAt, 1_700_000_000_000)

    let slugSuffix = try XCTUnwrap(
      OrcaWorkspace([
        "worktreeId": "wt-slug", "hostId": "local",
        "branch": "refs/heads/ZinkLu/design-worktree-display",
        "displayName": "design-worktree-display",
        "parentWorktreeId": "wt-main",
        "linkedPR": [
          "number": 97, "state": "merged", "title": "Worktree display",
          "url": "https://example.test/pull/97"
        ]
      ]))
    XCTAssertFalse(slugSuffix.isMain)
    XCTAssertTrue(slugSuffix.isBranchTitle)
    XCTAssertEqual(slugSuffix.parentWorktreeId, "wt-main")
    XCTAssertEqual(slugSuffix.linkedPR?.number, 97)
    XCTAssertEqual(slugSuffix.linkedPR?.state, .merged)
    XCTAssertEqual(slugSuffix.linkedPR?.label, "#97")

    let human = try XCTUnwrap(
      OrcaWorkspace([
        "worktreeId": "wt-human", "hostId": "local",
        "branch": "refs/heads/ZinkLu/redesign-agent-picker",
        "displayName": "Redesign agent picker",
        "workspaceLineage": ["parentInstanceId": "inst-main"]
      ]))
    XCTAssertFalse(human.isBranchTitle, "Human display names render in UI font, not monospace")
    XCTAssertEqual(human.parentInstanceId, "inst-main")
  }

  func testHostBadgesHideRedundantLocalAndDisambiguateCollisions() {
    // Local-only project: never show Local pills.
    let localOnly = WorktreeDisplay.organize([
      .init(
        id: target("main"), source: "mac", key: key("main"), title: "main", host: "Local", isMain: true,
        rows: [chatRow("main", id: "c1")]),
      .init(
        id: target("feat"), source: "mac", key: key("feat"), title: "feat/ui", host: "Local",
        rows: [chatRow("feat", id: "c2")])
    ])
    XCTAssertEqual(localOnly.active.map(\.showsHost), [false, false])

    // Mixed project with unique names: only remote worktree carries a host badge.
    let mixedUnique = WorktreeDisplay.organize([
      .init(
        id: target("main"), source: "mac", key: key("main"), title: "main", host: "Local", isMain: true,
        rows: [chatRow("main", id: "c1")]),
      .init(
        id: target("notch", host: "ssh:box"), source: "mac", key: key("notch", host: "ssh:box"),
        title: "feat/notch", host: "lab-1", rows: [chatRow("notch", id: "c2", host: "ssh:box")])
    ])
    XCTAssertEqual(mixedUnique.active.map(\.showsHost), [false, true])

    // Mixed project with colliding `main` on Local and lab-1: both show host badges.
    let colliding = WorktreeDisplay.organize([
      .init(
        id: target("main"), source: "mac", key: key("main"), title: "main", host: "Local", isMain: true,
        rows: [chatRow("main", id: "c1")]),
      .init(
        id: target("main", host: "ssh:box"), source: "mac", key: key("main", host: "ssh:box"),
        title: "main", host: "lab-1", isMain: true, rows: [chatRow("main", id: "c2", host: "ssh:box")])
    ])
    XCTAssertEqual(colliding.active.map(\.showsHost), [true, true])
  }

  func testParentChildHierarchyCyclesAndActivePromotion() throws {
    // Idle parent with an active child must stay in active trees so the child is never orphaned.
    let result = WorktreeDisplay.organize([
      .init(
        id: target("parent"), source: "mac", key: key("parent"), title: "feat/auth", host: "Local",
        instanceId: "i-parent", rows: []),
      .init(
        id: target("child-active"), source: "mac", key: key("child-active"), title: "feat/auth-tests",
        host: "Local", parentWorktreeId: "parent",
        rows: [chatRow("child-active", id: "c1", activity: .working)]),
      .init(
        id: target("child-idle"), source: "mac", key: key("child-idle"), title: "feat/auth-docs",
        host: "Local", parentInstanceId: "i-parent", rows: []),
      .init(
        id: target("idle-root"), source: "mac", key: key("idle-root"), title: "chore/cleanup",
        host: "Local", rows: [])
    ])

    XCTAssertEqual(result.active.map(\.title), ["feat/auth"])
    let parent = try XCTUnwrap(result.active.first)
    XCTAssertEqual(parent.depth, 0)
    XCTAssertEqual(parent.children.map(\.title), ["feat/auth-tests"])
    let child = try XCTUnwrap(parent.children.first)
    XCTAssertEqual(child.depth, 1)
    XCTAssertEqual(child.parentID, parent.id)
    XCTAssertEqual(child.rail, parent.rail, "Child inherits parent's rail color family")
    XCTAssertEqual(parent.activity, .working, "Parent rolls up descendant non-terminal activity")
    XCTAssertEqual(result.idle.map(\.title), ["chore/cleanup", "feat/auth-docs"])
    XCTAssertEqual(result.totalCount, 4)

    // Cycles break safely into root nodes instead of looping.
    let cyclic = WorktreeDisplay.organize([
      .init(
        id: target("a"), source: "mac", key: key("a"), title: "a", host: "Local",
        parentWorktreeId: "b", rows: [chatRow("a", id: "1")]),
      .init(
        id: target("b"), source: "mac", key: key("b"), title: "b", host: "Local",
        parentWorktreeId: "a", rows: [chatRow("b", id: "2")])
    ])
    XCTAssertEqual(cyclic.active.count, 2)
    XCTAssertTrue(cyclic.active.allSatisfy { $0.depth == 0 })
  }

  func testSortingPrioritizesPinnedMainAttentionAndRespectsManualOrder() {
    let items: [WorktreeDisplay.Input] = [
      .init(
        id: target("old-idle"), source: "mac", key: key("old-idle"), title: "old-idle", host: "Local",
        lastActivityAt: 100, rows: [chatRow("old-idle", id: "1")]),
      .init(
        id: target("new-idle"), source: "mac", key: key("new-idle"), title: "new-idle", host: "Local",
        lastActivityAt: 500, rows: [chatRow("new-idle", id: "2")]),
      .init(
        id: target("work-a"), source: "mac", key: key("work-a"), title: "work-a", host: "Local",
        lastActivityAt: 200, rows: [chatRow("work-a", id: "3", activity: .working, updated: 900)]),
      .init(
        id: target("work-b"), source: "mac", key: key("work-b"), title: "work-b", host: "Local",
        lastActivityAt: 800, rows: [chatRow("work-b", id: "4", activity: .working, updated: 950)]),
      .init(
        id: target("needs"), source: "mac", key: key("needs"), title: "needs", host: "Local",
        rows: [chatRow("needs", id: "5", activity: .needsYou)]),
      .init(
        id: target("main"), source: "mac", key: key("main"), title: "main", host: "Local", isMain: true,
        rows: [chatRow("main", id: "6")]),
      .init(
        id: target("pinned"), source: "mac", key: key("pinned"), title: "pinned", host: "Local",
        isPinned: true, rows: [chatRow("pinned", id: "7")])
    ]

    let sorted = WorktreeDisplay.organize(items)
    // Pinned > Main > Needs You > worktree recency (working/idle transitions never cause row jumping).
    XCTAssertEqual(
      sorted.active.map(\.title),
      ["pinned", "main", "needs", "work-b", "new-idle", "work-a", "old-idle"])
    XCTAssertEqual(sorted.active[1].rail, 0, "Main checkout is anchored to rail 0")

    // Stable rail colors do not shift when siblings are removed.
    let featRail = WorktreeDisplay.stableRail(isMain: false, key: target("needs").orderKey)
    XCTAssertTrue((1...2).contains(featRail))
    let reduced = WorktreeDisplay.organize(items.filter { $0.title != "pinned" && $0.title != "work-a" })
    XCTAssertEqual(reduced.active.first { $0.title == "needs" }?.rail, featRail)

    // Manual drag order overrides default sorting.
    var order = SidebarOrder()
    let shown = sorted.active.map(\.id.orderKey)
    order.move(target("old-idle").orderKey, onto: target("pinned").orderKey, among: shown, .worktrees)
    let custom = WorktreeDisplay.organize(items, order: order)
    XCTAssertEqual(custom.active.first?.title, "old-idle")
  }

  func testBranchActivityRollupIgnoresTerminalsAndMetricsMatchFoldAndIdleStates() {
    let child = CompanionBranch(
      target("child"), title: "child", host: "Local", rail: 1, depth: 1, parentID: target("parent"),
      rows: [
        chatRow("child", id: "c1", activity: .unread),
        termRow("child", id: "t1", activity: .needsYou)
      ])
    let parent = CompanionBranch(
      target("parent"), title: "parent", host: "Local", rail: 1, depth: 0, children: [child],
      rows: [termRow("parent", id: "t0", activity: .needsYou)])
    XCTAssertEqual(parent.activity, .unread, "Terminal rows never contribute status dots to worktrees")
    XCTAssertEqual(parent.sessionCount, 3)

    // Expanded parent: 24 cap + (4+28) row + (4 + (24 + 2*(4+28))) child + 4 bottom pad = 152
    XCTAssertEqual(SidebarMetrics.height(of: parent, folded: []), 152)
    // Folded parent: 24 cap + 4 bottom pad = 28
    XCTAssertEqual(SidebarMetrics.height(of: parent, folded: [parent.id]), 28)

    let idleBranch = CompanionBranch(target("idle"), title: "idle", host: "Local", rail: 2, rows: [])
    let project = CompanionGroup(
      header: .init(.project(source: "mac", id: "p"), title: "Forcas", icon: .asset("repo")),
      branches: [parent], idleBranches: [idleBranch])
    // Expanded project with collapsed idle toggle: 32 header + 4 + 152 parent + 4 + 24 idleToggle = 216
    XCTAssertEqual(
      SidebarMetrics.height(of: project, folded: false, foldedNodes: [], idleExpanded: false), 216)
    // With idle expanded: 216 + 4 + 28 idleBranch = 248
    XCTAssertEqual(
      SidebarMetrics.height(of: project, folded: false, foldedNodes: [], idleExpanded: true), 248)

    // Idle-only project: collapsed by default (32), expanded shows idle branch directly (32 + 4 + 28 = 64).
    let idleOnly = CompanionGroup(
      header: .init(.project(source: "mac", id: "empty"), title: "Orca", icon: .asset("repo")),
      branches: [], idleBranches: [idleBranch])
    XCTAssertEqual(
      SidebarMetrics.height(of: idleOnly, folded: true, foldedNodes: [], idleExpanded: false), 32)
    XCTAssertEqual(
      SidebarMetrics.height(of: idleOnly, folded: false, foldedNodes: [], idleExpanded: true), 64)
  }

  @MainActor
  func testIdleProjectToggleRevealAndQuickJumpAcrossNestedAndIdleWorktrees() async {
    let projectID = CompanionTarget.project(source: "mac", id: "forcas")
    let parentID = target("parent")
    let childID = target("child")
    let childChat = chatRow("child", id: "c1", activity: .needsYou)
    let child = CompanionBranch(
      childID, title: "snap-tests", baseBranch: OrcaBranch("refs/heads/ZinkLu/snap-tests"),
      host: "Local", rail: 1, pullRequest: OrcaLinkedPR(number: 42, state: .open), depth: 1,
      parentID: parentID, rows: [childChat])
    let parent = CompanionBranch(
      parentID, title: "feat/notch", host: "lab-1", showsHost: true, rail: 1, depth: 0,
      children: [child], rows: [])
    let idleID = target("idle-picker")
    let idle = CompanionBranch(
      idleID, title: "Redesign agent picker",
      baseBranch: OrcaBranch("refs/heads/ZinkLu/redesign-agent-picker"), host: "Local",
      showsHost: false, rail: 2, isBranchTitle: false, rows: [])
    let project = CompanionGroup(
      header: .init(projectID, title: "Forcas", icon: .asset("repo")),
      branches: [parent], idleBranches: [idle])

    let idleOnlyID = CompanionTarget.project(source: "mac", id: "orca")
    let idleOnlyTree = CompanionBranch(
      target("orca-main"), title: "main", host: "Local", rail: 0, isMain: true, rows: [])
    let idleOnly = CompanionGroup(
      header: .init(idleOnlyID, title: "orca-repo", icon: .asset("repo")),
      branches: [], idleBranches: [idleOnlyTree])

    let store = CompanionStore(
      preferences: TestPreferences(), preview: .init(projects: [project, idleOnly]), mode: .projects)

    // Idle-only project starts collapsed, click returns .fold, and toggle expands it directly.
    XCTAssertFalse(store.isProjectExpanded(idleOnly))
    XCTAssertEqual(store.click(on: idleOnly), .fold)
    await store.toggle(idleOnlyID)
    XCTAssertTrue(store.isProjectExpanded(idleOnly))
    await store.toggle(idleOnlyID)
    XCTAssertFalse(store.isProjectExpanded(idleOnly))

    // Reveal unfolds ancestor worktree chain for a nested child session.
    store.collapsed = [projectID, parentID, childID]
    store.selection = childChat.id
    XCTAssertEqual(store.revealSelectionInSidebar(), childChat.id)
    XCTAssertTrue(store.collapsed.isEmpty)

    // Reveal opens idle disclosure when locating an idle worktree.
    store.selection = idleID
    XCTAssertFalse(store.expandedIdleProjects.contains(projectID))
    XCTAssertEqual(store.revealSelectionInSidebar(), idleID)
    XCTAssertTrue(store.expandedIdleProjects.contains(projectID))

    // Quick Jump finds idle worktree by underlying branch name and nested child by PR number.
    let byBranch = store.quickJump("redesign-agent-picker")
    XCTAssertTrue(byBranch.contains { $0.id == .show(idleID) })
    let byPR = store.quickJump("#42")
    XCTAssertTrue(byPR.contains { $0.id == .show(childID) && $0.activity == .needsYou })
  }
}
