import AppKit
import ForcasChatUI
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

@MainActor
final class WindowContractTests: XCTestCase {
  func testFullBleedWindowAndDrawerColumns() {
    let expected: [(Bool, Bool, CGFloat, CGFloat, CGFloat)] = [
      (false, false, 864, 240, 624), (true, false, 720, 36, 684),
      (false, true, 1080, 240, 632), (true, true, 936, 36, 692)
    ]
    let display = DisplayGeometry(
      frame: .init(x: 0, y: 0, width: 1500, height: 900),
      visible: .init(x: 0, y: 0, width: 1500, height: 860), scale: 2)
    for (minimal, files, width, leading, center) in expected {
      let layout = CompanionLayout(minimal: minimal, files: files)
      XCTAssertEqual(layout.size, CGSize(width: width, height: 632))
      XCTAssertEqual(layout.size, display.companion(minimal: minimal, files: files).size)
      XCTAssertEqual(layout.leading, leading)
      XCTAssertEqual(layout.center, center)
      XCTAssertEqual(CompanionViewport(layout).drawer, files ? 208 : 0)
      XCTAssertEqual(layout.size.height - CompanionLayout.header, 588)
    }
  }

  func testPanelKeepsItsSizeAtAHalfPointOrigin() {
    let rect = CGRect(x: 100.5, y: 100.5, width: 864, height: 632)
    let panel = IslandPanel(rect: rect)
    defer { panel.close() }
    let initial = panel.frame
    XCTAssertEqual(initial.size, rect.size)
    panel.setFrame(rect, display: false)
    XCTAssertEqual(panel.frame, initial)
  }

  func testOnlyFoldedAndStickyPresentationsFloatEvenWhenASpringReverses() throws {
    let ui = CompanionUI(store: CompanionStore(preferences: WindowPreferences(), preview: .init()))
    let controller = try XCTUnwrap(IslandWindowController(ui: ui, mediaTime: { 0 }))
    defer { controller.stop() }
    let panel = controller.panel
    func check(_ presentation: IslandPresentation, _ level: NSWindow.Level, line: UInt = #line) {
      XCTAssertEqual(controller.presentation, presentation, line: line)
      XCTAssertEqual(panel.level, level, line: line)
      XCTAssertEqual(panel.isFloatingPanel, presentation != .window, line: line)
      XCTAssertFalse(panel.hidesOnDeactivate, line: line)
    }

    check(.window, .normal)
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    ui.toggleMinimal()
    controller.advanceMotion(at: 1)
    XCTAssertTrue(ui.store.minimal)
    check(.window, .normal)

    ui.onMove(.left)
    ui.onMinimize()
    check(.notch, .floating)
    controller.advanceMotion(at: 0.08)
    XCTAssertTrue(controller.state.sample.transition)
    ui.onExpand()
    check(.window, .normal)
    controller.advanceMotion(at: 1)
    check(.window, .normal)

    ui.onMinimize()
    controller.advanceMotion(at: 1)
    ui.onSticky()
    check(.sticky, .floating)
    controller.advanceMotion(at: 1)
    check(.sticky, .floating)
    ui.show(.settings)
    XCTAssertEqual(ui.overlay, .settings)
    check(.window, .normal)
    controller.advanceMotion(at: 1)
    ui.quickJump()
    XCTAssertEqual(ui.overlay, .quickJump)
    check(.window, .normal)
  }

  func testColumnsShareTheWidthOfACenteredWindow() {
    let large = CGSize(width: 1120, height: 760)
    for (minimal, files, center) in [
      (false, false, 880), (true, false, 1084), (false, true, 672), (true, true, 876)
    ] {
      let layout = CompanionLayout(minimal: minimal, files: files, enlarged: large)
      XCTAssertEqual(layout.size, large)
      XCTAssertEqual(layout.center, CGFloat(center))
      XCTAssertEqual(CompanionViewport(layout).drawer, files ? 208 : 0)
      // Popups may use the additional height.
      XCTAssertEqual(layout.popoverTop(700, height: 200), 552)
    }
  }

  func testDraggingOutOfTheCapsuleKeepsBothColumnsOnEveryEdge() throws {
    let display = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first).displayGeometry
    let point = CGPoint(x: display.visible.midX, y: display.visible.maxY - 60)
    let preferences = WindowPreferences()
    let store = CompanionStore(preferences: preferences, preview: .init())
    store.setSidebarWidth(273)
    store.setDrawerWidth(327)
    let ui = CompanionUI(store: store)
    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    controller.panel.alphaValue = 0
    for minimal in [false, true] {
      for files in [true, false] {
        store.setMinimal(minimal)
        store.showingFiles = files
        let layout = ui.companion
        let size = display.companion(minimal: minimal, files: files).size
        for edge in DockEdge.allCases {
          ui.onMove(edge)
          ui.onMinimize()
          XCTAssertEqual(controller.presentation, .notch)
          XCTAssertTrue(controller.panel.isFloatingPanel)
          XCTAssertEqual(controller.panel.level, .notch(on: try XCTUnwrap(controller.state.sample.pose.host)))
          XCTAssertEqual(controller.notchEdge, edge)
          XCTAssertNil(controller.state.sample.pose.viewport)
          controller.expand(from: (point, display))
          controller.panel.orderOut(nil)
          XCTAssertEqual(controller.presentation, .window)
          XCTAssertEqual(controller.panel.level, .normal)
          XCTAssertFalse(controller.panel.isFloatingPanel)
          XCTAssertEqual(ui.companion, layout)
          XCTAssertEqual(controller.state.sample.pose.viewport, CompanionViewport(layout, size: size))
          XCTAssertEqual(preferences.bool(forKey: "companion.minimal"), minimal)
          XCTAssertEqual(preferences.double(forKey: CompanionColumnSizing.sidebarWidthKey), 273)
          XCTAssertEqual(preferences.double(forKey: CompanionColumnSizing.drawerWidthKey), 327)
        }
      }
    }
  }

  func testDividerCollapsesSurviveHidingAndReopeningTheCapsule() throws {
    let store = CompanionStore(preferences: WindowPreferences(), preview: .init())
    store.setSidebarWidth(263)
    store.setDrawerWidth(307)
    store.showingFiles = true
    let ui = CompanionUI(store: store)
    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    controller.panel.alphaValue = 0
    for side in [CompanionColumnSizing.DividerSide.left, .right] {
      let frame = controller.panel.frame
      let x = side == .left ? frame.minX + ui.companion.leading : frame.maxX - ui.companion.drawer
      controller.beginDividerDrag(side, at: CGPoint(x: x, y: frame.midY))
      let edge = side == .left ? frame.minX : frame.maxX
      controller.updateDividerDrag(to: CGPoint(x: edge, y: frame.midY))
      controller.endDividerDrag()
    }
    XCTAssertTrue(store.minimal)
    XCTAssertFalse(store.showingFiles)
    ui.onMinimize()
    ui.onClose()
    ui.onToggle()
    let columns = try XCTUnwrap(controller.state.sample.pose.viewport)
    XCTAssertEqual(columns.leading, CompanionColumnSizing.rail)
    XCTAssertEqual(columns.drawer, 0)
    XCTAssertEqual(columns.expandedSidebar, 263)
    XCTAssertEqual(columns.expandedDrawer, 307)
  }

  func testNarrowWindowAndRepeatedPanelFoldsDoNotSaveCompressedWidths() throws {
    let preferences = WindowPreferences()
    let store = CompanionStore(preferences: preferences, preview: .init())
    store.setSidebarWidth(312)
    store.setDrawerWidth(364)
    store.showingFiles = true
    let ui = CompanionUI(store: store)
    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    let panel = controller.panel
    panel.alphaValue = 0
    let original = panel.frame
    let full = try XCTUnwrap(controller.state.sample.pose.viewport)
    var narrow = original
    narrow.size.width = panel.minSize.width
    panel.setFrame(narrow, display: false)
    let compressed = try XCTUnwrap(controller.state.sample.pose.viewport)
    XCTAssertLessThan(compressed.leading, store.sidebarWidth)
    XCTAssertLessThan(compressed.drawer, store.drawerWidth)

    ui.onMinimize()
    for _ in 0..<2 {
      ui.onSticky()
      XCTAssertEqual(controller.presentation, .sticky)
      XCTAssertFalse(store.drawerVisible)
      panel.orderOut(nil)
      ui.onMinimize()
    }
    ui.onExpand()
    panel.orderOut(nil)
    XCTAssertEqual(controller.state.sample.pose.viewport, compressed)
    panel.setFrame(original, display: false)
    XCTAssertEqual(controller.state.sample.pose.viewport, full)
    let reopened = CompanionStore(preferences: preferences, preview: .init())
    XCTAssertFalse(reopened.minimal)
    XCTAssertEqual(reopened.sidebarWidth, 312)
    XCTAssertEqual(reopened.drawerWidth, 364)
  }

  func testStickyCornerResizeSurvivesFoldsAndRelaunchWithoutChangingWindowColumns() throws {
    let preferences = WindowPreferences()
    let store = CompanionStore(preferences: preferences, preview: .init())
    store.setSidebarWidth(258)
    store.setDrawerWidth(306)
    store.showingFiles = true
    let controller = try XCTUnwrap(IslandWindowController(ui: CompanionUI(store: store)))
    defer { controller.stop() }
    let panel = controller.panel
    panel.alphaValue = 0
    let window = controller.state.sample.pose
    controller.collapse()
    XCTAssertFalse(controller.beginStretch(at: .zero))
    controller.toggleSticky()
    let original = controller.state.sample.pose
    let frame = original.frame
    XCTAssertEqual(original.panelSize, DockMetrics.panelSize)
    XCTAssertFalse(controller.beginStretch(at: .init(x: frame.midX, y: frame.maxY - 1)))
    XCTAssertFalse(controller.beginStretch(at: .init(x: frame.midX, y: frame.midY)))
    XCTAssertFalse(controller.beginStretch(at: .init(x: frame.minX - 2, y: frame.midY)))

    let start = CGPoint(x: frame.maxX - 8, y: frame.minY + 8)
    XCTAssertTrue(controller.beginStretch(at: start))
    controller.pull(to: .init(x: start.x + 12, y: start.y - 5))
    controller.pull(to: .init(x: start.x + 38, y: start.y - 25))
    let live = controller.state.sample.pose
    XCTAssertEqual(live.panelSize, CGSize(width: 496, height: 425))
    XCTAssertEqual(live.anchor, original.anchor)
    XCTAssertEqual(live.frame.maxY, frame.maxY)
    XCTAssertEqual(live.frame.midX, frame.midX)
    XCTAssertEqual(panel.frame, live.footprint)
    XCTAssertEqual(store.panelSize, DockMetrics.panelSize, "Do not write preferences during the drag")
    controller.endStretch()
    XCTAssertTrue(controller.sticky)
    XCTAssertEqual(controller.state.sample.pose, live)
    XCTAssertEqual(store.panelSize, live.panelSize)
    XCTAssertNil(controller.ui.enlarged)

    panel.orderOut(nil)
    controller.collapse()
    controller.toggleSticky()
    XCTAssertEqual(controller.state.sample.pose, live)
    panel.orderOut(nil)
    controller.expand()
    XCTAssertEqual(controller.state.sample.pose.viewport, window.viewport)
    XCTAssertFalse(store.minimal)
    XCTAssertTrue(store.showingFiles)
    XCTAssertEqual(store.sidebarWidth, 258)
    XCTAssertEqual(store.drawerWidth, 306)

    let fresh = CompanionStore(preferences: preferences, preview: .init())
    let relaunched = try XCTUnwrap(IslandWindowController(ui: CompanionUI(store: fresh)))
    defer { relaunched.stop() }
    relaunched.panel.alphaValue = 0
    relaunched.collapse()
    relaunched.toggleSticky()
    XCTAssertEqual(relaunched.state.sample.pose.panelSize, live.panelSize)
    XCTAssertTrue(relaunched.beginStretch(at: .init(x: frame.midX, y: live.frame.minY + 1)))
    relaunched.pull(to: .init(x: frame.midX, y: live.frame.minY - 44))
    let escape = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: relaunched.panel.windowNumber, context: nil, characters: "\u{1b}",
        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: ShellKeyCode.escape))
    relaunched.panel.sendEvent(escape)
    XCTAssertEqual(relaunched.state.sample.pose.panelSize, live.panelSize)
    XCTAssertEqual(fresh.panelSize, live.panelSize)
  }

  func testTheGreenButtonCentersTheWindowOnItsDisplayAndBringsItBack() async throws {
    let ui = try await RenderExamples.window(.bots)
    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    // The panel stays hidden, so every change is immediate.
    XCTAssertFalse(controller.panel.isVisible)
    let display = try XCTUnwrap(NSScreen.main ?? NSScreen.screens.first).visibleFrame
    let before = controller.panel.frame
    XCTAssertEqual(before.size, CGSize(width: 864, height: 632))
    ui.onZoom()
    let large = controller.panel.frame
    XCTAssertEqual(
      large.size, CGSize(width: min(1120, display.width - 48), height: min(760, display.height - 48)))
    XCTAssertEqual(large.midX, display.midX, accuracy: 1)
    XCTAssertEqual(large.midY, display.midY, accuracy: 1)
    XCTAssertEqual(ui.companion.size, large.size)
    ui.toggleMinimal()
    XCTAssertEqual(ui.companion.size, large.size)
    XCTAssertEqual(ui.companion.leading, 36)
    ui.toggleMinimal()
    ui.onZoom()
    XCTAssertEqual(controller.panel.frame, before)
    XCTAssertNil(ui.enlarged)
  }

  func testEverySideAndCornerOfTheWindowChangesItsSize() async throws {
    let ui = try await RenderExamples.window(.bots)
    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    let panel = controller.panel
    XCTAssertTrue(panel.styleMask.contains(.resizable))
    XCTAssertGreaterThan(panel.maxSize.width, panel.minSize.width)
    XCTAssertGreaterThan(panel.maxSize.height, panel.minSize.height)
    XCTAssertEqual(controller.host.sizingOptions, [], "The content does not hold the window")
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    let first = panel.frame

    // The lower right corner, pulled inwards. The upper left one stays.
    let corner = CGPoint(x: first.maxX - 8, y: first.minY + 8)
    XCTAssertTrue(controller.beginStretch(at: corner))
    controller.pull(to: CGPoint(x: corner.x - 100, y: corner.y + 60))
    XCTAssertEqual(panel.frame.size, CGSize(width: first.width - 100, height: first.height - 60))
    controller.endStretch()
    let smaller = panel.frame
    XCTAssertEqual(smaller.minX, first.minX)
    XCTAssertEqual(smaller.maxY, first.maxY)
    XCTAssertEqual(ui.companion.size, smaller.size, "The columns follow")
    XCTAssertEqual(ui.companion.center, smaller.width - 240)
    XCTAssertEqual(controller.state.sample.pose.viewport?.size, smaller.size)
    ui.onResize()
    XCTAssertEqual(panel.frame, smaller, "Nothing puts the old size back")

    // The left side.
    XCTAssertTrue(controller.beginStretch(at: CGPoint(x: smaller.minX + 1, y: smaller.midY)))
    controller.pull(to: CGPoint(x: smaller.minX + 21, y: smaller.midY + 50))
    controller.endStretch()
    XCTAssertEqual(panel.frame.width, smaller.width - 20)
    XCTAssertEqual(panel.frame.maxX, smaller.maxX)
    XCTAssertEqual(panel.frame.height, smaller.height)
    XCTAssertFalse(controller.beginStretch(at: CGPoint(x: smaller.midX, y: smaller.midY)))

    // Another app, or macOS itself, arranges the window.
    let other = panel.frame.insetBy(dx: 15, dy: 10)
    panel.setFrame(other, display: false)
    XCTAssertEqual(ui.companion.size, other.size)
    ui.onResize()
    XCTAssertEqual(panel.frame, other)
    XCTAssertFalse(ui.isCentered)
  }

  func testTheGreenButtonGoesBackToTheSizeThatThePersonChose() async throws {
    let ui = try await RenderExamples.window(.bots)
    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    let own = controller.panel.frame.insetBy(dx: 40, dy: 30)
    controller.panel.setFrame(own, display: false)
    XCTAssertEqual(ui.companion.size, own.size)
    ui.onZoom()
    XCTAssertTrue(ui.isCentered)
    XCTAssertGreaterThan(controller.panel.frame.width, own.width)
    ui.onZoom()
    XCTAssertFalse(ui.isCentered)
    XCTAssertEqual(controller.panel.frame, own)
    ui.onMinimize()
    ui.onExpand()
    controller.panel.orderOut(nil)
    XCTAssertEqual(ui.companion.size, own.size, "The notch gives the same window back")
  }

  func testTheWayToTheMiddleHasASpringOfItsOwn() throws {
    let display = DisplayGeometry(
      frame: .init(x: 0, y: 0, width: 1512, height: 982),
      visible: .init(x: 0, y: 60, width: 1512, height: 890), scale: 2)
    var place = WindowPlace()
    place.drop(at: .init(x: 500, y: 900))
    let small = place.frame(minimal: false, files: false, on: display)
    place.zoom(from: small)
    let large = place.frame(minimal: false, files: false, on: display)
    let layout = CompanionLayout(minimal: false, files: false, enlarged: large.size)
    let start = IslandPose.expanded(small, layout: .init(minimal: false, files: false))
    let end = IslandPose.expanded(large, layout: layout)
    let move = IslandTransition(
      from: start, to: end, began: 0, velocity: 0, display: display, spring: .zoom)
    XCTAssertEqual(move.spring, .init(response: 0.42, damping: 0.88))
    for step in 0...40 {
      guard let pose = move.pose(at: Double(step) / 60) else { break }
      XCTAssertTrue(move.canvas.contains(pose.frame))
      XCTAssertEqual(pose.viewport?.leading, 240)
      XCTAssertEqual(pose.viewport?.size, pose.frame.size)
    }
    XCTAssertNil(move.pose(at: 0.7))
    let other = IslandTransition(from: start, to: end, began: 0, velocity: 0, display: display)
    XCTAssertEqual(other.spring, .init(response: 0.28, damping: 0.86))
  }

  func testClickUnfoldsThePanelAndOnlyVisibleShapesInterceptMouseEvents() throws {
    let display = DisplayGeometry(
      frame: .init(x: -1380, y: 150, width: 1380, height: 900),
      visible: .init(x: -1380, y: 150, width: 1380, height: 875), scale: 2)
    let metrics = DockMetrics(display, bar: .opaque)
    let rest = metrics.rest(.init(avatars: 3, workers: 3, page: .workers), at: .first(on: display))
    let folded = IslandPose.notch(rest, on: .menuBar)
    let sticky = IslandPose.small(metrics.panel(from: rest, on: .menuBar), from: rest, on: .menuBar)
    XCTAssertEqual(IslandPresentation.notch.tappingNotch, .sticky)
    XCTAssertEqual(IslandPresentation.sticky.tappingNotch, .notch)
    XCTAssertEqual(IslandPresentation.window.tappingNotch, .window)
    let animation = IslandTransition(from: folded, to: sticky, began: 0, velocity: 0, display: display)
    XCTAssertTrue(animation.canvas.contains(sticky.footprint))
    XCTAssertEqual(animation.spring, .init(response: 0.34, damping: 0.86))
    let sample = try XCTUnwrap(animation.pose(at: 0.05))
    XCTAssertTrue((0.01...0.99).contains(sample.panel))
    let chat = sticky.local(in: animation.canvas)
    let bar = IslandPose.local(try XCTUnwrap(sticky.anchor), in: animation.canvas)
    XCTAssertEqual(chat.size, .init(width: 420, height: 400))
    XCTAssertEqual(chat.minY, bar.minY, "It hangs from the menu bar without a gap")
    XCTAssertEqual(chat.midX, bar.midX, accuracy: 0.5)
    for point in [
      CGPoint(x: chat.midX, y: chat.midY), CGPoint(x: bar.midX, y: bar.minY + 1),
      CGPoint(x: chat.minX + 1, y: chat.minY + 1)
    ] {
      XCTAssertTrue(sticky.contains(point, in: animation.canvas))
    }
    for point in [
      CGPoint.zero, CGPoint(x: chat.minX - 3, y: bar.midY), CGPoint(x: chat.minX - 2, y: chat.midY),
      CGPoint(x: chat.minX + 1, y: chat.maxY - 1), CGPoint(x: chat.midX, y: chat.maxY + 2)
    ] {
      XCTAssertFalse(sticky.contains(point, in: animation.canvas))
    }
    let reduced = IslandTransition(
      from: folded, to: sticky, began: 0, velocity: 0, display: display, reduced: true)
    XCTAssertEqual(reduced.pose(at: 0.08), sticky)
    XCTAssertNil(reduced.pose(at: 0.17))
  }

  func testAClickAnywhereOnTheNotchUnfoldsAndFoldsThePanel() async throws {
    _ = NSApplication.shared
    let quota = try await RenderExamples.window(.bots, snapshot: .init(bots: [RenderExamples.bots()[0]]))
    XCTAssertEqual(quota.store.notch.page, .usage)
    for ui in [RenderExamples.indicator(.working), quota] {
      var presentation = IslandPresentation.notch
      ui.onSticky = { presentation = presentation.tappingNotch }
      ui.onExpand = { presentation = .window }
      let length = NotchExtent(ui.store.notch).length(isVertical: false) + 24
      let bounds = CGRect(x: 0, y: 0, width: length, height: 28)
      let root = NotchView(ui: ui, host: .glass(.top)).frame(width: bounds.width, height: bounds.height)
        .environment(\.allowsRuntimeRequests, false)
      let host = NSHostingView(rootView: root)
      let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      host.sizingOptions = []
      window.contentView = host
      defer {
        window.contentView = nil
        window.close()
      }
      host.frame = bounds
      host.layoutSubtreeIfNeeded()
      try await Task.sleep(for: .milliseconds(110))
      host.layoutSubtreeIfNeeded()
      // The first avatar, then the far end: a ring opens the chat like everything else.
      try clickCompanion(host, at: CGPoint(x: 20, y: 14))
      XCTAssertEqual(presentation, .sticky)
      try clickCompanion(host, at: CGPoint(x: bounds.width - 16, y: 14))
      XCTAssertEqual(presentation, .notch)
      XCTAssertNil(ui.overlay)
    }
  }

  func testStickyAndFullWindowKeepTheSameDraftAndRestoreChatFromTerminal() async throws {
    let ui = try await RenderExamples.window(.bots, minimal: true)
    ui.store.session.activeSessionId = RenderExamples.chat.session
    let draft = ui.store.session.activeDraft
    draft.text = "Continue with the selected test"
    ui.store.showingFiles = true
    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    controller.panel.alphaValue = 0
    ui.onMinimize()
    ui.onSticky()
    XCTAssertTrue(ui.showsPanel)
    XCTAssertFalse(ui.store.drawerVisible)
    ui.onExpand()
    XCTAssertFalse(ui.showsPanel)
    XCTAssertTrue(ui.store.drawerVisible)
    XCTAssertEqual(ui.companion.size, .init(width: 936, height: 632))
    XCTAssertTrue(ui.store.session.activeDraft === draft)
    XCTAssertEqual(ui.store.session.activeDraft.text, "Continue with the selected test")
    XCTAssertEqual(ui.store.snapshot.recentChat, RenderExamples.agent)
    XCTAssertNil(CompanionSnapshot(terminals: RenderExamples.terminals()).recentChat)
  }

  func testOnlyUnreadAndPendingUseMediumAndTerminalsCannotInheritStatus() {
    XCTAssertFalse(CompanionActivity.idle.emphasized)
    XCTAssertFalse(CompanionActivity.working.emphasized)
    XCTAssertTrue(CompanionActivity.needsYou.emphasized)
    XCTAssertTrue(CompanionActivity.unread.emphasized)
    let chat = CompanionRow(
      RenderExamples.chat, title: "Verification", icon: .asset("bot"), activity: .unread)
    XCTAssertEqual(chat.visibleActivity(), .unread)
    XCTAssertEqual(chat.visibleActivity(selected: true), .idle)
    XCTAssertEqual(CompanionActivity.unread.mark.diameter, 4.5)
    XCTAssertEqual(CompanionActivity.working.mark.diameter, 8)
    XCTAssertEqual(CompanionActivity.needsYou.mark.diameter, 6)
    XCTAssertEqual(ActivityDot.slot, 12)
    XCTAssertEqual(CompanionType.label.medium, Font.system(size: 12, weight: .medium).monospacedDigit())
    let targets: [CompanionTarget] = [
      .host("dev"), RenderExamples.terminal,
      .worktree(source: "desktop", key: RenderExamples.main, tab: .pane("shell"))
    ]
    for id in targets {
      for activity in [CompanionActivity.working, .unread, .needsYou, .idle] {
        let row = CompanionRow(id, title: "swift test", icon: .asset("terminal"), activity: activity)
        XCTAssertEqual(row.activity, activity)
        XCTAssertEqual(row.visibleActivity().mark, .idle)
        XCTAssertFalse(row.visibleActivity().emphasized)
      }
    }
  }
}
