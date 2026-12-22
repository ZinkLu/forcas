import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

final class SidebarPolishTests: XCTestCase {
  @MainActor
  func testTrafficLightsHideAndFoldInBothLayouts() async throws {
    for minimal in [false, true] {
      let ui = try await RenderExamples.window(.bots, minimal: minimal)
      var actions: [String] = []
      ui.onClose = { actions.append("hide") }
      ui.onMinimize = { actions.append("fold") }
      try await withWindow(ui, .light, EmptyView()) { view in
        let lights = try XCTUnwrap(ui.anchors["traffic"])
        XCTAssertEqual(lights.size, CGSize(width: 20, height: 40))
        let first = CGPoint(x: lights.minX + 10, y: lights.minY + 10)
        let last = CGPoint(x: lights.maxX - 10, y: lights.maxY - 10)
        try clickCompanion(view, at: first)
        try clickCompanion(view, at: last)
        XCTAssertEqual(actions, ["hide", "fold"])
      }
    }
  }

  @MainActor
  func testRowCreationPopupsStayAnchoredAndEscapeReturnsFromAgentChoice() async throws {
    for mode in [CompanionMode.bots, .projects] {
      let ui = try await RenderExamples.window(mode)
      let target = try XCTUnwrap(ui.store.group?.id)
      try await withWindow(ui, .light, EmptyView()) { view in
        let frame = try XCTUnwrap(ui.sidebarTargets[target])
        try clickCompanion(view, at: .init(x: frame.maxX - 14, y: frame.midY))
        try await Task.sleep(for: .milliseconds(360))
        XCTAssertEqual(ui.overlay, .newSession(target, worktree: false))
        XCTAssertEqual(ui.overlayFrame.size, .init(width: 264, height: 164))
        XCTAssertEqual(ui.overlayFrame.minX, 224)
        XCTAssertEqual(ui.anchors["sheetHeader"]?.height, 44)
        if mode == .projects {
          try clickCompanion(view, at: .init(x: ui.overlayFrame.midX, y: ui.overlayFrame.maxY - 23))
          try await Task.sleep(for: .milliseconds(240))
          XCTAssertEqual(ui.overlayFrame.size, .init(width: 264, height: 200))
          XCTAssertTrue(ui.routeKey(ShellKeyCode.escape, composing: false))
          try await Task.sleep(for: .milliseconds(240))
          XCTAssertEqual(ui.overlayFrame.size, .init(width: 264, height: 164))
          try clickCompanion(view, at: .init(x: ui.overlayFrame.midX, y: ui.overlayFrame.minY + 66))
          try await Task.sleep(for: .milliseconds(240))
          XCTAssertTrue(ui.routeKey(ShellKeyCode.escape, composing: false))
          XCTAssertEqual(ui.overlay, .newSession(target, worktree: false))
        }
        ui.dismissOutside(.init(x: 600, y: 300))
        XCTAssertNil(ui.overlay)
      }
    }
  }

  @MainActor
  func testTitleMenuPendingRowsAndSessionRowsHaveSeparateKeyboardTargets() async throws {
    let ui = try await RenderExamples.window(.bots)
    let bot = RenderExamples.bots()[1]
    ui.store.selection = bot.rows[0].id
    ui.overlay = .sessionList
    try await withWindow(ui, .dark, EmptyView()) { view in
      XCTAssertEqual(ui.overlayFrame.origin, .init(x: 328, y: 44))
      XCTAssertEqual(ui.overlayFrame.size, .init(width: 268, height: 108))
      try clickCompanion(view, at: .init(x: ui.overlayFrame.midX, y: ui.overlayFrame.minY + 52))
      try await Task.sleep(for: .milliseconds(120))
      XCTAssertEqual(ui.overlayFrame.size, .init(width: 268, height: 160))
      XCTAssertTrue(ui.routeKey(ShellKeyCode.downArrow, composing: false))
      XCTAssertTrue(ui.routeKey(ShellKeyCode.returnKey, composing: false))
      XCTAssertNil(ui.overlay)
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
        @MainActor func find(in node: NSView) -> NSScrollView? {
          if let scroll = node as? NSScrollView { return scroll }
          for child in node.subviews {
            if let scroll = find(in: child) { return scroll }
          }
          return nil
        }
        let scroll = try XCTUnwrap(find(in: view))
        XCTAssertFalse(scroll.hasVerticalScroller)
        XCTAssertFalse(scroll.hasHorizontalScroller)
        XCTAssertGreaterThan(try XCTUnwrap(scroll.documentView).frame.height, scroll.contentSize.height)
      }
      try checkScrollView()
      XCTAssertNil(ui.sidebarTargets[selected])
      ui.onResize = { [weak view, weak ui] in
        if let ui { view?.window?.setContentSize(ui.companion.size) }
      }
      let header = try XCTUnwrap(ui.anchors["sheetHeader"])
      try clickCompanion(view, at: CGPoint(x: header.maxX - 30, y: header.midY))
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

  @MainActor
  func testReorderUsesWholeGroupSlotsAndPersistsOnlyOnDrop() throws {
    let bots = RenderExamples.bots()
    let ids = bots.map(\.id)
    let frames = [
      ids[0]: CGRect(x: 12, y: 96, width: 216, height: 98),
      ids[1]: CGRect(x: 12, y: 198, width: 216, height: 68),
      ids[2]: CGRect(x: 12, y: 270, width: 216, height: 32)
    ]
    let prefs = WindowPreferences()
    let store = CompanionStore(preferences: prefs, preview: .init(bots: bots))
    var drag = BotDrag(id: ids[0], startY: 96, translation: 71)
    XCTAssertEqual(drag.destination(in: frames), ids[1])
    XCTAssertEqual(drag.displacement(of: ids[1], destination: ids[1], frames: frames), -102)
    XCTAssertEqual(drag.displacement(of: ids[2], destination: ids[1], frames: frames), 0)
    drag.translation = 110
    XCTAssertEqual(drag.destination(in: frames), ids[2])
    let reverse = BotDrag(id: ids[2], startY: 270, translation: -170)
    XCTAssertEqual(reverse.destination(in: frames), ids[0])
    XCTAssertEqual(reverse.displacement(of: ids[0], destination: ids[0], frames: frames), 36)
    XCTAssertEqual(drag.offset(in: frames.mapValues { $0.offsetBy(dx: 0, dy: -30) }), 140)
    XCTAssertNil(prefs.arrays["companion.bots"])
    store.reorderBot(drag.id, before: drag.destination(in: frames))
    let restored = CompanionStore(preferences: prefs)
    XCTAssertEqual(restored.order.ids(.bots), [ids[1], ids[2], ids[0], ids[3], ids[4]].map(\.orderKey))
    XCTAssertTrue(restored.retention.pinned.isEmpty)
  }

  @MainActor
  func testBotDisclosureAndDragUseDifferentGestures() async throws {
    let ui = try await RenderExamples.window(.bots)
    let first = ui.store.groups[0].id
    let last = ui.store.groups[4].id
    try await withWindow(ui, .light, EmptyView()) { view in
      let window = try XCTUnwrap(view.window)
      // AppKit drops mouse events for unordered windows. Keep the non-key test
      // window fully transparent and below the desktop's other windows.
      window.alphaValue = 0
      window.isExcludedFromWindowsMenu = true
      window.orderBack(nil)
      defer { window.orderOut(nil) }
      @MainActor func send(_ kind: NSEvent.EventType, y: CGFloat) throws {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: kind, location: NSPoint(x: 70, y: view.bounds.height - y),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        NSApplication.shared.sendEvent(event)
      }
      try send(.leftMouseDown, y: 112)
      try send(.leftMouseUp, y: 112)
      try await Task.sleep(for: .milliseconds(380))
      XCTAssertTrue(ui.store.collapsed.contains(first))
      let end = try XCTUnwrap(ui.sidebarTargets[last]).midY
      try send(.leftMouseDown, y: 112)
      try send(.leftMouseDragged, y: 126)
      try send(.leftMouseDragged, y: end)
      try await Task.sleep(for: .milliseconds(330))
      XCTAssertEqual(try XCTUnwrap(ui.sidebarTargets[first]).midY, end, accuracy: 0.1)
      XCTAssertEqual(try XCTUnwrap(ui.sidebarTargets[last]).midY, end - 36, accuracy: 0.1)
      try send(.leftMouseUp, y: end)
      try await Task.sleep(for: .milliseconds(60))
      XCTAssertEqual(ui.store.order.ids(.bots).last, first.orderKey)
      XCTAssertTrue(ui.store.collapsed.contains(first))
    }
  }

  @MainActor
  func testStaleExitCannotCancelNextIconOrOrphanTheChild() async throws {
    let hover = RailHover()
    let first = RenderExamples.projects()[1].id
    let next = RenderExamples.project
    let box = CGRect(x: 4, y: 192, width: 36, height: 36)
    hover.enter(first, anchor: box.offsetBy(dx: 0, dy: 42), immediate: true)
    hover.enter(next, anchor: box)
    hover.leave(first)
    try await Task.sleep(for: .milliseconds(160))
    XCTAssertEqual(hover.group?.id, next)
    hover.groupPanel = CGRect(x: 60, y: 180, width: 248, height: 211)
    let button = CGRect(x: 268, y: 279, width: 20, height: 20)
    hover.enterBranch(RenderExamples.branch, anchor: button, immediate: true)
    hover.track(.init(x: 620, y: 400))
    hover.leaveBranch(RenderExamples.branch)
    hover.inside(false)
    try await Task.sleep(for: .milliseconds(175))
    XCTAssertEqual(hover.branch?.id, RenderExamples.branch)
    hover.cancelBranch()
    try await Task.sleep(for: .milliseconds(175))
    XCTAssertNil(hover.group)
    XCTAssertNil(hover.branch)
  }

  @MainActor
  func testLongRetainedCapKeepsQuickCreateAtTheRightEdge() async throws {
    let ui = try await RenderExamples.window(.projects)
    let branch = CompanionBranch(
      RenderExamples.branch, title: "feature/sidebar-a11y-and-very-long-branch",
      host: "a-long-remote-development-host", rail: 1, rows: [])
    let group = CompanionGroup(header: RenderExamples.projects()[0].header, branches: [branch])
    ui.store.snapshot = .init(projects: [group])
    let ticket = ui.store.retention.sidebarAction()
    let key = try XCTUnwrap(branch.id.groupKey)
    ui.store.retention.didClose(key, remaining: 0, action: ticket)
    ui.hover.enterBranch(branch.id, anchor: .init(x: 200, y: 132, width: 20, height: 20), immediate: true)
    try await withWindow(ui, .light, EmptyView()) { _ in
      XCTAssertEqual(ui.sidebarTargets[branch.id], CGRect(x: 40, y: 132, width: 188, height: 20))
      XCTAssertEqual(ui.anchors["worktreeAction"], CGRect(x: 200, y: 132, width: 20, height: 20))
      XCTAssertEqual(ui.hover.branchPanel.minX, 224)
      XCTAssertEqual(ui.store.retention.retained, key)
      ui.quickJump()
      XCTAssertNil(ui.store.retention.retained)
      XCTAssertNil(ui.hover.branch)
    }
  }

  @MainActor
  func testRailBotAndHostMenusUseTheirOwnWidth() async throws {
    for mode in [CompanionMode.bots, .term] {
      let ui = try await RenderExamples.window(mode, minimal: true)
      let group = try XCTUnwrap(ui.store.groups.first)
      ui.hover.enter(group.id, anchor: .init(x: 4, y: 192, width: 36, height: 36), immediate: true)
      try await withWindow(ui, .light, EmptyView()) { _ in
        XCTAssertEqual(
          ui.hover.groupPanel, CGRect(x: 48, y: 184, width: mode == .bots ? 248 : 224, height: 128))
        let row = try XCTUnwrap(ui.sidebarTargets[group.rows[0].id])
        XCTAssertEqual(row, CGRect(x: 60, y: 240, width: mode == .bots ? 224 : 200, height: 28))
        if mode == .term { XCTAssertNil(ui.anchors["status"]) }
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
            XCTAssertEqual(icon, CGRect(x: 4, y: 192, width: 36, height: 36))
            let lights = try XCTUnwrap(ui.anchors["traffic"])
            XCTAssertEqual(lights.size, CGSize(width: 20, height: 40))
            XCTAssertEqual(lights.midX, icon.midX)
            XCTAssertEqual(ui.sidebarTargets.count, groups.count)
            if name == "cascade" {
              ui.hover.enter(groups[0].id, anchor: icon)
              try await Task.sleep(for: .milliseconds(525))
              XCTAssertEqual(ui.hover.groupPanel.minX, 48, accuracy: 0.1)
              XCTAssertEqual(ui.hover.groupPanel.minY, 184, accuracy: 0.1)
              XCTAssertEqual(ui.hover.groupPanel.width, 248, accuracy: 0.1)
              let branch = groups[0].branches[1]
              let cap = try XCTUnwrap(ui.sidebarTargets[branch.id])
              ui.hover.inside(true)
              ui.hover.enterBranch(
                branch.id, anchor: .init(x: cap.maxX - 28, y: cap.minY, width: 20, height: 20))
              try await Task.sleep(for: .milliseconds(525))
              XCTAssertEqual(ui.hover.branchPanel.minX, 304, accuracy: 0.1)
              XCTAssertEqual(ui.hover.branchPanel.width, 176, accuracy: 0.1)
              XCTAssertEqual(ui.hover.branch?.anchor, ui.anchors["worktreeAction"])
              XCTAssertLessThanOrEqual(ui.hover.branchPanel.maxY, CompanionLayout.height - 12)
            }
          } else {
            XCTAssertEqual(ui.anchors["traffic"], CGRect(x: 12, y: 10, width: 20, height: 40))
            XCTAssertEqual(ui.anchors["sidebarAdd"]?.midY, 30)
            XCTAssertEqual(ui.anchors["avatar"]?.midX, 32)
            XCTAssertEqual(ui.anchors["sidebarRail"]?.minX, 32)
            XCTAssertEqual(ui.anchors["groupAction"]?.midX, 210)
            XCTAssertEqual(ui.anchors["status"]?.midX, mode == .term ? nil : 210)
            for group in groups {
              XCTAssertEqual(ui.sidebarTargets[group.id]?.size, CGSize(width: 216, height: 32))
              for row in group.leaves {
                let frame = try XCTUnwrap(ui.sidebarTargets[row.id])
                XCTAssertEqual(frame.minX, 40)
                XCTAssertEqual(frame.size, CGSize(width: 188, height: 28))
              }
            }
            if mode == .projects {
              XCTAssertEqual(ui.sidebarTargets[groups[0].branches[1].id]?.minY, 254)
              XCTAssertEqual(ui.sidebarTargets[groups[1].id]?.minY, 344)
            }
          }
          try Self.capture(view, name: name, scheme: scheme)
        }
        if mode == .term {
          try await withWindow(ui, scheme, RenderExamples.terminalContent(), check)
        } else {
          try await withWindow(ui, scheme, RenderExamples.chatContent(mode), check)
        }
      }
    }
  }

  @MainActor
  func testSidebarWorkerChildrenShareTheChatAnchorAndCollapseIndependently() async throws {
    let samples = RenderExamples.bots()
    let first = try XCTUnwrap(samples.first)
    let parent = try XCTUnwrap(first.rows.first)
    var reads = ReadMarkers()
    let tree = BotChatWorkers(
      chatId: "chat",
      raw: [
        "running": [
          ["key": "a", "state": "needs-you", "title": "Check permissions", "agent": "codex", "startedAt": 5],
          ["key": "b", "state": "running", "title": "Run tests", "agent": "claude", "startedAt": 2],
          ["key": "c", "state": "asking-bot", "title": "Sign the bundle", "agent": "gemini", "startedAt": 1]
        ],
        "finished": [
          ["key": "d", "state": "done", "title": "Review code", "agent": "codex", "startedAt": 0],
          ["key": "e", "state": "failed", "title": "Build", "agent": "claude", "startedAt": 0]
        ], "finishedTotal": 10, "failedTotal": 1
      ])
    let workers = SidebarWorkers(tree: tree, key: "bot", reads: &reads, viewing: false)
    let chat = CompanionRow(
      parent.id, title: "Home Chat", icon: parent.icon, activity: workers.activity, workers: workers)
    let group = CompanionGroup(header: first.header, rows: [chat, first.rows[1]])
    let snapshot = CompanionSnapshot(bots: [group] + samples.dropFirst())
    for scheme in [ColorScheme.light, .dark] {
      let ui = try await RenderExamples.window(.bots, snapshot: snapshot)
      try await withWindow(ui, scheme, RenderExamples.chatContent(.bots)) { view in
        let frame = try XCTUnwrap(ui.sidebarTargets[chat.id])
        XCTAssertEqual(frame.size, CGSize(width: 188, height: 28))
        let lower = try XCTUnwrap(ui.sidebarTargets[first.rows[1].id])
        XCTAssertGreaterThan(lower.minY - frame.maxY, 125)
        XCTAssertEqual(ui.anchors["status"]?.midX, 210)
        try Self.capture(view, name: "workers", scheme: scheme)
        try clickCompanion(view, at: CGPoint(x: frame.minX + 18, y: frame.maxY + 16))
        try await Task.sleep(for: .milliseconds(270))
        let collapsed = try XCTUnwrap(ui.sidebarTargets[first.rows[1].id])
        XCTAssertEqual(collapsed.minY - frame.maxY, 32)
        XCTAssertEqual(ui.store.selection, chat.id)
      }
    }
  }

  @MainActor
  private func withWindow<Content: View>(
    _ ui: CompanionUI, _ scheme: ColorScheme, _ content: Content,
    _ check: @MainActor (NSView) async throws -> Void
  ) async throws {
    _ = NSApplication.shared
    let root = CompanionFrame(ui: ui) { content }
      .environment(\.colorScheme, scheme)
      .environment(\.allowsRuntimeRequests, false)
      .environment(\.agentChoices, ["claude", "codex"])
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
