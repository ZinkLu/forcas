import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class CompanionStateTests: XCTestCase {
  private let monitor = DisplayGeometry(
    frame: CGRect(x: -2048, y: 192, width: 2048, height: 1152),
    visible: CGRect(x: -2048, y: 232, width: 2048, height: 1088), scale: 1)
  private let retina = DisplayGeometry(
    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visible: CGRect(x: 0, y: 60, width: 1512, height: 890), scale: 2, safeTop: 32,
    leftArea: CGRect(x: 0, y: 950, width: 700, height: 32),
    rightArea: CGRect(x: 812, y: 950, width: 700, height: 32))

  func testPixelsFollowTheScaleOfTheDisplay() {
    XCTAssertEqual(retina.pixel(10.26), 10.5)
    XCTAssertEqual(monitor.pixel(10.26), 10)
  }

  func testDisplaysWithGapsAndLimitedAvailableBounds() {
    let screens = [retina, monitor]
    XCTAssertEqual(MagneticSnapEngine.screen(at: .init(x: -1000, y: 900), on: screens), monitor)
    XCTAssertEqual(MagneticSnapEngine.screen(at: .init(x: -10, y: 10), on: screens), retina)
    XCTAssertEqual(MagneticSnapEngine.screen(at: .init(x: -700, y: 50), on: screens), monitor)
    XCTAssertNil(MagneticSnapEngine.screen(at: .zero, on: []))
    let small = DisplayGeometry(
      frame: CGRect(x: 1800, y: 0, width: 800, height: 600),
      visible: CGRect(x: 1800, y: 44, width: 800, height: 536), scale: 1, safeTop: 20)
    XCTAssertNil(small.notch)
    XCTAssertEqual(small.companion(minimal: false, files: true), small.visible)
    XCTAssertTrue(
      monitor.visible.contains(
        monitor.companion(
          minimal: true, files: false,
          anchor: .init(x: 1024, y: 60))))
  }

  func testTheGreenButtonEnlargesInTheMiddleAndGoesBack() {
    var place = WindowPlace()
    place.drop(at: CGPoint(x: 700, y: 900))
    let before = place.frame(minimal: false, files: false, on: retina)
    XCTAssertEqual(before, CGRect(x: 268, y: 268, width: 864, height: 632))

    // It stands between the menu bar and the Dock of the display it is on.
    place.zoom(from: before)
    let large = place.frame(minimal: false, files: false, on: retina)
    XCTAssertEqual(large.size, CGSize(width: 1120, height: 760))
    XCTAssertEqual(CGPoint(x: large.midX, y: large.midY), CGPoint(x: 756, y: 505))
    // Neither the sidebar nor the file drawer changes its frame.
    for (minimal, files) in [(true, false), (false, true), (true, true)] {
      XCTAssertEqual(place.frame(minimal: minimal, files: files, on: retina), large)
    }
    place.zoom(from: large)
    XCTAssertFalse(place.isEnlarged)
    XCTAssertEqual(place.frame(minimal: false, files: false, on: retina), before)
  }

  func testAnEnlargedWindowThatMovedStaysWhereItIsWhenItShrinks() {
    var place = WindowPlace()
    place.zoom(from: monitor.companion(minimal: false, files: false))
    place.drop(at: CGPoint(x: -1300, y: 1300))
    let moved = place.frame(minimal: false, files: false, on: monitor)
    XCTAssertEqual(moved.size, CGSize(width: 1120, height: 760))
    XCTAssertEqual(CGPoint(x: moved.midX, y: moved.maxY), CGPoint(x: -1300, y: 1300))
    place.zoom(from: moved)
    let small = place.frame(minimal: false, files: false, on: monitor)
    XCTAssertEqual(CGPoint(x: small.midX, y: small.maxY), CGPoint(x: -1300, y: 1300))
    XCTAssertEqual(small.size, CGSize(width: 864, height: 632))
  }

  func testFoldingKeepsTheEnlargedWindowAndTheNotchOpensTheStandardOne() {
    var place = WindowPlace()
    let start = monitor.companion(minimal: false, files: false, anchor: CGPoint(x: -1000, y: 1200))
    place.zoom(from: start)
    let large = place.frame(minimal: false, files: false, on: monitor)
    place.keep(large)
    XCTAssertEqual(place.frame(minimal: false, files: false, on: monitor), large)
    place.zoom(from: large)
    XCTAssertEqual(place.frame(minimal: false, files: false, on: monitor), start)

    place.zoom(from: start)
    place.open(at: CGPoint(x: -900, y: 1250))
    XCTAssertFalse(place.isEnlarged)
    XCTAssertEqual(
      place.frame(minimal: false, files: false, on: monitor),
      CGRect(x: -1332, y: 618, width: 864, height: 632))

    // Its place on a display that is gone means nothing on the next one.
    place.zoom(from: start)
    place.changeDisplay()
    XCTAssertTrue(place.isEnlarged)
    XCTAssertEqual(place.frame(minimal: false, files: false, on: retina).midX, retina.visible.midX)
  }

  func testAnEnlargedWindowLeavesRoomOnASmallDisplay() {
    let small = DisplayGeometry(
      frame: CGRect(x: 0, y: 0, width: 1024, height: 700),
      visible: CGRect(x: 0, y: 40, width: 1024, height: 636), scale: 1)
    XCTAssertEqual(
      small.companion(minimal: false, files: false, enlarged: true),
      small.visible.insetBy(dx: 24, dy: 24))
  }

  func testEverySideAndRoundCornerOfTheWindowCanBeHeld() {
    let frame = CGRect(x: 100, y: 100, width: 800, height: 600)
    func grip(_ x: CGFloat, _ y: CGFloat) -> WindowGrip? {
      WindowGrip(at: CGPoint(x: x, y: y), of: frame, radius: 24)
    }
    XCTAssertEqual(grip(101, 400), WindowGrip(x: .low, y: nil))
    XCTAssertEqual(grip(899, 400), WindowGrip(x: .high, y: nil))
    XCTAssertEqual(grip(500, 101), WindowGrip(x: nil, y: .low))
    XCTAssertEqual(grip(500, 699), WindowGrip(x: nil, y: .high))
    // On the curve, where the straight sides are 8 pt away.
    XCTAssertEqual(grip(108, 108), WindowGrip(x: .low, y: .low))
    XCTAssertEqual(grip(892, 692), WindowGrip(x: .high, y: .high))
    XCTAssertEqual(grip(108, 692), WindowGrip(x: .low, y: .high))
    XCTAssertEqual(grip(897, 104), WindowGrip(x: .high, y: .low))
    XCTAssertNil(grip(500, 400))
    XCTAssertNil(grip(116, 684), "The red button")
    XCTAssertNil(grip(90, 400))
    XCTAssertNil(WindowGrip(x: nil, y: nil))
  }

  func testAPulledSideStopsAtTheSmallestWindowAndAtTheDisplay() throws {
    let start = retina.companion(minimal: false, files: false)
    let smallest = WindowPlace.smallest(minimal: false, files: false)
    XCTAssertEqual(smallest, CGSize(width: 600, height: 480))
    XCTAssertEqual(WindowPlace.smallest(minimal: true, files: false).width, 560)
    XCTAssertEqual(WindowPlace.smallest(minimal: false, files: true).width, 808)
    let left = try XCTUnwrap(WindowGrip(x: .low, y: nil))
    let corner = try XCTUnwrap(WindowGrip(x: .high, y: .high))
    let narrow = left.pull(start, by: CGVector(dx: 5000, dy: 9), smallest: smallest, on: retina)
    XCTAssertEqual(narrow.size, CGSize(width: 600, height: start.height))
    XCTAssertEqual(narrow.maxX, start.maxX)
    let large = corner.pull(start, by: CGVector(dx: 5000, dy: 5000), smallest: smallest, on: retina)
    XCTAssertEqual(large.origin, start.origin)
    XCTAssertEqual(large.maxX, retina.visible.maxX)
    XCTAssertEqual(large.maxY, retina.visible.maxY)

    var place = WindowPlace()
    place.resize(to: narrow)
    XCTAssertTrue(place.hasOwnSize)
    XCTAssertEqual(place.frame(minimal: false, files: false, on: retina), narrow)
    XCTAssertEqual(place.frame(minimal: true, files: false, on: retina).size, narrow.size)
    XCTAssertEqual(place.frame(minimal: false, files: true, on: retina).width, 808, "The chat keeps its room")
    place.zoom(from: narrow)
    XCTAssertEqual(
      place.frame(minimal: false, files: false, on: retina).size, CGSize(width: 1120, height: 760))
    place.zoom(from: large)
    XCTAssertEqual(place.frame(minimal: false, files: false, on: retina), narrow)
    place.zoom(from: narrow)
    place.resize(to: large)
    XCTAssertFalse(place.isEnlarged)
  }

  func testOnlyThePointerAtTheScreenTopArmsTheWindow() {
    let metrics = DockMetrics(retina, bar: .clear)
    let initial = retina.companion(minimal: false, files: false)
    // Held in the middle of its 44 pt header, away from the camera.
    let start = CGPoint(x: 400, y: initial.maxY - 22)
    let top = retina.frame.maxY
    let bar = retina.visible.maxY
    func sample(_ y: CGFloat, captured: Bool = false) -> MagneticSnapEngine.Sample {
      MagneticSnapEngine.drag(
        initial: initial, start: start, pointer: .init(x: start.x, y: y), velocity: .init(x: 0, y: 3000),
        on: metrics, extent: NotchExtent(avatars: 2), wasCaptured: captured)
    }
    XCTAssertEqual(sample(bar - 22).frame.maxY, bar)
    for y in [bar - 22, bar, (top + bar) / 2, top - 2.5] {
      let motion = sample(y)
      XCTAssertEqual(motion.frame, initial.offsetBy(dx: 0, dy: y - start.y))
      XCTAssertEqual(motion.attraction, 0)
      XCTAssertNil(motion.target)
      XCTAssertNil(motion.placement)
    }
    for y in [top - 2, top - 0.5, top] {
      XCTAssertEqual(sample(y).target?.maxY, bar)
      XCTAssertEqual(sample(y).placement?.edge, .top)
    }
    XCTAssertEqual(sample(top - 6, captured: true).target?.maxY, bar)
    let cancelled = sample(top - 6.5, captured: true)
    XCTAssertNil(cancelled.target)
    XCTAssertNil(cancelled.placement)
    XCTAssertEqual(cancelled.attraction, 0)
  }

  func testTheWindowGoesBackIntoTheTopEdgeWhereThePointerIs() throws {
    let initial = retina.companion(minimal: false, files: false)
    let extent = NotchExtent(avatars: 3, workers: 3, page: .workers)
    let metrics = DockMetrics(retina, bar: .clear)
    func sample(_ x: CGFloat, _ y: CGFloat, velocity: CGFloat = 0) -> MagneticSnapEngine.Sample {
      MagneticSnapEngine.drag(
        initial: initial, start: .init(x: 750, y: 610), pointer: .init(x: x, y: y),
        velocity: .init(x: 0, y: velocity), on: metrics, extent: extent)
    }
    let island = metrics.rest(extent, at: .first(on: retina))
    XCTAssertNil(sample(756, 890).target)
    XCTAssertNil(sample(756, 890).placement)
    XCTAssertNil(sample(756, 890, velocity: 820).target)
    XCTAssertNil(sample(756, 979, velocity: 820).placement)
    XCTAssertEqual(sample(756, 982).target, island)
    XCTAssertEqual(sample(756, 980, velocity: -560).placement?.onHousing, true)
    XCTAssertNil(sample(756, 978, velocity: -560).target)
    // Away from the camera it stands under the pointer, but never in a corner.
    for (x, middle): (CGFloat, CGFloat) in [(5, 108), (210, 210), (1500, 1404)] {
      let drop = sample(x, retina.frame.maxY)
      XCTAssertEqual(drop.target?.midX, middle)
      let place = try XCTUnwrap(drop.placement)
      XCTAssertFalse(place.onHousing)
      XCTAssertEqual(metrics.rest(extent, at: place), drop.target)
    }
    // The other three edges belong to the tiling of macOS.
    XCTAssertNil(sample(2, 400).target)
    XCTAssertNil(sample(1512, 400).target)
    XCTAssertNil(sample(756, 2).target)
  }

  func testSpringTimingAndMenuCorridor() {
    XCTAssertEqual(MagneticSnapEngine.progress(elapsed: -1), 0)
    XCTAssertEqual(MagneticSnapEngine.progress(elapsed: 0.9), 1, accuracy: 0.0001)
    XCTAssertGreaterThan(
      MagneticSnapEngine.progress(elapsed: 0.12, initialVelocity: 8),
      MagneticSnapEngine.progress(elapsed: 0.12))
    let destination = CGRect(x: 306, y: 202, width: 176, height: 132)
    let origin = CGPoint(x: 264, y: 218)
    XCTAssertTrue(
      MagneticSnapEngine.inCorridor(origin: origin, point: .init(x: 294, y: 280), destination: destination))
    XCTAssertFalse(
      MagneticSnapEngine.inCorridor(origin: origin, point: .init(x: 270, y: 295), destination: destination))
    XCTAssertFalse(
      MagneticSnapEngine.inCorridor(origin: origin, point: .init(x: 220, y: 220), destination: destination))
    XCTAssertFalse(
      MagneticSnapEngine.inCorridor(origin: origin, point: .init(x: 330, y: 255), destination: destination))
  }

  func testLastTabRetainsExactlyUntilAnUnrelatedAction() throws {
    let keys: [GroupRetention.Key] = [
      .host("gpu-01"), .worktree(source: "desktop", host: "local", id: "main")
    ]
    for key in keys {
      var groups = GroupRetention()
      XCTAssertFalse(groups.visible(key, count: 0))
      XCTAssertTrue(groups.visible(key, count: 1))
      let closing = groups.sidebarAction()
      groups.didClose(key, remaining: 0, action: closing)
      XCTAssertEqual(groups.retained, key)
      XCTAssertTrue(groups.visible(key, count: 0))
      XCTAssertTrue(groups.visible(key, count: 0))
      groups.sidebarAction()
      XCTAssertNil(groups.retained)
      XCTAssertFalse(groups.visible(key, count: 0))
      groups.didClose(key, remaining: 0, action: closing)
      XCTAssertFalse(groups.visible(key, count: 0))
      let next = groups.sidebarAction()
      groups.didClose(key, remaining: 1, action: next)
      XCTAssertNil(groups.retained)
      XCTAssertEqual(try JSONDecoder().decode(GroupRetention.Key.self, from: JSONEncoder().encode(key)), key)
    }
  }

  func testAPlaceSaysWhichPageListsItsTerminals() {
    let notes = CompanionTarget.place(folder: .init(host: "local", worktree: "folder:n"), on: "mac")
    let far = CompanionTarget.place(folder: .init(host: "ssh:box", worktree: "folder:n"), on: "mac")
    XCTAssertNotEqual(notes, far)
    let pages: [String: CompanionMode] = [
      "mac": .term, "mac|ssh:box": .term, "alias:me@box": .term, notes: .projects, far: .projects,
      CompanionTarget.place(bot: "luna", on: "mac"): .bots
    ]
    for (place, page) in pages {
      let row = CompanionTarget.terminal(host: place, handle: "h")
      XCTAssertEqual(row.page, page, place)
      XCTAssertEqual(row.isInFolder, page != .term, place)
      XCTAssertEqual(CompanionTarget.host(place).page, page, place)
      XCTAssertEqual(row.mode, .term, "it works like any other terminal")
      XCTAssertEqual(row.owner, place.hasPrefix("alias:") ? place : "mac")
    }
  }

  func testDraggingDealsOutOnlyThePlacesOnScreen() {
    var order = SidebarOrder()
    func shown(_ ids: [String]) -> [String] { order.arranged(ids, .projects, id: { $0 }) }
    XCTAssertEqual(shown(["a", "b", "c"]), ["a", "b", "c"])
    order.move("c", onto: "a", among: ["a", "b", "c"], .projects)
    XCTAssertEqual(shown(["a", "b", "c"]), ["c", "a", "b"])
    order.move("c", onto: "a", among: ["c", "a", "b"], .projects)
    XCTAssertEqual(shown(["a", "b", "c"]), ["a", "c", "b"])
    // "c" is on an offline host now. It stays between the two that swap.
    order.move("b", onto: "a", among: ["a", "b"], .projects)
    XCTAssertEqual(shown(["a", "b", "c"]), ["b", "c", "a"])
    XCTAssertEqual(shown(["new", "a", "b"]), ["b", "a", "new"], "a new row goes last")
    order.move("new", onto: "missing", among: ["b", "a", "new"], .projects)
    XCTAssertEqual(order.ids(.projects), ["b", "c", "a"])
    XCTAssertTrue(order.ids(.bots).isEmpty)
  }

  @MainActor
  func testOldPinsBecomeAnOrderOnce() throws {
    let preferences = TestPreferences()
    let tree = GroupRetention.Key.worktree(source: "a", host: "local", id: "main")
    let hosts: [GroupRetention.Key] = [.host("gpu-01"), .host("alias:me@box")]
    preferences.lists["companion.pins"] = try (hosts + [tree, tree]).map {
      String(decoding: try JSONEncoder().encode($0), as: UTF8.self)
    }
    preferences.lists["companion.bots"] = ["a\u{1f}two"]
    let app = CompanionStore(preferences: preferences)
    XCTAssertEqual(app.order.ids(.hosts), ["gpu-01", "alias:me@box"])
    XCTAssertEqual(app.order.ids(.worktrees), ["a\u{1f}local\u{1f}main"])
    XCTAssertEqual(app.order.ids(.bots), ["a\u{1f}two"])
    XCTAssertEqual(app.directAliases.map(\.alias), ["me@box"], "a typed address is still offered")
    XCTAssertEqual(preferences.lists["companion.pins"], [])
    let again = CompanionStore(preferences: preferences)
    XCTAssertEqual(again.order, app.order)
    XCTAssertEqual(again.directAliases, app.directAliases)
  }

  func testReadMarkersNoticeMissedTurnButNotTitleChangesOrFailedWork() {
    var markers = ReadMarkers()
    func observe(_ end: Double) {
      markers.observe(id: "a", running: false, settled: true, updated: end, visible: false, completion: end)
    }
    observe(10)
    XCTAssertFalse(markers.unread("a", at: 10))
    observe(12)
    XCTAssertTrue(markers.unread("a", at: 12))
    markers.open("a", at: 12)
    observe(12)
    XCTAssertFalse(markers.unread("a", at: 12, hostUnseen: true))
    markers.observe(id: "a", running: true, settled: false, updated: 20, visible: false)
    markers.observe(id: "a", running: false, settled: false, updated: 21, visible: false, failed: true)
    markers.observe(id: "a", running: false, settled: true, updated: 22, visible: false)
    XCTAssertFalse(markers.unread("a", at: 22))
  }

  func testReadMarkersOnlyLiftNewlyFinishedHiddenRows() {
    var markers = ReadMarkers()
    func observe(_ running: Bool, _ stamp: Double, visible: Bool = false) {
      markers.observe(id: "bot", running: running, settled: !running, updated: stamp, visible: visible)
    }
    observe(false, 10)
    XCTAssertFalse(markers.unread("bot", at: 10))
    observe(true, 11)
    observe(false, 12)
    XCTAssertTrue(markers.unread("bot", at: 12))
    XCTAssertFalse(markers.unread("other", at: 12))
    markers.open("bot", at: 12)
    XCTAssertFalse(markers.unread("bot", at: 12, hostUnseen: true))
    XCTAssertTrue(markers.unread("bot", at: 13, hostUnseen: true))
    observe(true, 13)
    observe(false, 14, visible: true)
    XCTAssertFalse(markers.unread("bot", at: 14))
    markers.open("bot", at: 9)
    XCTAssertFalse(markers.unread("bot", at: 13, hostUnseen: true))
    XCTAssertEqual(CompanionActivity(status: .attention, unread: true), .needsYou)
    XCTAssertEqual(CompanionActivity(status: .working, unread: true), .working)
    XCTAssertEqual(CompanionActivity(status: .idle, unread: true), .unread)
  }

  func testIndicatorUsesLatestPerWingAndCyclesNeedsAheadOfDone() {
    let key = OrcaWorkspace.Key(host: "local", worktree: "main")
    let bot = CompanionTarget.bot(source: "r", bot: "b", chat: nil)
    let chat = CompanionTarget.bot(source: "r", bot: "b", chat: "ping")
    let agent = CompanionTarget.worktree(source: "r", key: key, tab: .chat("ask"))
    let finished = CompanionTarget.worktree(source: "r", key: key, tab: .chat("done"))
    let tty = CompanionTarget.worktree(source: "r", key: key, tab: .pane("tty"))
    func row(_ target: CompanionTarget, _ activity: CompanionActivity, _ stamp: Double) -> CompanionRow {
      .init(target, title: "Name", icon: .symbol("terminal"), activity: activity, updated: stamp)
    }
    let botGroup = CompanionGroup(header: row(bot, .needsYou, 2), rows: [row(chat, .needsYou, 4)])
    let project = CompanionGroup(
      header: row(.project(source: "r", id: "p"), .idle, 10),
      rows: [
        row(tty, .needsYou, 10), row(agent, .needsYou, 5), row(finished, .unread, 7)
      ])
    let value = IndicatorSnapshot(bots: [botGroup], projects: [project], waiting: [bot: 3])
    XCTAssertEqual(project.rows.first?.activity, .needsYou)
    XCTAssertEqual(row(.terminal(host: "r", handle: "h"), .working, 100).activity, .working)
    let terminalOnly = IndicatorSnapshot(
      bots: [], projects: [.init(header: project.header, rows: [row(tty, .needsYou, 10)])])
    XCTAssertTrue(terminalOnly.isIdle)
    XCTAssertNil(terminalOnly.next(after: nil))
    XCTAssertEqual(terminalOnly.waitingCount, 0)
    // A terminal in the Bot's folder says nothing about the Bot.
    let shell = row(.terminal(host: "r|bot:b", handle: "h"), .needsYou, 100)
    let beside = IndicatorSnapshot(
      bots: [.init(header: row(bot, .idle, 2), rows: [row(chat, .idle, 4), shell])], projects: [])
    XCTAssertTrue(beside.isIdle)
    XCTAssertEqual(beside.bot?.id, chat)
    XCTAssertEqual(beside.waitingCount, 0)
    XCTAssertEqual(value.bot?.id, chat)
    XCTAssertEqual(value.agent?.id, finished)
    XCTAssertEqual(value.waitingCount, 4)
    XCTAssertEqual(value.next(after: nil), chat)
    XCTAssertEqual(value.next(after: chat), agent)
    XCTAssertEqual(value.next(after: agent), chat)
    XCTAssertFalse(value.isIdle)
    let done = IndicatorSnapshot(
      bots: [], projects: [.init(header: project.header, rows: [row(finished, .unread, 7)])])
    XCTAssertEqual(done.next(after: nil), finished)
    XCTAssertEqual(done.next(after: finished), finished)
    XCTAssertTrue(IndicatorSnapshot(bots: [], projects: []).isIdle)
  }
}
