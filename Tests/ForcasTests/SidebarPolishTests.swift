import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

final class SidebarPolishTests: XCTestCase {
  @MainActor
  func testTheRailHasTwoOfTheThreeWindowButtons() async throws {
    for minimal in [false, true] {
      let ui = try await RenderExamples.window(.bots, minimal: minimal)
      var actions: [String] = []
      ui.onClose = { actions.append("hide") }
      ui.onMinimize = { actions.append("fold") }
      ui.onZoom = { actions.append("zoom") }
      try await withWindow(ui, .light, EmptyView()) { view in
        let lights = try XCTUnwrap(ui.anchors["traffic"])
        XCTAssertEqual(
          lights,
          minimal ? CGRect(x: 8, y: 12, width: 20, height: 40) : .init(x: 16, y: 12, width: 60, height: 20))
        for index in 0..<(minimal ? 2 : 3) {
          let step = CGFloat(index) * 20 + 10
          try clickCompanion(
            view,
            at: minimal
              ? CGPoint(x: lights.midX, y: lights.minY + step)
              : CGPoint(x: lights.minX + step, y: lights.midY))
        }
        XCTAssertEqual(actions, minimal ? ["hide", "fold"] : ["hide", "fold", "zoom"])
      }
    }
  }

  @MainActor
  func testTheSessionListHasTheRowsOfTheSidebarAndNothingAboveThem() async throws {
    let ui = try await RenderExamples.window(.bots)
    let bot = RenderExamples.bots()[1]
    ui.store.selection = bot.rows[0].id
    try await withWindow(ui, .dark, EmptyView()) { view in
      // The list hangs from the title, so the title has to be on screen first.
      let title = try XCTUnwrap(ui.anchors["sessions"])
      ui.overlay = .sessionList
      try await Task.sleep(for: .milliseconds(110))
      view.layoutSubtreeIfNeeded()
      XCTAssertEqual(ui.overlayFrame.minX, title.minX, accuracy: 0.5)
      XCTAssertEqual(ui.overlayFrame.minY, title.maxY + 4)
      // Main Chat, and the one chat that waits for an answer. It is listed once, where it always is.
      XCTAssertEqual(ui.overlayFrame.size, .init(width: 240, height: 76))
      XCTAssertTrue(ui.routeKey(ShellKeyCode.downArrow, composing: false))
      XCTAssertTrue(ui.routeKey(ShellKeyCode.returnKey, composing: false))
      XCTAssertNil(ui.overlay)
    }
  }

  @MainActor
  func testWorktreeFoldsExpandsIdleDisclosureAndGroupsProjectSessionSwitcher() async throws {
    let ui = try await RenderExamples.window(.projects)
    let base = try XCTUnwrap(ui.store.snapshot.projects.first)
    let idleKey = OrcaWorkspace.Key(host: "local", worktree: "idle-docs")
    let idleTarget = CompanionTarget.worktree(source: "desktop", key: idleKey, tab: nil)
    let idleBranch = CompanionBranch(
      idleTarget, title: "Redesign agent picker", host: "Local", showsHost: false, rail: 2,
      isBranchTitle: false, rows: [])
    let withIdle = CompanionGroup(
      header: base.header, branches: base.branches, idleBranches: [idleBranch])
    ui.store.snapshot = .init(projects: [withIdle] + Array(ui.store.snapshot.projects.dropFirst()))

    try await withWindow(ui, .light, EmptyView()) { view in
      let send = try mouse(in: view, x: 80)
      defer { view.window?.orderOut(nil) }
      let mainBranch = base.branches[0]
      let mainCap = try XCTUnwrap(ui.sidebarTargets[mainBranch.id])
      XCTAssertNotNil(ui.sidebarTargets[mainBranch.rows[0].id])
      XCTAssertNil(ui.sidebarTargets[idleTarget], "Idle worktree starts tucked behind N idle")

      // Click worktree cap to fold it.
      try send(.leftMouseDown, mainCap.midY)
      try send(.leftMouseUp, mainCap.midY)
      try await Task.sleep(for: .milliseconds(320))
      view.layoutSubtreeIfNeeded()
      XCTAssertTrue(ui.store.collapsed.contains(mainBranch.id))
      XCTAssertNil(ui.sidebarTargets[mainBranch.rows[0].id])

      // Click again to unfold it.
      let foldedCap = try XCTUnwrap(ui.sidebarTargets[mainBranch.id])
      try send(.leftMouseDown, foldedCap.midY)
      try send(.leftMouseUp, foldedCap.midY)
      try await Task.sleep(for: .milliseconds(320))
      view.layoutSubtreeIfNeeded()
      XCTAssertFalse(ui.store.collapsed.contains(mainBranch.id))
      XCTAssertNotNil(ui.sidebarTargets[mainBranch.rows[0].id])

      // Expand idle disclosure and verify idle worktree becomes visible.
      ui.store.toggleIdleWorktrees(for: base.id)
      try await Task.sleep(for: .milliseconds(320))
      view.layoutSubtreeIfNeeded()
      XCTAssertNotNil(ui.sidebarTargets[idleTarget])

      // Project session switcher groups sessions by worktree (2 headers + 5 leaves).
      ui.overlay = .sessionList
      try await Task.sleep(for: .milliseconds(160))
      view.layoutSubtreeIfNeeded()
      // 8 top + 28 heading + 4 + (2*24 + 5*28 + 6*4 = 212) + 8 bottom = 260
      XCTAssertEqual(ui.overlayFrame.size, .init(width: 240, height: 260))
    }
  }

  @MainActor
  func testLocateExpandsOnlyTheActiveRouteAndKeepsSession() async throws {
    for mode in CompanionMode.allCases {
      let ui = try await RenderExamples.window(mode, minimal: true)
      let store = ui.store
      let active = try XCTUnwrap(store.selection)
      let parent = try XCTUnwrap(store.group)
      let unrelated = store.groups[1].id
      let route = store.routeID
      store.mode = mode == .bots ? .term : .bots
      store.collapsed = [parent.id, unrelated]
      if mode == .projects { store.collapsed.insert(RenderExamples.branch) }
      var resized = 0
      ui.onResize = { resized += 1 }
      ui.hover.enter(parent.id, anchor: .zero, immediate: true)
      ui.locateInSidebar()
      XCTAssertFalse(store.minimal)
      XCTAssertFalse(store.preferences.bool(forKey: "companion.minimal"))
      XCTAssertEqual(resized, 1)
      XCTAssertEqual(store.mode, mode)
      XCTAssertEqual(store.selection, active)
      XCTAssertEqual(store.routeID, route)
      XCTAssertEqual(store.collapsed, [unrelated])
      XCTAssertNil(ui.hover.group)
      let first = try XCTUnwrap(ui.sidebarReveal)
      XCTAssertEqual(first.target, active)
      ui.locateInSidebar()
      XCTAssertEqual(ui.sidebarReveal?.target, active)
      XCTAssertNotEqual(ui.sidebarReveal?.id, first.id)
      XCTAssertEqual(resized, 1)
    }
  }

  @MainActor
  func testLocatePreservesRetainedWorktreeAndDoesNothingWithoutSelection() async throws {
    let ui = try await RenderExamples.window(.projects, minimal: true, empty: true)
    let store = ui.store
    store.selection = nil
    ui.locateInSidebar()
    XCTAssertTrue(store.minimal)
    XCTAssertNil(ui.sidebarReveal)
    let branch = try XCTUnwrap(store.groups.first?.branches.last?.id)
    let key = try XCTUnwrap(branch.groupKey)
    let generation = store.retention.sidebarAction()
    store.retention.didClose(key, remaining: 0, action: generation)
    store.selection = branch
    ui.locateInSidebar()
    XCTAssertEqual(store.retainedContext, branch)
    XCTAssertEqual(ui.sidebarReveal?.target, branch)
  }

  @MainActor
  func testSidebarsScrollWithoutNativeScrollersAndLocateNestedRow() async throws {
    let defaults = UserDefaults.standard
    let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    var options = original
    options["AppleShowScrollBars"] = "Always"
    defaults.setVolatileDomain(options, forName: UserDefaults.argumentDomain)
    defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
    XCTAssertEqual(defaults.string(forKey: "AppleShowScrollBars"), "Always")

    let ui = try await RenderExamples.window(.projects, minimal: true)
    let selected = RenderExamples.agent
    let project = try XCTUnwrap(ui.store.group)
    let worktree = try XCTUnwrap(project.branches.first)
    var rows = (0..<50).map { i in
      let id = CompanionTarget.worktree(source: "desktop", key: RenderExamples.main, tab: .chat("c\(i)"))
      return CompanionRow(id, title: "Session \(i)", icon: .asset("codex"))
    }
    rows.insert(try XCTUnwrap(ui.store.selected), at: 36)
    let branch = CompanionBranch(worktree.id, title: "main", host: "Local", rail: 0, rows: rows)
    var groups = (0..<40).map { i in
      let id = CompanionTarget.project(source: "desktop", id: "p\(i)")
      return CompanionGroup(header: .init(id, title: "Project \(i)", icon: .asset("repo")))
    }
    groups.append(CompanionGroup(header: project.header, branches: [branch]))
    ui.store.snapshot = .init(projects: groups)
    ui.store.collapsed = [project.id]
    try await withWindow(ui, .light, Color.clear) { view in
      @MainActor func checkScrollView() throws {
        @MainActor func scrolls(in node: NSView) -> [NSScrollView] {
          ((node as? NSScrollView).map { [$0] } ?? []) + node.subviews.flatMap(scrolls)
        }
        // Usage scrolls too, so the list is the taller one.
        let all = scrolls(in: view)
        XCTAssertFalse(all.contains { $0.hasVerticalScroller || $0.hasHorizontalScroller })
        let list = try XCTUnwrap(all.max { $0.frame.height < $1.frame.height })
        XCTAssertGreaterThan(try XCTUnwrap(list.documentView).frame.height, list.contentSize.height)
      }
      try checkScrollView()
      XCTAssertNil(ui.sidebarTargets[selected])
      ui.onResize = { [weak view, weak ui] in
        if let ui { view?.window?.setContentSize(ui.companion.size) }
      }
      // The first part of the title finds its row. More has the same command.
      let context = try XCTUnwrap(ui.anchors["headerContext"])
      try clickCompanion(view, at: CGPoint(x: context.midX, y: context.midY))
      XCTAssertEqual(ui.sidebarReveal?.target, selected)
      try await Task.sleep(for: .milliseconds(480))
      view.layoutSubtreeIfNeeded()
      try checkScrollView()
      let row = try XCTUnwrap(ui.sidebarTargets[selected])
      XCTAssertEqual(row.midY, 338, accuracy: 2)
      @MainActor func sampleHighlight() throws -> CGFloat {
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let x = Int((row.maxX - 40) * scale)
        let y = Int(row.midY * scale)
        return try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).greenComponent
      }
      let highlighted = try sampleHighlight()
      ui.locateInSidebar()
      try await Task.sleep(for: .milliseconds(480))
      XCTAssertEqual(try XCTUnwrap(ui.sidebarTargets[selected]).midY, 338, accuracy: 2)
      try await Task.sleep(for: .milliseconds(740))
      XCTAssertNil(ui.sidebarReveal)
      XCTAssertGreaterThan(try sampleHighlight() - highlighted, 0.04)
    }
  }

  private typealias Mouse = @MainActor (NSEvent.EventType, CGFloat) throws -> Void

  /// Sends mouse events at `x` through the application, as AppKit does for a real mouse.
  @MainActor
  private func mouse(in view: NSView, x: CGFloat = 70) throws -> Mouse {
    let window = try XCTUnwrap(view.window)
    // AppKit drops mouse events for unordered windows. Keep the non-key test
    // window fully transparent and below the desktop's other windows.
    window.alphaValue = 0
    window.isExcludedFromWindowsMenu = true
    window.orderBack(nil)
    return { kind, y in
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: kind, location: NSPoint(x: x, y: view.bounds.height - y),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      NSApplication.shared.sendEvent(event)
    }
  }

  @MainActor
  func testCollapsibleBotFoldsOnFirstClickAndMovesOnDrag() async throws {
    let ui = try await RenderExamples.window(.bots)
    let groups = ui.store.groups
    let first = groups[0].id
    let second = groups[1].id
    let last = groups[4].id
    // Collapsible Bots pin Main Chat as their first subrow; single-row Bots stay 32 pt without a subrow.
    let main = try XCTUnwrap(groups[0].main?.id)
    let activeSide = groups[0].rows[0].id
    ui.store.selection = activeSide
    try await withWindow(ui, .light, EmptyView()) { view in
      let send = try mouse(in: view)
      defer { view.window?.orderOut(nil) }
      XCTAssertEqual(ui.sidebarTargets[first], CGRect(x: 12, y: 90, width: 216, height: 32))
      XCTAssertEqual(ui.sidebarTargets[main], CGRect(x: 40, y: 126, width: 188, height: 28))
      XCTAssertNil(ui.sidebarTargets[try XCTUnwrap(groups[2].main?.id)])
      @MainActor func click(_ target: CompanionTarget) async throws {
        let y = try XCTUnwrap(ui.sidebarTargets[target]).midY
        try send(.leftMouseDown, y)
        try send(.leftMouseUp, y)
        try await Task.sleep(for: .milliseconds(380))
      }
      // Single-clicking another collapsible Bot folds it immediately without switching away from activeSide.
      try await click(second)
      XCTAssertEqual(ui.store.collapsed, [second])
      XCTAssertEqual(ui.store.selection, activeSide)
      XCTAssertNil(ui.sidebarTargets[groups[1].rows[0].id])
      // Clicking again expands it cleanly.
      try await click(second)
      XCTAssertTrue(ui.store.collapsed.isEmpty)
      // Clicking the active Bot's header also folds it on the first click without changing selection.
      try await click(first)
      XCTAssertEqual(ui.store.collapsed, [first])
      XCTAssertEqual(ui.store.selection, activeSide)
      XCTAssertNil(ui.sidebarTargets[main])
      XCTAssertNil(ui.sidebarTargets[activeSide])

      let end = try XCTUnwrap(ui.sidebarTargets[last]).midY
      try send(.leftMouseDown, 104)
      try send(.leftMouseDragged, 118)
      try send(.leftMouseDragged, end)
      try await Task.sleep(for: .milliseconds(330))
      XCTAssertNotNil(ui.rowDrag)
      XCTAssertEqual(try XCTUnwrap(ui.sidebarTargets[first]).midY, end, accuracy: 0.1)
      XCTAssertEqual(try XCTUnwrap(ui.sidebarTargets[last]).midY, end - 36, accuracy: 0.1)
      // Escape gives the row back, and the rest of the press does nothing.
      XCTAssertTrue(ui.routeKey(ShellKeyCode.escape, composing: false))
      XCTAssertNil(ui.rowDrag)
      try send(.leftMouseDragged, end + 4)
      try await Task.sleep(for: .milliseconds(420))
      XCTAssertEqual(try XCTUnwrap(ui.sidebarTargets[first]).midY, 106, accuracy: 0.1)
      try send(.leftMouseUp, end + 4)
      try await Task.sleep(for: .milliseconds(60))
      XCTAssertTrue(ui.store.order.ids(.bots).isEmpty)

      try send(.leftMouseDown, 104)
      try send(.leftMouseDragged, 118)
      try send(.leftMouseDragged, end)
      try await Task.sleep(for: .milliseconds(60))
      XCTAssertTrue(ui.store.order.ids(.bots).isEmpty, "nothing is saved before the row lands")
      try send(.leftMouseUp, end)
      try await Task.sleep(for: .milliseconds(60))
      XCTAssertNil(ui.rowDrag)
      XCTAssertEqual(ui.store.order.ids(.bots), (groups[1...].map(\.id) + [first]).map(\.orderKey))
      XCTAssertEqual(ui.store.collapsed, [first])
    }
  }

  @MainActor
  func testMainChatRowAndSingleRowBotEnterMainChatCleanly() async throws {
    let ui = try await RenderExamples.window(.bots)
    let groups = ui.store.groups
    let forcass = groups[0]
    let puzle = groups[2]
    let forcassMain = try XCTUnwrap(forcass.main?.id)
    let puzleMain = try XCTUnwrap(puzle.main?.id)
    XCTAssertTrue(forcass.showsMainRow)
    XCTAssertFalse(puzle.showsMainRow)
    XCTAssertFalse(ui.store.canClose(forcassMain))
    XCTAssertTrue(ui.store.canClose(forcass.rows[0].id))
    XCTAssertEqual(ui.store.click(on: forcass), .fold)
    XCTAssertEqual(ui.store.click(on: puzle), .open(puzleMain))
    XCTAssertFalse(forcass.carries(forcassMain))
    XCTAssertTrue(forcass.isMain(forcassMain))
    XCTAssertTrue(puzle.carries(puzleMain))

    // Reveal in Sidebar unfolds a collapsed Bot to highlight its pinned Main Chat row,
    // and targets the header directly for a single-row Bot.
    ui.store.selection = forcassMain
    ui.store.collapsed = [forcass.id]
    XCTAssertEqual(ui.store.revealSelectionInSidebar(), forcassMain)
    XCTAssertTrue(ui.store.collapsed.isEmpty)
    ui.store.selection = puzleMain
    XCTAssertEqual(ui.store.revealSelectionInSidebar(), puzle.id)

    ui.store.selection = forcassMain
    try await withWindow(ui, .light, EmptyView()) { _ in
      // Collapsible Bot exposes a dedicated pinned Main Chat row; single-row Bot does not.
      let mainRow = try XCTUnwrap(ui.sidebarTargets[forcassMain])
      XCTAssertEqual(mainRow, CGRect(x: 40, y: 126, width: 188, height: 28))
      XCTAssertNil(ui.sidebarTargets[puzleMain])
    }
  }

  @MainActor
  func testAWorktreeMovesByItsNameInsideItsProject() async throws {
    let ui = try await RenderExamples.window(.projects)
    let project = ui.store.groups[0]
    let trees = project.branches.map(\.id)
    try await withWindow(ui, .light, EmptyView()) { view in
      let send = try mouse(in: view)
      defer { view.window?.orderOut(nil) }
      XCTAssertEqual(ui.sidebarTargets[trees[0]], CGRect(x: 40, y: 126, width: 188, height: 24))
      XCTAssertEqual(ui.sidebarTargets[trees[1]], CGRect(x: 40, y: 254, width: 188, height: 24))
      try send(.leftMouseDown, 264)
      try send(.leftMouseDragged, 250)
      try send(.leftMouseDragged, 136)
      try await Task.sleep(for: .milliseconds(330))
      // Its sessions fold while it is held. The slot is 28 pt high, and the other worktree moved below it.
      XCTAssertEqual(ui.sidebarTargets[trees[0]]?.minY, 162)
      XCTAssertNil(ui.sidebarTargets[project.branches[1].rows[0].id])
      XCTAssertEqual(ui.sidebarTargets[project.id]?.minY, 90)
      try send(.leftMouseUp, 136)
      try await Task.sleep(for: .milliseconds(60))
      XCTAssertEqual(ui.store.order.ids(.worktrees), trees.reversed().map(\.orderKey))
      XCTAssertTrue(ui.store.order.ids(.projects).isEmpty)
    }
  }

  @MainActor
  func testHoldingARowAtTheEdgeScrollsTheList() async throws {
    let bots = (0..<40).map { index in
      CompanionGroup(
        header: .init(
          .bot(source: "desktop", bot: "b\(index)", chat: nil), title: "Bot \(index)", icon: .asset("bot")))
    }
    let ui = try await RenderExamples.window(.bots, snapshot: .init(bots: bots))
    ui.store.selection = nil
    try await withWindow(ui, .light, EmptyView()) { view in
      let send = try mouse(in: view)
      defer { view.window?.orderOut(nil) }
      let before = try XCTUnwrap(ui.sidebarTargets[bots[20].id]).minY
      try send(.leftMouseDown, 104)
      try send(.leftMouseDragged, 300)
      try send(.leftMouseDragged, 580)
      try await Task.sleep(for: .milliseconds(900))
      let after = try XCTUnwrap(ui.sidebarTargets[bots[20].id]).minY
      XCTAssertLessThan(after, before - 72)
      XCTAssertTrue(ui.routeKey(ShellKeyCode.escape, composing: false))
      try send(.leftMouseUp, 580)
    }
  }

  @MainActor
  func testTheFooterKeepsItsButtonsWhateverUsageShows() async throws {
    // The widths and heights of `sidebarFooter` and the Usage capsules of `icon-rail.elyx`.
    for (count, width, height) in [(0, 28, 28), (1, 48, 37), (3, 124, 103), (4, 144, 120), (10, 144, 120)] {
      for minimal in [false, true] {
        let ui = try await RenderExamples.window(
          .bots, minimal: minimal, usage: RenderExamples.quotas(accounts: 10), shown: count)
        try await withWindow(ui, .light, EmptyView()) { _ in
          let toggle = try XCTUnwrap(ui.anchors["sidebarToggle"])
          let search = try XCTUnwrap(ui.anchors["search"])
          let usage = try XCTUnwrap(ui.anchors["usage"])
          if minimal {
            XCTAssertEqual(toggle, CGRect(x: 4, y: 592, width: 28, height: 28))
            XCTAssertEqual(search, CGRect(x: 4, y: 556, width: 28, height: 28))
            XCTAssertEqual(usage.maxY, 544)
            XCTAssertEqual(usage.size, CGSize(width: 28, height: CGFloat(height)))
          } else {
            XCTAssertEqual(toggle, CGRect(x: 12, y: 596, width: 28, height: 28))
            XCTAssertEqual(search, CGRect(x: 48, y: 596, width: 28, height: 28))
            XCTAssertEqual(usage.maxX, 228)
            XCTAssertEqual(usage.minY, 596)
            XCTAssertGreaterThanOrEqual(usage.minX, search.maxX + 8)
            if count == 3 {
              // Each fixed-size two-digit label can add one point to its 28 pt minimum.
              XCTAssertGreaterThanOrEqual(usage.width, CGFloat(width))
              XCTAssertLessThanOrEqual(usage.width, CGFloat(width + count))
              XCTAssertLessThan(usage.width, UsageStrip.widest)
            } else {
              XCTAssertEqual(usage.width, CGFloat(width), accuracy: 1.5)
            }
            XCTAssertEqual(usage.height, 28)
          }
        }
      }
    }
  }

  @MainActor
  func testSubscriptionsRiseFromUsage() async throws {
    for minimal in [false, true] {
      let ui = try await RenderExamples.window(.bots, minimal: minimal)
      let usage = CGRect(x: 140, y: 596, width: 88, height: 24)
      ui.show(.subscriptions, from: usage)
      try await withWindow(ui, .light, EmptyView()) { _ in
        XCTAssertEqual(ui.overlayFrame.minX, minimal ? 40 : 12)
        XCTAssertEqual(ui.overlayFrame.maxY, minimal ? 620 : 588)
      }
      // A click on the control that opened them is left to its own toggle.
      ui.dismissOutside(CGPoint(x: usage.midX, y: usage.midY))
      XCTAssertEqual(ui.overlay, .subscriptions)
      ui.dismissOutside(CGPoint(x: 600, y: 100))
      XCTAssertNil(ui.overlay)
    }
  }

  @MainActor
  func testACardMovesByItsBodyAndItsEyeOnlyHidesIt() async throws {
    let ui = try await RenderExamples.window(.bots, usage: RenderExamples.quotas(accounts: 4), shown: 4)
    let center = ui.store.subscriptions
    ui.show(.subscriptions)
    try await withWindow(ui, .light, EmptyView()) { view in
      // Four cards of 72 pt with a rule after each but the last. The first begins 80 pt below the top.
      XCTAssertEqual(ui.overlayFrame, CGRect(x: 12, y: 152, width: 376, height: 436))
      let send = try mouse(in: view, x: 150)
      defer { view.window?.orderOut(nil) }
      try send(.leftMouseDown, 268)
      try send(.leftMouseDragged, 282)
      try send(.leftMouseDragged, 420)
      try await Task.sleep(for: .milliseconds(330))
      XCTAssertNotNil(ui.rowDrag)
      XCTAssertEqual(ui.overlay, .subscriptions, "the panel stays open")
      XCTAssertEqual(ui.overlayFrame.height, 432, "the card took its rule with it")
      XCTAssertEqual(center.entries.map(\.percent), [48, 47, 46, 45])
      try send(.leftMouseUp, 420)
      try await Task.sleep(for: .milliseconds(60))
      XCTAssertNil(ui.rowDrag)
      XCTAssertEqual(center.entries.map(\.percent), [47, 46, 48, 45])
      try await Task.sleep(for: .milliseconds(420))
      XCTAssertEqual(ui.overlayFrame.height, 436)

      let press = try mouse(in: view, x: 356)
      try press(.leftMouseDown, 252)
      try press(.leftMouseDragged, 300)
      XCTAssertNil(ui.rowDrag, "the eye does not lift the card")
      try press(.leftMouseUp, 300)
      try press(.leftMouseDown, 252)
      try press(.leftMouseUp, 252)
      try await Task.sleep(for: .milliseconds(60))
      XCTAssertEqual(center.pinned.map(\.percent), [46, 48, 45])
      XCTAssertEqual(center.entries.map(\.percent), [47, 46, 48, 45], "a hidden card keeps its place")
    }
  }

  @MainActor
  func testTheTooltipOfUsageOpensAfterAMomentAndGoesWithThePointer() async throws {
    let hover = RailHover()
    let first = CGRect(x: 112, y: 596, width: 28, height: 24)
    hover.enterAccount("a", anchor: first)
    XCTAssertNil(hover.account)
    try await Task.sleep(for: .milliseconds(140))
    XCTAssertEqual(hover.account, .init(id: "a", anchor: first))
    // The pointer can reach the next account before it has left this one.
    hover.enterAccount("b", anchor: first.offsetBy(dx: 40, dy: 0))
    hover.leaveAccount("a")
    XCTAssertNil(hover.account)
    try await Task.sleep(for: .milliseconds(140))
    XCTAssertEqual(hover.account?.id, "b")
    hover.moveAccount("b", to: first)
    XCTAssertEqual(hover.account?.anchor, first)
    hover.clear()
    XCTAssertNil(hover.account)

    // The numbers of `usageTooltip` in the sidebar and on the rail.
    var layout = CompanionLayout(minimal: false, files: false)
    XCTAssertEqual(UsageHint.corner(for: first, usage: nil, in: layout), CGPoint(x: 104, y: 588))
    let wide = first.offsetBy(dx: 900, dy: 0)
    XCTAssertEqual(UsageHint.corner(for: wide, usage: nil, in: layout).x, 656, "it stays in the window")
    layout.minimal = true
    let usage = CGRect(x: 4, y: 445, width: 28, height: 103)
    XCTAssertEqual(UsageHint.corner(for: first, usage: usage, in: layout), CGPoint(x: 40, y: 548))
  }

  @MainActor
  func testStaleExitCannotCancelNextIconOrOrphanTheChild() async throws {
    let hover = RailHover()
    let first = RenderExamples.projects()[1].id
    let next = RenderExamples.project
    let box = CGRect(x: 4, y: 148, width: 28, height: 28)
    hover.enter(first, anchor: box.offsetBy(dx: 0, dy: 42), immediate: true)
    hover.enter(next, anchor: box)
    hover.leave(first)
    try await Task.sleep(for: .milliseconds(160))
    XCTAssertEqual(hover.group?.id, next)
    hover.groupPanel = CGRect(x: 60, y: 180, width: 248, height: 211)
    let button = CGRect(x: 268, y: 279, width: 20, height: 20)
    let plus = LaunchPlace.row(RenderExamples.branch)
    hover.enterLaunch(plus, anchor: button, immediate: true)
    hover.track(.init(x: 620, y: 400))
    hover.leaveLaunch(plus)
    hover.inside(false)
    try await Task.sleep(for: .milliseconds(175))
    XCTAssertEqual(hover.launch?.place, plus)
    hover.cancelLaunch()
    try await Task.sleep(for: .milliseconds(175))
    XCTAssertNil(hover.group)
    XCTAssertNil(hover.launch)
  }

  @MainActor
  func testLongRetainedCapKeepsItsPanelAtTheRightEdge() async throws {
    let ui = try await RenderExamples.window(.projects)
    let branch = CompanionBranch(
      RenderExamples.branch, title: "feature/sidebar-a11y-and-very-long-branch",
      host: "a-long-remote-development-host", rail: 1, rows: [])
    let group = CompanionGroup(header: RenderExamples.projects()[0].header, branches: [branch])
    ui.store.snapshot = .init(projects: [group])
    let ticket = ui.store.retention.sidebarAction()
    let key = try XCTUnwrap(branch.id.groupKey)
    ui.store.retention.didClose(key, remaining: 0, action: ticket)
    ui.launch(.row(branch.id), beside: .init(x: 200, y: 126, width: 24, height: 24))
    try await withWindow(ui, .light, EmptyView()) { _ in
      XCTAssertEqual(ui.sidebarTargets[branch.id], CGRect(x: 40, y: 126, width: 188, height: 24))
      XCTAssertEqual(ui.anchors["worktreeAction"], CGRect(x: 200, y: 126, width: 24, height: 24))
      XCTAssertEqual(ui.hover.launchPanel, CGRect(x: 232, y: 126, width: 288, height: 308))
      XCTAssertEqual(ui.store.retention.retained, key)
      ui.quickJump()
      XCTAssertNil(ui.store.retention.retained)
      XCTAssertNil(ui.hover.launch)
    }
  }

  @MainActor
  func testRailPopupsHaveTheSizesOfTheDesign() async throws {
    // A Bot's first line is 4 pt taller, because it is a row of its own: it opens the Main Chat.
    let sizes: [CompanionMode: CGSize] = [
      .bots: .init(width: 224, height: 132), .projects: .init(width: 248, height: 284),
      .term: .init(width: 224, height: 128)
    ]
    for (mode, size) in sizes {
      let ui = try await RenderExamples.window(mode, minimal: true)
      let group = try XCTUnwrap(ui.store.groups.first)
      ui.hover.enter(group.id, anchor: .init(x: 4, y: 152, width: 28, height: 28), immediate: true)
      try await withWindow(ui, .light, EmptyView()) { _ in
        XCTAssertEqual(ui.hover.groupPanel, CGRect(origin: .init(x: 40, y: 144), size: size))
        XCTAssertNil(group.main.flatMap { ui.sidebarTargets[$0.id] })
        let row = try XCTUnwrap(ui.sidebarTargets[group.leaves[0].id])
        switch mode {
        case .bots: XCTAssertEqual(row, CGRect(x: 52, y: 204, width: 200, height: 28))
        case .projects:
          XCTAssertEqual(row, CGRect(x: 64, y: 228, width: 212, height: 28))
          XCTAssertEqual(
            ui.sidebarTargets[group.branches[1].id], CGRect(x: 64, y: 328, width: 212, height: 24))
        case .term:
          XCTAssertEqual(row, CGRect(x: 52, y: 200, width: 200, height: 28))
          XCTAssertNil(ui.anchors["status"])
        }
      }
    }
  }

  @MainActor
  func testRetinaSidebars() async throws {
    let artwork = try RenderExamples.sidebarArtwork()
    let cases: [(String, CompanionMode, Bool)] = [
      ("bots", .bots, false), ("projects", .projects, false), ("terminal", .term, false),
      ("minimal", .bots, true), ("minimal-projects", .projects, true), ("cascade", .projects, true)
    ]
    for (name, mode, minimal) in cases {
      for scheme in [ColorScheme.light, .dark] {
        let ui = try await RenderExamples.window(mode, minimal: minimal)
        ui.store.snapshot = artwork
        let check: @MainActor (NSView) async throws -> Void = { view in
          let groups = ui.store.groups
          if minimal {
            let icon = try XCTUnwrap(ui.sidebarTargets[groups[0].id])
            XCTAssertEqual(icon, CGRect(x: 4, y: 152, width: 28, height: 28))
            XCTAssertEqual(ui.anchors["traffic"], CGRect(x: 8, y: 12, width: 20, height: 40))
            XCTAssertEqual(ui.anchors["modes"], CGRect(x: 4, y: 56, width: 28, height: 84))
            XCTAssertEqual(ui.sidebarTargets.count, groups.count)
            if name == "cascade" {
              ui.hover.enter(groups[0].id, anchor: icon)
              try await Task.sleep(for: .milliseconds(525))
              XCTAssertEqual(ui.hover.groupPanel.minX, 40, accuracy: 0.1)
              XCTAssertEqual(ui.hover.groupPanel.minY, 144, accuracy: 0.1)
              XCTAssertEqual(ui.hover.groupPanel.width, 248, accuracy: 0.1)
              let branch = groups[0].branches[1]
              let cap = try XCTUnwrap(ui.sidebarTargets[branch.id])
              ui.hover.inside(true)
              ui.hover.enterLaunch(
                .row(branch.id), anchor: .init(x: cap.maxX - 28, y: cap.minY, width: 24, height: 24))
              try await Task.sleep(for: .milliseconds(525))
              // 4 pt beside the first popup.
              XCTAssertEqual(ui.hover.launchPanel.minX, 292, accuracy: 0.1)
              XCTAssertEqual(ui.hover.launchPanel.width, 288, accuracy: 0.1)
              XCTAssertEqual(ui.hover.launch?.anchor, ui.anchors["worktreeAction"])
              XCTAssertLessThanOrEqual(ui.hover.launchPanel.maxY, CompanionLayout.height - 8)
            }
          } else {
            XCTAssertEqual(ui.anchors["traffic"], CGRect(x: 16, y: 12, width: 60, height: 20))
            let add = try XCTUnwrap(ui.anchors["sidebarAdd"])
            XCTAssertEqual(add.maxX, 228)
            XCTAssertEqual(add.midY, 22)
            XCTAssertEqual(add.height, 26)
            XCTAssertEqual(ui.anchors["modes"], CGRect(x: 12, y: 48, width: 216, height: 32))
            XCTAssertEqual(ui.anchors["avatar"]?.midX, 30)
            // 2 pt beside worktrees and 1 pt beside chats and terminals.
            XCTAssertEqual(ui.anchors["sidebarRail"]?.minX, mode == .projects ? 29 : 29.5)
            XCTAssertEqual(ui.anchors["groupAction"]?.midX, 212)
            XCTAssertEqual(ui.anchors["status"]?.midX, mode == .term ? nil : 212)
            // A drag works out where a row lands from these heights, so the list has to have them too.
            var top: CGFloat = 90
            for group in groups {
              XCTAssertEqual(ui.sidebarTargets[group.id], CGRect(x: 12, y: top, width: 216, height: 32))
              top += SidebarMetrics.height(of: group, folded: false) + SidebarMetrics.gap
              let childRows = group.sidebarRows + group.branches.flatMap(\.rows)
              for row in childRows {
                let frame = try XCTUnwrap(ui.sidebarTargets[row.id])
                XCTAssertEqual(frame.minX, 40)
                XCTAssertEqual(frame.size, CGSize(width: 188, height: 28))
              }
            }
            if mode == .projects {
              XCTAssertEqual(ui.sidebarTargets[groups[0].branches[1].id]?.minY, 254)
              XCTAssertEqual(ui.sidebarTargets[groups[1].id]?.minY, 350)
            }
          }
          try Self.capture(view, name: name, scheme: scheme)
        }
        if mode == .term {
          try await withWindow(ui, scheme, RenderExamples.terminalContent(ui, scheme), check)
        } else {
          try await withWindow(ui, scheme, RenderExamples.chatContent(mode), check)
        }
      }
    }
  }

  @MainActor
  private static func capture(_ view: NSView, name: String, scheme: ColorScheme) throws {
    let path = ProcessInfo.processInfo.environment["FORCAS_SIDEBAR_RENDER_DIR"]
    guard path != nil || ProcessInfo.processInfo.environment["FORCAS_RENDER_DIR"] != nil else { return }
    let size = view.bounds.size
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = size
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try OffscreenTests.export(data, name: "sidebar-" + name, scheme: scheme, scale: 2)
    guard let path else { return }
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try data.write(
      to: directory.appending(path: name + (scheme == .dark ? "-dark.png" : "-light.png")), options: .atomic)
  }
}

/// Shows the whole companion in a window that never comes to the screen.
@MainActor
func withWindow<Content: View>(
  _ ui: CompanionUI, _ scheme: ColorScheme, _ content: Content,
  _ check: @MainActor (NSView) async throws -> Void
) async throws {
  _ = NSApplication.shared
  let root = CompanionFrame(ui: ui) { content }
    .environment(\.colorScheme, scheme)
    .environment(\.allowsRuntimeRequests, false)
    .environment(\.locale, Locale(identifier: "en_US"))
  let bounds = CGRect(origin: .zero, size: ui.companion.size)
  let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
  let host = NSHostingView(rootView: root)
  host.sizingOptions = []
  window.isReleasedWhenClosed = false
  window.isOpaque = false
  window.backgroundColor = .clear
  window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
  window.contentView = host
  defer {
    window.contentView = nil
    window.close()
  }
  host.frame = bounds
  host.layoutSubtreeIfNeeded()
  try await Task.sleep(for: .milliseconds(110))
  host.layoutSubtreeIfNeeded()
  try await check(host)
}

/// Exercise the SwiftUI button through AppKit without making the test window key or visible.
@MainActor
func clickCompanion(_ view: NSView, at point: CGPoint) throws {
  let window = try XCTUnwrap(view.window)
  window.alphaValue = 0
  window.isExcludedFromWindowsMenu = true
  window.orderBack(nil)
  defer { window.orderOut(nil) }
  for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: kind, location: NSPoint(x: point.x, y: view.bounds.height - point.y),
        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    NSApplication.shared.sendEvent(event)
  }
}
