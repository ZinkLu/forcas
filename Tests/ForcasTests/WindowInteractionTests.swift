import AppKit
import ForcasChatUI
import ForcasCore
import SwiftUI
import XCTest

@testable import Forcas

final class WindowInteractionTests: XCTestCase {
  @MainActor
  private final class StackedDrag {
    var time: CFTimeInterval = 0
    var pointer = CGPoint.zero
    let lower: DisplayGeometry

    init(housing: Bool = false) {
      lower = DisplayGeometry(
        id: "lower", frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
        visible: CGRect(x: 0, y: 0, width: 1440, height: housing ? 866 : 876), scale: 2,
        safeTop: housing ? 34 : 0,
        leftArea: CGRect(x: 0, y: 866, width: 620, height: 34),
        rightArea: CGRect(x: 820, y: 866, width: 620, height: 34))
    }

    func begin(straddling: Bool = false) throws -> IslandWindowController {
      let upper = DisplayGeometry(
        id: "upper", frame: lower.frame.offsetBy(dx: 0, dy: 900),
        visible: lower.visible.offsetBy(dx: 0, dy: 900), scale: 2)
      let ui = CompanionUI(store: CompanionStore(preferences: WindowPreferences(), preview: .init()))
      let controller = try XCTUnwrap(
        IslandWindowController(
          ui: ui, dragLocation: { self.pointer }, mediaTime: { self.time }, displays: { [upper, self.lower] })
      )
      let panel = controller.panel
      if straddling {
        panel.alphaValue = 0
        panel.orderFrontRegardless()
      }
      let grab = CGPoint(x: panel.frame.width / 2, y: straddling ? 60 : panel.frame.height - 22)
      pointer = panel.convertPoint(toScreen: grab)
      let press = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: .leftMouseDown, location: grab, modifierFlags: [], timestamp: time,
          windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      _ = panel.route?(press)
      pointer = CGPoint(x: lower.frame.midX, y: lower.visible.maxY)
      ui.onDrag()
      XCTAssertTrue(controller.isMotionClockRunning)
      return controller
    }
  }

  @MainActor
  func testStationaryDwellPreviewsAndSpringsToTheLowerMenuBarEvenAtTheSeam() throws {
    let drag = StackedDrag()
    let controller = try drag.begin(straddling: true)
    defer { controller.stop() }
    let free = controller.state.sample.pose
    XCTAssertGreaterThan(free.frame.midY, drag.lower.frame.maxY)
    // No mouse events between entering the band and the middle of the preview spring.
    controller.advanceMotion(at: 0.249)
    XCTAssertEqual(controller.state.sample.pose, free)
    XCTAssertEqual(controller.panel.level, .normal)
    XCTAssertFalse(controller.panel.isFloatingPanel)
    controller.advanceMotion(at: 0.25)
    controller.advanceMotion(at: 0.33)
    let preview = controller.state.sample.pose
    XCTAssertEqual(controller.panel.level, .normal)
    XCTAssertFalse(controller.panel.isFloatingPanel)
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if reduced {
      XCTAssertEqual(preview.pull, 1)
    } else {
      XCTAssertEqual(
        preview.pull, MagneticSnapEngine.progress(elapsed: 0.08, response: 0.28, damping: 0.8),
        accuracy: 0.001)
      XCTAssertLessThan(preview.frame.height, free.frame.height)
    }

    drag.time = 0.33
    drag.pointer.y = drag.lower.frame.maxY
    controller.ui.onDrag()
    let releasing = controller.state.sample.pose
    controller.ui.onRelease()
    XCTAssertEqual(controller.presentation, .notch)
    XCTAssertEqual(controller.panel.level, .floating)
    XCTAssertTrue(controller.panel.isFloatingPanel)
    XCTAssertEqual(controller.ui.store.notchPlace, .first(on: drag.lower))
    if !reduced {
      XCTAssertEqual(controller.state.sample.pose, releasing)
      XCTAssertTrue(controller.state.sample.transition)
      controller.advanceMotion(at: 0.39)
      XCTAssertLessThan(controller.state.sample.pose.frame.height, releasing.frame.height)
      XCTAssertGreaterThan(controller.state.sample.pose.pull, 0)
    }
    controller.advanceMotion(at: 1)
    XCTAssertEqual(controller.state.sample.pose.host, .menuBar)
    XCTAssertEqual(controller.panel.level, .floating)
    XCTAssertEqual(controller.state.sample.pose.frame.maxY, drag.lower.visible.maxY)
    XCTAssertFalse(controller.isMotionClockRunning)
  }

  @MainActor
  func testStationaryReleaseDocksOnTheLowerHousingWithoutAnotherDragEvent() throws {
    let drag = StackedDrag(housing: true)
    let controller = try drag.begin()
    defer { controller.stop() }
    controller.advanceMotion(at: 0.25)
    controller.advanceMotion(at: 0.35)
    XCTAssertGreaterThan(controller.state.sample.pose.pull, 0)
    drag.time = 0.35
    controller.ui.onRelease()
    XCTAssertEqual(controller.presentation, .notch)
    XCTAssertEqual(controller.ui.store.notchPlace, .first(on: drag.lower))
    XCTAssertEqual(controller.state.sample.pose.host, .hardware)
    XCTAssertEqual(controller.panel.level, .aboveMenuBar)
    XCTAssertTrue(controller.panel.isFloatingPanel)
    XCTAssertEqual(controller.state.sample.pose.frame.maxY, drag.lower.frame.maxY)
    XCTAssertFalse(controller.isMotionClockRunning)

    let panel = controller.panel
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    controller.toggleSticky()
    XCTAssertEqual(panel.level, .aboveMenuBar, "The housing stays visible as the panel unfolds")
    controller.advanceMotion(at: 1)
    XCTAssertEqual(panel.level, .floating)
    XCTAssertTrue(panel.isFloatingPanel)
    controller.collapse()
    XCTAssertEqual(panel.level, .aboveMenuBar)
    controller.expand()
    XCTAssertEqual(panel.level, .normal)
    XCTAssertFalse(panel.isFloatingPanel)
  }

  @MainActor
  func testCrossingOrPullingBelowTheBandReversesTheSharedPreview() throws {
    for cross in [true, false] {
      let drag = StackedDrag()
      let controller = try drag.begin()
      defer { controller.stop() }
      let size = controller.state.sample.pose.frame.size
      controller.advanceMotion(at: 0.25)
      controller.advanceMotion(at: 0.8)
      XCTAssertEqual(controller.state.sample.pose.pull, 1)
      drag.time = 0.81
      if cross {
        drag.pointer.y = drag.lower.frame.maxY + 0.5
      } else {
        drag.pointer.y = drag.lower.visible.maxY - 6
        controller.ui.onDrag()
        XCTAssertEqual(controller.state.sample.pose.pull, 1)
        drag.pointer.y -= 0.5
      }
      controller.ui.onDrag()
      controller.advanceMotion(at: 0.89)
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        XCTAssertGreaterThan(controller.state.sample.pose.pull, 0)
        XCTAssertLessThan(controller.state.sample.pose.pull, 1)
      }
      controller.advanceMotion(at: 1.5)
      XCTAssertEqual(controller.state.sample.pose.pull, 0)
      XCTAssertEqual(controller.state.sample.pose.frame.size, size)
      drag.time = 1.5
      controller.ui.onRelease()
      XCTAssertEqual(controller.presentation, .window)
      XCTAssertEqual(controller.panel.level, .normal)
      XCTAssertFalse(controller.panel.isFloatingPanel)
      XCTAssertNil(controller.ui.store.notchPlace)
    }
  }

  @MainActor
  func testDwellTickRechecksThePointerAndCancellationStopsTheClock() throws {
    let drag = StackedDrag()
    let controller = try drag.begin()
    defer { controller.stop() }
    drag.pointer.y = drag.lower.frame.maxY + 1
    controller.advanceMotion(at: 0.25)
    XCTAssertFalse(controller.isMotionClockRunning)
    XCTAssertEqual(controller.state.sample.pose.pull, 0)
    drag.time = 0.3
    drag.pointer.y = drag.lower.visible.maxY
    controller.ui.onDrag()
    XCTAssertTrue(controller.isMotionClockRunning)
    controller.hide()
    XCTAssertFalse(controller.isMotionClockRunning)
    controller.advanceMotion(at: 1)
    XCTAssertEqual(controller.state.sample.pose.pull, 0)
    XCTAssertNil(controller.ui.store.notchPlace)
  }

  @MainActor
  func testFastCrossingAndEarlyReleaseDiscardTheDwell() throws {
    let drag = StackedDrag()
    let controller = try drag.begin()
    defer { controller.stop() }
    drag.time = 0.1
    drag.pointer.y = drag.lower.frame.maxY + 1
    controller.ui.onDrag()
    XCTAssertFalse(controller.isMotionClockRunning)
    controller.advanceMotion(at: 0.4)
    XCTAssertEqual(controller.state.sample.pose.pull, 0)
    drag.time = 0.5
    drag.pointer.y = drag.lower.frame.maxY
    controller.ui.onDrag()
    XCTAssertTrue(controller.isMotionClockRunning)
    drag.time = 0.749
    controller.ui.onRelease()
    XCTAssertFalse(controller.isMotionClockRunning)
    controller.advanceMotion(at: 2)
    XCTAssertEqual(controller.presentation, .window)
    XCTAssertNil(controller.ui.store.notchPlace)
    XCTAssertEqual(controller.state.sample.pose.pull, 0)
  }

  @MainActor
  func testPanelTracksThePointerThroughTheMenuBarWithoutMoveNotifications() throws {
    let display = try XCTUnwrap(NSScreen.screens.max { $0.frame.maxY < $1.frame.maxY }).displayGeometry
    let top = display.frame.maxY
    let store = CompanionStore(preferences: WindowPreferences(), preview: .init())
    let ui = CompanionUI(store: store)
    var pointer = CGPoint.zero
    let controller = try XCTUnwrap(IslandWindowController(ui: ui, dragLocation: { pointer }))
    defer { controller.stop() }
    let panel = controller.panel
    // Simulate a panel blocked by the menu bar. Only pointer events can drive the remaining drag.
    NotificationCenter.default.removeObserver(controller, name: NSWindow.didMoveNotification, object: panel)
    func route(_ type: NSEvent.EventType) throws {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: .init(x: panel.frame.width / 2, y: panel.frame.height - 22),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: panel.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      _ = panel.route?(event)
    }
    func begin() throws {
      let window = controller.state.sample.pose.frame
      pointer = CGPoint(x: window.midX, y: window.maxY - 22)
      try route(.leftMouseDown)
      pointer = CGPoint(x: display.frame.midX, y: display.visible.maxY - 22)
      ui.onDrag()
      XCTAssertEqual(controller.state.sample.pose.frame.maxY, display.visible.maxY)
      XCTAssertEqual(controller.state.sample.pose.pull, 0)
    }

    try begin()
    let size = controller.state.sample.pose.frame.size
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    pointer.y = top - 2
    let entry = CACurrentMediaTime()
    try route(.leftMouseDragged)
    XCTAssertEqual(controller.state.sample.pose.frame.size, size, "No jump on contact")
    if !reduced {
      XCTAssertEqual(controller.state.sample.pose.pull, 0)
      controller.advanceMotion(at: entry + 0.08)
      let entering = controller.state.sample
      XCTAssertGreaterThan(entering.pose.pull, 0)
      XCTAssertLessThan(entering.pose.pull, 1)
      XCTAssertLessThan(entering.pose.frame.height, size.height)
      XCTAssertEqual(entering.canvas.size, size)
    }
    controller.advanceMotion(at: entry + 1)
    let held = controller.state.sample.pose
    XCTAssertEqual(held.pull, 1)
    XCTAssertEqual(panel.level, .normal)
    XCTAssertFalse(panel.isFloatingPanel)
    pointer.y = top - 5
    try route(.leftMouseDragged)
    XCTAssertEqual(controller.state.sample.pose.pull, 1)
    let beforeCancel = controller.state.sample.pose
    pointer.y = top - 12
    let exit = CACurrentMediaTime()
    try route(.leftMouseDragged)
    XCTAssertEqual(controller.state.sample.pose.frame, beforeCancel.frame.offsetBy(dx: 0, dy: -7))
    if !reduced {
      XCTAssertEqual(controller.state.sample.pose.pull, 1)
      controller.advanceMotion(at: exit + 0.08)
      let returning = controller.state.sample.pose
      XCTAssertGreaterThan(returning.pull, 0)
      XCTAssertLessThan(returning.pull, 1)
      XCTAssertGreaterThan(returning.frame.height, beforeCancel.frame.height)
      XCTAssertLessThan(returning.frame.height, size.height)
    }
    controller.advanceMotion(at: exit + 1)
    XCTAssertEqual(controller.state.sample.pose.frame.size, size)
    XCTAssertEqual(controller.state.sample.pose.pull, 0)
    pointer.y = top - 4
    try route(.leftMouseUp)
    XCTAssertEqual(controller.presentation, .window)
    XCTAssertEqual(panel.level, .normal)
    XCTAssertFalse(panel.isFloatingPanel)
    XCTAssertEqual(controller.state.sample.pose.pull, 0)
    XCTAssertNil(store.notchPlace)

    // A release may be the only event at the final location, in either direction.
    try begin()
    pointer.y = top
    try route(.leftMouseDragged)
    pointer.y = top - 12
    ui.onRelease()
    XCTAssertEqual(controller.presentation, .window)
    XCTAssertNil(store.notchPlace)

    try begin()
    pointer.y = top
    try route(.leftMouseUp)
    XCTAssertEqual(controller.presentation, .notch)
    XCTAssertTrue(panel.isFloatingPanel)
    XCTAssertEqual(panel.level, display.notch == nil ? .floating : .aboveMenuBar)
    XCTAssertEqual(store.notchPlace?.display, display.id)
    XCTAssertEqual(store.notchPlace?.edge, .top)
    XCTAssertEqual(store.notchPlace?.onHousing, display.notch != nil)
  }

  @MainActor
  func testReversalAndReleaseContinueFromTheDisplayedPreview() throws {
    try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    let display = try XCTUnwrap(NSScreen.screens.max { $0.frame.maxY < $1.frame.maxY }).displayGeometry
    let ui = CompanionUI(store: CompanionStore(preferences: WindowPreferences(), preview: .init()))
    var pointer = CGPoint.zero
    let controller = try XCTUnwrap(IslandWindowController(ui: ui, dragLocation: { pointer }))
    defer { controller.stop() }
    let panel = controller.panel
    // A hidden panel finishes synchronously. Keep this one transparent to exercise the normal handoff.
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    let header = CGPoint(x: panel.frame.width / 2, y: panel.frame.height - 22)
    pointer = panel.convertPoint(toScreen: header)
    let press = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: header, modifierFlags: [], timestamp: CACurrentMediaTime(),
        windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    _ = panel.route?(press)
    pointer = CGPoint(x: display.frame.midX, y: display.frame.maxY)
    let entry = CACurrentMediaTime()
    ui.onDrag()
    controller.advanceMotion(at: entry + 0.06)
    let entering = controller.state.sample.pose
    XCTAssertGreaterThan(entering.pull, 0)
    XCTAssertLessThan(entering.pull, 1)
    pointer.y -= 12
    ui.onDrag()
    XCTAssertEqual(controller.state.sample.pose.pull, entering.pull)
    controller.advanceMotion(at: CACurrentMediaTime() + 0.04)
    let leaving = controller.state.sample.pose
    XCTAssertLessThan(leaving.pull, entering.pull)
    pointer.y += 12
    ui.onDrag()
    XCTAssertEqual(controller.state.sample.pose.pull, leaving.pull)
    controller.advanceMotion(at: CACurrentMediaTime() + 0.05)
    let preview = controller.state.sample.pose
    XCTAssertGreaterThan(preview.pull, leaving.pull)

    ui.onRelease()
    let start = controller.state.sample
    XCTAssertEqual(controller.presentation, .notch)
    XCTAssertEqual(start.pose, preview)
    XCTAssertTrue(start.transition)
    XCTAssertTrue(start.canvas.contains(preview.footprint))
    let release = CACurrentMediaTime()
    controller.advanceMotion(at: release + 0.06)
    let middle = controller.state.sample
    XCTAssertEqual(middle.canvas, start.canvas)
    XCTAssertLessThan(middle.pose.frame.height, preview.frame.height)
    XCTAssertGreaterThan(middle.pose.pull, 0)
    XCTAssertLessThan(middle.pose.pull, preview.pull)
    controller.advanceMotion(at: release + 1)
    let end = controller.state.sample
    XCTAssertTrue(end.isNotch)
    XCTAssertFalse(end.transition)
    XCTAssertEqual(end.pose.pull, 0)
    XCTAssertEqual(end.canvas, end.pose.footprint)
    XCTAssertTrue(start.canvas.contains(end.canvas))
    XCTAssertLessThan(end.pose.frame.height, middle.pose.frame.height)
  }

  @MainActor
  func testTerminalIMEComposesAndCommitsAttributedTextWithoutAWindow() throws {
    _ = NSApplication.shared
    let screen = try TerminalScreen.decode(Data("prompt".utf8), viewport: .init(columns: 80, rows: 24))
    let view = TerminalResponder.InputView(
      parent: TerminalResponder(
        terminal: TerminalSession(),
        screen: screen, layout: .init(column: 7, size: .init(width: 560, height: 384)),
        selection: .constant(nil),
        composition: .constant(""), focused: .constant(false)))
    let none = NSRange(location: NSNotFound, length: 0)
    XCTAssertFalse(view.hasMarkedText())
    XCTAssertEqual(view.markedRange(), none)
    view.setMarkedText(
      NSAttributedString(string: "ni好"), selectedRange: .init(location: 2, length: 1),
      replacementRange: none)
    XCTAssertEqual(view.markedRange(), NSRange(location: 0, length: 3))
    XCTAssertEqual(view.selectedRange(), NSRange(location: 2, length: 1))
    var actual = none
    XCTAssertEqual(
      view.attributedSubstring(
        forProposedRange: .init(location: 1, length: 12),
        actualRange: &actual)?.string, "i好")
    XCTAssertEqual(actual, NSRange(location: 1, length: 2))
    XCTAssertNil(view.attributedSubstring(forProposedRange: none, actualRange: nil))
    view.insertText("你好", replacementRange: none)
    XCTAssertFalse(view.hasMarkedText())
    XCTAssertEqual(view.markedRange(), none)
    XCTAssertEqual(view.focusRingType, .none)
    XCTAssertNil(view.window)
  }

  func testExpansionAndCollapseReserveEveryDisplayLinkFrame() throws {
    let display = DisplayGeometry(
      frame: .init(x: -1728, y: 0, width: 1728, height: 1117),
      visible: .init(x: -1728, y: 52, width: 1728, height: 1033), scale: 2)
    let companion = IslandPose.expanded(display.companion(minimal: false, files: true))
    let camera = IslandPose.notch(CGRect(x: -1096, y: 1081, width: 464, height: 36), on: .hardware)
    let metrics = DockMetrics(display, bar: .clear)
    let pill = IslandPose.notch(metrics.rest(.init(avatars: 1), at: .first(on: display)), on: .glass(.top))
    XCTAssertEqual(companion.corners, .all(24))
    XCTAssertEqual(camera.corners, .flat(.top, radius: 12))
    XCTAssertEqual(pill.corners, .flat(.top, radius: 16))
    for (from, to) in [
      (companion, camera), (camera, companion), (companion, pill), (pill, companion), (pill, camera)
    ] {
      for velocity in [-100.0, 0.0, 100.0] {
        let motion = IslandTransition(from: from, to: to, began: 2, velocity: velocity, display: display)
        XCTAssertTrue(motion.canvas.contains(from.frame))
        XCTAssertTrue(motion.canvas.contains(to.frame))
        XCTAssertEqual(motion.includesCompanion, from == companion || to == companion)
        for tick in 0...100 {
          guard let pose = motion.pose(at: 2 + Double(tick) / 120) else { break }
          XCTAssertTrue(motion.canvas.contains(pose.frame))
          XCTAssertTrue((0...1).contains(pose.companion))
          XCTAssertEqual(pose.frame.minX, display.pixel(pose.frame.minX))
          XCTAssertEqual(pose.frame.maxY, display.pixel(pose.frame.maxY))
          let position = pose.local(in: motion.canvas)
          XCTAssertEqual(position.minY, motion.canvas.maxY - pose.frame.maxY)
          XCTAssertEqual(position.minX, pose.frame.minX - motion.canvas.minX)
        }
        XCTAssertNil(motion.pose(at: 4))
      }
    }
  }

  func testTransparentPaddingAndClippedCornersOutsideContentShape() {
    let frame = CGRect(x: 24, y: 32, width: 225, height: 36)
    let path = DynamicIslandShape(corners: .all(18)).path(in: frame)
    XCTAssertFalse(path.contains(.zero))
    XCTAssertFalse(path.contains(.init(x: 25, y: 33)))
    XCTAssertTrue(path.contains(.init(x: frame.midX, y: frame.midY)))
    XCTAssertTrue(path.contains(.init(x: frame.maxX - 4, y: frame.midY)))
    let flush = DynamicIslandShape(corners: .flat(.top, radius: 16)).path(in: frame)
    XCTAssertTrue(flush.contains(.init(x: 25, y: 33)))
    XCTAssertFalse(flush.contains(.init(x: 25, y: frame.maxY - 1)))
  }

  @MainActor
  func testRailDebounceGraceAndChildCorridor() async throws {
    let hover = RailHover()
    let first = RenderExamples.project
    let second = LaunchPlace.row(RenderExamples.branch)
    let frame = CGRect(x: 11, y: 189, width: 34, height: 34)
    hover.enter(first, anchor: frame)
    hover.leave(first)
    try await Task.sleep(for: .milliseconds(120))
    XCTAssertNil(hover.group)
    hover.enter(first, anchor: frame)
    XCTAssertNil(hover.group)
    try await Task.sleep(for: .milliseconds(130))
    XCTAssertEqual(hover.group?.id, first)
    hover.groupPanel = .init(x: 60, y: 180, width: 248, height: 218)
    hover.track(.init(x: 52, y: 206))
    hover.leave(first)
    try await Task.sleep(for: .milliseconds(180))
    XCTAssertEqual(hover.group?.id, first)
    hover.inside(true)
    hover.enterLaunch(second, anchor: .init(x: 270, y: 208, width: 20, height: 20))
    try await Task.sleep(for: .milliseconds(130))
    XCTAssertEqual(hover.launch?.place, second)
    hover.launchPanel = .init(x: 316, y: 184, width: 176, height: 200)
    hover.track(.init(x: 302, y: 283))
    hover.leaveLaunch(second)
    hover.inside(false)
    try await Task.sleep(for: .milliseconds(180))
    XCTAssertEqual(hover.launch?.place, second)
    hover.insideLaunch(true)
    hover.track(.init(x: 500, y: 500))
    hover.insideLaunch(false)
    try await Task.sleep(for: .milliseconds(190))
    XCTAssertNil(hover.launch)
    XCTAssertNil(hover.group)
  }

  @MainActor
  func testDefaultAppFallbackOnlyOpensAnExistingRegularFile() throws {
    let folder = URL.temporaryDirectory.appending(path: "Forcas-open-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "sample.bin")
    try Data([1, 0, 0xff]).write(to: url)
    var opened: [URL] = []
    func record(_ value: URL) -> Bool {
      opened.append(value)
      return true
    }
    XCTAssertTrue(DefaultAppCard.open(url, using: record))
    XCTAssertFalse(DefaultAppCard.open(url) { _ in false })
    XCTAssertFalse(DefaultAppCard.open(folder, using: record))
    XCTAssertFalse(DefaultAppCard.open(try XCTUnwrap(URL(string: "https://example.invalid")), using: record))
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    XCTAssertFalse(DefaultAppCard.open(url, using: record))
    try FileManager.default.removeItem(at: url)
    XCTAssertFalse(DefaultAppCard.open(url, using: record))
    let original = folder.appending(path: "original.bin")
    try Data([1, 0, 0xff]).write(to: original)
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: original)
    XCTAssertFalse(DefaultAppCard.open(url, using: record))
    XCTAssertEqual(opened, [url])
  }

  @MainActor
  func testEveryBundledAgentBrandDecodesAndWarmCacheIsOffline() async throws {
    let folder = URL.temporaryDirectory.appending(
      path: "Forcas-registry-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let registry = AgentIconRegistry(directory: folder)
    for (name, id) in CommandIcons.agents {
      let source = try XCTUnwrap(AppResources.url(name, extension: "svg"))
      let bytes = try Data(contentsOf: source)
      XCTAssertTrue(AgentIconRegistry.isSVG(bytes), name)
      try bytes.write(to: folder.appendingPathComponent(id + ".svg"))
      let cached = await registry.icon(for: name)
      XCTAssertEqual(cached, bytes, name)
      for size: CGFloat in [8, 12] {
        let remote = await GlyphCache.official(name, size: size, registry: registry)
        let bundled = try XCTUnwrap(GlyphCache.image(named: name, size: size))
        for glyph in [bundled, try XCTUnwrap(remote)] {
          let bitmap = try XCTUnwrap(glyph.representations.first as? NSBitmapImageRep)
          XCTAssertEqual(glyph.size, CGSize(width: size, height: size))
          XCTAssertEqual(bitmap.pixelsWide, Int(size) * 4)
          XCTAssertEqual(bitmap.pixelsHigh, Int(size) * 4)
          let pixels = try XCTUnwrap(bitmap.bitmapData)
          let alpha = (0..<bitmap.pixelsHigh).flatMap { y in
            (0..<bitmap.pixelsWide).map { x in pixels[y * bitmap.bytesPerRow + 4 * x + 3] }
          }
          XCTAssertTrue(alpha.contains { $0 == 0 }, name)
          // The dot matrix of fast-agent is subpixel at 8 pt. Check coverage across the mark.
          if name == "fast-agent" {
            XCTAssertGreaterThan(alpha.reduce(0) { $0 + Int($1) }, alpha.count * 4, name)
          } else {
            XCTAssertTrue(alpha.contains { $0 > 200 }, name)
          }
        }
        XCTAssertTrue(GlyphCache.image(named: name, size: size) === bundled)
      }
    }
    let unknown = await registry.icon(for: "unknown-agent")
    XCTAssertNil(unknown)
    let directory = try XCTUnwrap(AppResources.url("codex", extension: "svg")).deletingLastPathComponent()
    let bundled = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "svg" }.map { $0.deletingPathExtension().lastPathComponent }
    XCTAssertTrue(Set(bundled).isDisjoint(with: DesignGlyph.shapes.keys), "The design draws these icons")
    for symbol in bundled + DesignGlyph.shapes.keys {
      let glyph = try XCTUnwrap(GlyphCache.image(named: symbol), symbol)
      XCTAssertTrue(glyph.isTemplate)
      XCTAssertGreaterThan(glyph.size.width, 0)
    }
    XCTAssertNil(GlyphCache.image(named: "../missing"))
  }
}
