import AppKit
import ForcasChatUI
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

/// The notch at every place, and the small panel that unfolds from it. No window comes to the front here.
@MainActor
final class NotchFormTests: XCTestCase {
  private let laptop = DisplayGeometry(
    id: "laptop", frame: .init(x: 0, y: 0, width: 1512, height: 982),
    visible: .init(x: 0, y: 0, width: 1512, height: 950), scale: 2, safeTop: 32,
    leftArea: .init(x: 0, y: 950, width: 664, height: 32),
    rightArea: .init(x: 848, y: 950, width: 664, height: 32))
  private let three = NotchExtent(avatars: 3, workers: 3, page: .workers)

  private struct Form {
    let name: String
    let place: DockPlacement
    let bar: MenuBarState
  }

  private var forms: [Form] {
    let beside = DockPlacement(edge: .top, position: 0.2, display: "laptop")
    var all = [
      Form(name: "island", place: .first(on: laptop), bar: .clear),
      Form(name: "bar", place: beside, bar: .opaque), Form(name: "top", place: beside, bar: .clear),
      Form(name: "hidden", place: beside, bar: .hidden)
    ]
    for edge in [DockEdge.top, .left, .right, .bottom] {
      all.append(Form(name: edge.rawValue, place: .init(edge: edge, display: "laptop"), bar: .clear))
    }
    return all
  }

  /// One Bot at work and one that waits.
  private func bots(named names: [String]) -> CompanionUI {
    let groups = names.enumerated().map { index, name in
      CompanionGroup(
        header: .init(
          .bot(source: "local", bot: "\(index)", chat: nil), title: name, icon: .asset("bot"),
          activity: index == 0 ? .needsYou : .working, updated: Double(index)))
    }
    let store = CompanionStore(preferences: WindowPreferences(), preview: .init(bots: groups))
    store.fleet.running = 3
    return CompanionUI(store: store)
  }

  /// The share of pixels that a person could tell apart. Noise in a material stays below the limit.
  private func difference(_ one: NSBitmapImageRep, _ other: NSBitmapImageRep) throws -> Double {
    XCTAssertEqual(one.pixelsWide, other.pixelsWide)
    XCTAssertEqual(one.pixelsHigh, other.pixelsHigh)
    XCTAssertEqual(one.bytesPerRow, other.bytesPerRow)
    let first = try XCTUnwrap(one.bitmapData)
    let second = try XCTUnwrap(other.bitmapData)
    var count = 0
    for y in 0..<min(one.pixelsHigh, other.pixelsHigh) {
      for x in 0..<min(one.pixelsWide, other.pixelsWide) {
        let start = y * one.bytesPerRow + x * 4
        let differs = (start..<start + 4).contains { abs(Int(first[$0]) - Int(second[$0])) > 12 }
        if differs { count += 1 }
      }
    }
    return Double(count) / Double(max(1, one.pixelsWide * one.pixelsHigh))
  }

  /// - Parameter label: Drawn over the notch, to show that a comparison would find it.
  private func render(_ state: CanvasState, _ ui: CompanionUI, label: String? = nil) async throws
    -> NSBitmapImageRep
  {
    _ = NSApplication.shared
    let size = state.sample.canvas.size
    let bounds = CGRect(origin: .zero, size: size)
    let root = PanelCanvas(state: state, files: ui.store.files, ui: ui)
      .overlay {
        if let label {
          Text(verbatim: label).font(.system(size: 10)).foregroundStyle(.red).lineLimit(1)
        }
      }
      .environment(\.colorScheme, .light).environment(\.displayScale, 2)
      .environment(\.allowsRuntimeRequests, false).environment(\.locale, Locale(identifier: "en_US"))
      // The mark of a Bot at work breathes, so no two pictures of it would be the same.
      .environment(\.pauseActivityAnimation, true)
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    let holder = IslandPanel(rect: bounds)
    holder.appearance = NSAppearance(named: .aqua)
    holder.contentView = host
    defer {
      holder.contentView = nil
      holder.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = size
    host.cacheDisplay(in: bounds, to: bitmap)
    return bitmap
  }

  // MARK: - Content

  func testNoFormDrawsTheNameOfABot() async throws {
    let short = bots(named: ["a", "b"])
    let long = bots(named: ["firebuddy with a long name", "forcass"])
    for form in forms {
      let one = RenderExamples.notch(short, on: laptop, at: form.place, bar: form.bar)
      let other = RenderExamples.notch(long, on: laptop, at: form.place, bar: form.bar)
      XCTAssertEqual(one.sample, other.sample, form.name)
      let first = try await render(one, short)
      let second = try await render(other, long)
      let same = try difference(first, second)
      XCTAssertLessThan(same, 0.002, "\(form.name) looks the same whatever the Bots are called")
      let named = try await render(other, long, label: "forcass")
      let found = try difference(first, named)
      XCTAssertGreaterThan(found, 0.002, "\(form.name): a name would be found")
    }
  }

  func testAProjectChatShowsOnlyWhileItNeedsThePerson() {
    for (mark, count) in [(CompanionActivity.needsYou, 2), (.working, 1), (.unread, 1)] {
      let content = RenderExamples.indicator(mark).store.notch
      XCTAssertEqual(content.avatars.filter { $0.id.mode == .projects }.count, count - 1, "\(mark)")
      XCTAssertEqual(content.avatars.count, count, "\(mark)")
    }
  }

  func testOnlyVoiceOverSaysNames() throws {
    let ui = bots(named: ["firebuddy", "forcass"])
    let content = ui.store.notch
    XCTAssertEqual(
      NotchSpeech.label(content, inChats: 1),
      "2 Bots, firebuddy needs you, 3 Workers running, 2 terminal and 1 chat")
    XCTAssertEqual(NotchSpeech.workers(1, inChats: 0), "1 Worker running")
    XCTAssertEqual(NotchSpeech.workers(2, inChats: 2), "2 Workers running")
    let empty = NotchContent(avatars: [], workers: 0, usage: [], showsUsage: true, preferred: .usage)
    XCTAssertEqual(NotchSpeech.label(empty, inChats: 0), "Forcas")

    let cards = try Subscription.merge(RenderExamples.quotas(accounts: 2))
    let usage = NotchContent(avatars: [], workers: 0, usage: cards, showsUsage: true, preferred: .usage)
    let label = NotchSpeech.label(usage, inChats: 0)
    XCTAssertTrue(label.contains("48%"), label)
    XCTAssertTrue(label.contains("47%"), label)
  }

  func testRingsTurnAmberAt80AndRedAt90() {
    XCTAssertEqual([0, 79].map(QuotaRing.Level.init), [.fine, .fine])
    XCTAssertEqual([80, 89].map(QuotaRing.Level.init), [.high, .high])
    XCTAssertEqual([90, 100, 140].map(QuotaRing.Level.init), [.critical, .critical, .critical])
  }

  func testAScrollOverTheNotchTurnsItsSlot() throws {
    XCTAssertEqual(SlotPager.Phase(phase: .began, momentum: []), .began)
    XCTAssertEqual(SlotPager.Phase(phase: .changed, momentum: []), .changed)
    XCTAssertEqual(SlotPager.Phase(phase: .ended, momentum: []), .ended)
    XCTAssertEqual(SlotPager.Phase(phase: .cancelled, momentum: []), .ended)
    XCTAssertEqual(SlotPager.Phase(phase: [], momentum: .changed), .momentum)
    XCTAssertEqual(SlotPager.Phase(phase: [], momentum: []), .unphased, "The wheel of a mouse")

    let usage = try RenderExamples.quotas(accounts: 4)
    let store = CompanionStore(preferences: WindowPreferences(), preview: .init(), initialUsage: usage)
    store.subscriptions.showInPill = true
    store.fleet.running = 2
    XCTAssertEqual(store.notch.page, .workers)
    let row = NotchExtent(store.notch).length(isVertical: false)
    store.turnSlot()
    XCTAssertEqual(store.notch.page, .usage)
    XCTAssertEqual(store.notch.rings.count, 4)
    XCTAssertGreaterThan(NotchExtent(store.notch).length(isVertical: false), row)
    store.turnSlot()
    XCTAssertEqual(store.notch.page, .workers)

    // The panel and the window keep their scrolling, and so does a drag.
    let state = RenderExamples.notch(CompanionUI(store: store), on: laptop)
    XCTAssertTrue(state.sample.isNotch)
    state.sample.moving = true
    XCTAssertFalse(state.sample.isNotch)
    let opened = RenderExamples.notch(CompanionUI(store: store), on: laptop, opened: true)
    XCTAssertFalse(opened.sample.isNotch)
  }

  // MARK: - Shape

  func testEveryFormIsFlatOnItsEdgeAndTakesNoClicksBesideIt() {
    for form in forms {
      let metrics = DockMetrics(laptop, bar: form.bar)
      let host = form.place.host(on: laptop, bar: form.bar)
      let rect = metrics.rest(three, at: form.place)
      let pose = IslandPose.notch(rect, on: host)
      let canvas = pose.footprint.insetBy(dx: -20, dy: -20)
      let local = IslandPose.local(rect, in: canvas)
      XCTAssertEqual(pose.openness, 0)
      XCTAssertTrue(pose.contains(.init(x: local.midX, y: local.midY), in: canvas), form.name)
      XCTAssertFalse(pose.contains(.zero, in: canvas), form.name)
      let ends: [(DockEdge, CGPoint)] = [
        (.top, .init(x: local.midX, y: local.minY + 0.5)),
        (.bottom, .init(x: local.midX, y: local.maxY - 0.5)),
        (.left, .init(x: local.minX + 0.5, y: local.midY)),
        (.right, .init(x: local.maxX - 0.5, y: local.midY))
      ]
      for (edge, point) in ends where edge == host.edge {
        XCTAssertTrue(pose.contains(point, in: canvas), "\(form.name) reaches its edge")
      }
      guard case .glass(let edge) = host else { continue }
      let corners = [
        (CGPoint(x: local.minX + 1, y: local.minY + 1), edge == .top || edge == .left),
        (CGPoint(x: local.maxX - 1, y: local.minY + 1), edge == .top || edge == .right),
        (CGPoint(x: local.minX + 1, y: local.maxY - 1), edge == .bottom || edge == .left),
        (CGPoint(x: local.maxX - 1, y: local.maxY - 1), edge == .bottom || edge == .right)
      ]
      for (point, isSquare) in corners {
        XCTAssertEqual(pose.contains(point, in: canvas), isSquare, form.name)
      }
    }
  }

  func testTheIslandIsBlackAndItsSpreadingFootTakesNoClicks() {
    let rect = DockMetrics(laptop, bar: .clear).rest(three, at: .first(on: laptop))
    let pose = IslandPose.notch(rect, on: .hardware)
    XCTAssertEqual(pose.black, 1)
    XCTAssertEqual(pose.band, rect.height)
    XCTAssertEqual(pose.footprint, rect.insetBy(dx: -4, dy: 0))
    XCTAssertFalse(pose.contains(.init(x: 2, y: 1), in: pose.footprint))
    XCTAssertTrue(pose.contains(.init(x: 5, y: 1), in: pose.footprint))
  }

  func testMenuBarDockSitsBelowTheBarWithTransparentShoulders() {
    let place = DockPlacement(edge: .top, position: 0.2, display: "laptop")
    let rect = DockMetrics(laptop, bar: .opaque).rest(three, at: place)
    XCTAssertEqual(rect.size, CGSize(width: 104, height: 28))
    XCTAssertEqual(rect.maxY, laptop.visible.maxY)
    let pose = IslandPose.notch(rect, on: .menuBar)
    XCTAssertEqual(pose.frame, rect)
    XCTAssertNil(pose.anchor)
    XCTAssertEqual(pose.footprint, rect.insetBy(dx: -8, dy: 0))
    XCTAssertTrue(pose.contains(.init(x: 60, y: 16), in: pose.footprint))
    XCTAssertFalse(pose.contains(.init(x: 1, y: 24), in: pose.footprint))
  }

  func testCornersNeverGetLargerThanTheirSide() {
    XCTAssertEqual(RectangleCornerRadii.all(24).fitted(to: .init(width: 200, height: 100)), .all(24))
    XCTAssertEqual(RectangleCornerRadii.all(24).fitted(to: .init(width: 200, height: 24)), .all(12))
    let left = RectangleCornerRadii.flat(.left, radius: 16)
    XCTAssertEqual(left.fitted(to: .init(width: 28, height: 40)), left)
    XCTAssertEqual(left.topLeading, 0)
    XCTAssertEqual(left.bottomTrailing, 16)
    let half = RectangleCornerRadii.flat(.top, radius: 12).interpolated(to: .all(24), progress: 0.5)
    XCTAssertEqual(half.topLeading, 12)
    XCTAssertEqual(half.bottomLeading, 18)
  }

  // MARK: - Window

  func testTheLevelFollowsTheFormAndTheSystem() {
    typealias Level = NSWindow.Level
    XCTAssertGreaterThan(Level.aboveMenuBar.rawValue, Level.mainMenu.rawValue)
    XCTAssertGreaterThan(Level.aboveMenuBar.rawValue, Level.statusBar.rawValue)
    // Only the physical notch overlaps the system menu bar.
    XCTAssertEqual(Level.notch(on: .hardware), .aboveMenuBar)
    XCTAssertEqual(Level.notch(on: .menuBar), .floating)
    for edge in [DockEdge.top, .left, .right, .bottom] {
      XCTAssertEqual(Level.notch(on: .glass(edge)), .floating)
    }
  }

  func testShortcutsOpenAndCloseOneThing() {
    XCTAssertEqual(IslandPresentation.notch.toggled, .window)
    XCTAssertEqual(IslandPresentation.sticky.toggled, .window, "⌥Space expands the small panel")
    XCTAssertEqual(IslandPresentation.window.toggled, .notch)
    XCTAssertEqual(IslandPresentation.sticky.closing, .panel)
    XCTAssertEqual(IslandPresentation.window.closing, .content)
    XCTAssertEqual(IslandPresentation.notch.closing, .notch)
  }

  func testAPullIsFeltWhenAnEdgeLetsGoAndWhenOneTakesIt() {
    func taps(_ last: DragStage, _ next: DragStage) -> Bool {
      IslandWindowController.taps(from: last, to: next)
    }
    XCTAssertTrue(taps(.attached(.top), .capsule(landing: .top)))
    XCTAssertTrue(taps(.capsule(landing: .left), .attached(.left)))
    XCTAssertTrue(taps(.attached(.top), .attached(.left)))
    XCTAssertFalse(taps(.attached(.top), .attached(.top)))
    XCTAssertFalse(taps(.capsule(landing: .top), .preview))
    XCTAssertFalse(taps(.preview, .capsule(landing: .top)))
  }

  func testTheMenuMovesTheNotchAndItsPlaceIsKept() throws {
    let preferences = WindowPreferences()
    let ui = CompanionUI(store: CompanionStore(preferences: preferences, preview: .init()))
    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    for edge in [DockEdge.left, .right, .bottom, .top] {
      ui.onMove(edge)
      XCTAssertEqual(controller.notchEdge, edge)
      XCTAssertEqual(preferences.arrays[DockPlacement.key]?.first, edge.rawValue)
    }
    XCTAssertFalse(controller.panel.isVisible)
  }

  func testTheSystemDoesNotPushTheNotchOutOfTheMenuBar() throws {
    let screen = try XCTUnwrap(NSScreen.screens.first)
    let top = CGRect(x: screen.frame.midX - 60, y: screen.frame.maxY - 28, width: 120, height: 28)
    let panel = IslandPanel(rect: top)
    defer { panel.close() }
    XCTAssertEqual(panel.constrainFrameRect(top, to: screen), top)
    panel.setFrame(top, display: false)
    XCTAssertEqual(panel.frame.maxY, screen.frame.maxY)
    for part in [NSWindow.CollectionBehavior.canJoinAllSpaces, .fullScreenAuxiliary, .stationary] {
      XCTAssertTrue(panel.collectionBehavior.contains(part))
    }
  }

  /// The whole way on a real panel: into the top edge, open with one click, closed by one outside.
  func testOneClickOnTheFoldedNotchOpensThePanelAndItStaysOpen() async throws {
    let ui = try await RenderExamples.window(.bots)
    weak var keyWindow: NSWindow?
    let controller = try XCTUnwrap(IslandWindowController(ui: ui, keyWindow: { keyWindow }))
    defer { controller.stop() }
    let panel = controller.panel
    ui.onMinimize()
    XCTAssertEqual(controller.presentation, .notch)
    let screen = try XCTUnwrap(NSScreen.screens.first)
    if screen.displayGeometry.notch != nil {
      XCTAssertEqual(panel.frame.maxY, screen.frame.maxY)
      XCTAssertGreaterThan(panel.level.rawValue, NSWindow.Level.mainMenu.rawValue)
    } else {
      XCTAssertEqual(panel.frame.maxY, screen.visibleFrame.maxY)
      XCTAssertEqual(panel.level, .floating)
    }
    XCTAssertTrue(controller.host.acceptsFirstMouse(for: nil), "The first click counts in any app")
    XCTAssertFalse(panel.styleMask.contains(.resizable), "The collapsed notch has no resize grips")

    panel.alphaValue = 0
    panel.orderFrontRegardless()
    controller.host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(120))
    let folded = panel.frame
    // On a camera housing the middle has nothing to see, but it takes the click as well.
    for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: kind, location: CGPoint(x: folded.width / 2, y: folded.height / 2), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
          eventNumber: 1, clickCount: 1, pressure: 1))
      panel.sendEvent(event)
    }
    let opened = ProcessInfo.processInfo.systemUptime
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertEqual(controller.presentation, .sticky)

    // What the same click brings along: Forcas comes to the front and the keyboard moves for a moment.
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
    controller.clickedOutside(at: CGPoint(x: folded.midX, y: folded.midY), time: opened - 1)
    XCTAssertEqual(controller.presentation, .sticky)
    try await Task.sleep(for: .milliseconds(900))
    XCTAssertEqual(controller.presentation, .sticky)
    XCTAssertEqual(controller.state.sample.pose.panel, 1)
    XCTAssertEqual(controller.state.sample.pose.panelSize.height, 400)
    XCTAssertFalse(panel.styleMask.contains(.resizable))

    let now = ProcessInfo.processInfo.systemUptime
    let small = controller.state.sample.pose.frame
    controller.clickedOutside(at: CGPoint(x: small.midX, y: small.midY), time: now)
    XCTAssertEqual(controller.presentation, .sticky, "A click on the panel itself")
    controller.clickedOutside(at: CGPoint(x: small.midX, y: small.minY - 40), time: now)
    XCTAssertEqual(controller.presentation, .notch)

    ui.onExpand()
    XCTAssertEqual(controller.presentation, .window)
    XCTAssertEqual(panel.level, .normal)
    XCTAssertFalse(panel.isFloatingPanel)
    ui.onToggle()
    XCTAssertEqual(controller.presentation, .window, "⌥Space brings back a covered window")
    keyWindow = panel
    ui.onToggle()
    XCTAssertEqual(controller.presentation, .notch, "⌥Space folds the window")
    XCTAssertTrue(panel.isFloatingPanel)
    keyWindow = nil
    ui.onToggle()
    XCTAssertEqual(controller.presentation, .window, "and brings it back")
    XCTAssertEqual(panel.level, .normal)
    XCTAssertFalse(panel.isFloatingPanel)
  }

  func testOnlyTheFirstMomentForgivesALostKeyboard() {
    XCTAssertTrue(IslandWindowController.isSettling(since: 100, at: 100.2))
    XCTAssertFalse(IslandWindowController.isSettling(since: 100, at: 100.6))
  }

  func testOpeningAFilePickerDuringUnfoldingDoesNotReclaimTheKeyboard() async throws {
    let picker = NSOpenPanel()
    let ui = CompanionUI(store: CompanionStore(preferences: WindowPreferences(), preview: .init()))
    weak var keyWindow: NSWindow?
    let controller = try XCTUnwrap(IslandWindowController(ui: ui, keyWindow: { keyWindow }))
    defer { controller.stop() }
    let panel = controller.panel
    panel.alphaValue = 0
    ui.onMinimize()
    panel.orderFrontRegardless()
    ui.onSticky()
    XCTAssertEqual(controller.presentation, .sticky)
    keyWindow = picker
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
    for _ in 0..<20 where controller.sticky { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(controller.presentation, .notch)
    XCTAssertFalse(panel.acceptsKeyboard)
    XCTAssertEqual(picker.level, .normal)
  }

  // MARK: - Dragging and the small panel

  func testDraggingTheCapsuleIntoAWindowDropsItsTemporaryLevelOnRelease() throws {
    let ui = CompanionUI(store: CompanionStore(preferences: WindowPreferences(), preview: .init()))
    var pointer = CGPoint.zero
    let display = laptop
    let controller = try XCTUnwrap(
      IslandWindowController(
        ui: ui, dragLocation: { pointer }, mediaTime: { 0 }, displays: { [display] }))
    defer { controller.stop() }
    let panel = controller.panel
    ui.onMove(.left)
    ui.onMinimize()
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    XCTAssertEqual(panel.level, .floating)
    let notch = controller.state.sample.pose.frame
    pointer = CGPoint(x: notch.midX, y: notch.midY)
    let press = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: panel.convertPoint(fromScreen: pointer), modifierFlags: [],
        timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1,
        pressure: 1))
    _ = panel.route?(press)
    pointer.x += 120
    ui.onDrag()
    controller.advanceMotion(at: 1)
    XCTAssertEqual(controller.state.sample.pose.preview, 1)
    XCTAssertEqual(panel.level, .aboveMenuBar)
    XCTAssertTrue(panel.isFloatingPanel)
    ui.onRelease()
    XCTAssertEqual(controller.presentation, .window)
    XCTAssertEqual(panel.level, .normal)
    XCTAssertFalse(panel.isFloatingPanel)
    controller.advanceMotion(at: 1)
    XCTAssertEqual(panel.level, .normal)
    XCTAssertFalse(panel.hidesOnDeactivate)
  }

  func testADragGoesThroughOneOutline() throws {
    let metrics = DockMetrics(laptop, bar: .opaque)
    let place = DockPlacement(edge: .top, position: 0.2, display: "laptop")
    let rect = metrics.rest(three, at: place)
    let start = CGPoint(x: rect.midX, y: rect.midY)
    var drag = DockDrag(rect, at: place, extent: three, on: metrics, pressed: start)
    func pull(_ lift: CGFloat) -> IslandPose {
      .dragged(drag.move(to: .init(x: start.x, y: start.y - lift), on: metrics))
    }
    let held = pull(8)
    XCTAssertEqual(held.host, .menuBar)
    XCTAssertEqual(held.borrowed, 1)
    XCTAssertNil(held.anchor)
    let capsule = pull(44)
    XCTAssertNil(capsule.host)
    XCTAssertEqual(capsule.frame.size, DockDrag.capsule)
    XCTAssertEqual(capsule.corners, .all(18))
    let preview = pull(120)
    XCTAssertEqual(preview.preview, 1)
    XCTAssertEqual(preview.openness, 1)
    XCTAssertEqual(preview.corners, .all(CompanionLayout.windowRadius))
  }

  func testThePanelUnfoldsFromEveryFormWithoutLeavingItsEdge() throws {
    for form in forms {
      let metrics = DockMetrics(laptop, bar: form.bar)
      let host = form.place.host(on: laptop, bar: form.bar)
      let rect = metrics.rest(three, at: form.place)
      let folded = IslandPose.notch(rect, on: host)
      let opened = IslandPose.small(metrics.panel(from: rect, on: host), from: rect, on: host)
      XCTAssertEqual(opened.panelSize, .init(width: 420, height: 400), form.name)
      let motion = IslandTransition(from: folded, to: opened, began: 0, velocity: 0, display: laptop)
      XCTAssertEqual(motion.spring.response, 0.34)
      XCTAssertFalse(motion.includesCompanion)
      // A hidden menu bar still reserves the physical camera strip on this display.
      let ceiling = laptop.visible.maxY
      if host.edge == .top { XCTAssertEqual(opened.frame.maxY, ceiling, form.name) }
      var top = folded.frame.maxY
      for tick in 1...60 {
        guard let pose = motion.pose(at: Double(tick) / 120) else { break }
        XCTAssertTrue(motion.canvas.contains(pose.footprint), form.name)
        XCTAssertEqual(pose.host, host)
        XCTAssertEqual(pose.panelSize, opened.panelSize, "Its content never changes its layout")
        switch host {
        case .hardware, .glass(.top):
          // Straight to its place: never back up, and never past it.
          XCTAssertLessThanOrEqual(pose.frame.maxY, top + 0.5, form.name)
          XCTAssertGreaterThanOrEqual(pose.frame.maxY, ceiling - 0.5, form.name)
          top = pose.frame.maxY
        case .glass(.bottom): XCTAssertEqual(pose.frame.minY, 0, accuracy: 0.5)
        case .glass(.left): XCTAssertEqual(pose.frame.minX, 0, accuracy: 0.5)
        case .glass(.right): XCTAssertEqual(pose.frame.maxX, 1512, accuracy: 0.5)
        case .menuBar: XCTAssertEqual(pose.anchor, rect)
        }
      }
    }
  }

  func testTheSmallPanelHasA36PointRailWithoutNames() async throws {
    XCTAssertEqual(CompanionLayout.rail, 36)
    let ui = try await RenderExamples.window(.bots)
    let session = ui.store.session
    session.activeSessionId = RenderExamples.chat.session
    session.connectionStatus = .liveUnix(runtimeId: "fixture")
    session.chatReady = true
    session.chatItems = [
      .init(itemId: "a", sequence: 1, kind: .userMessage(text: "Check the shortcuts.")),
      .init(itemId: "b", sequence: 2, kind: .assistantMessage(text: "All of them work.", isStreaming: false))
    ]
    for form in forms {
      let state = RenderExamples.notch(ui, on: laptop, at: form.place, bar: form.bar, opened: true)
      let image = try await render(state, ui)
      let pose = state.sample.pose
      let rect = pose.local(in: state.sample.canvas)
      func alpha(_ x: CGFloat, _ y: CGFloat) throws -> CGFloat {
        try XCTUnwrap(image.colorAt(x: Int(2 * x), y: Int(2 * y))).alphaComponent
      }
      XCTAssertGreaterThan(try alpha(rect.midX, rect.midY), 0.2, form.name)
      // The two corners away from the edge are round.
      let isLow = pose.host?.edge == .bottom
      let isRight = pose.host?.edge == .right
      let y = isLow ? rect.minY + 1 : rect.maxY - 1
      XCTAssertEqual(try alpha(isRight ? rect.minX + 1 : rect.maxX - 1, y), 0, form.name)
    }
    XCTAssertNil(ui.hover.group, "The rail opens no card with names")
  }

  func testTheWindowKeepsTheDraftOfThePanel() async throws {
    let ui = try await RenderExamples.window(.bots, snapshot: .init(bots: [RenderExamples.bots()[0]]))
    ui.store.session.activeSessionId = RenderExamples.chat.session
    let draft = ui.store.session.activeDraft
    draft.text = "Only half of the answer"
    XCTAssertEqual(ui.store.panelTarget, RenderExamples.chat, "An unsent draft keeps its chat")
    XCTAssertFalse(ui.store.session.quickState(of: draft).canSend, "There is no host in this test")
    ui.store.didEnterNotch()
    XCTAssertNil(ui.store.didLeaveNotch(inPanel: true, opening: ui.store.panelTarget))
    ui.store.didLeaveNotch()
    XCTAssertTrue(ui.store.session.activeDraft === draft)
  }
}
