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

  func testTopEdgeCameraClearanceAndStickyFootprint() throws {
    let camera = try XCTUnwrap(retina.notch)
    for display in [retina, monitor] {
      let frames = [
        display.indicator(idle: true, quota: false),
        display.indicator(idle: false, quota: false),
        display.indicator(idle: false, quota: false, needsYou: true),
        display.indicator(idle: false, quota: false, unread: 99),
        display.indicator(idle: false, quota: false, unread: 100),
        display.indicator(idle: false, quota: true)
      ]
      XCTAssertEqual(frames.map(\.width), [72, 104, 120, 112, 128, 144])
      XCTAssertEqual(frames.map(\.height), [24, 28, 28, 28, 28, 28])
      for frame in frames {
        XCTAssertEqual(frame.maxY, display.frame.maxY)
        XCTAssertFalse(frame.intersects(camera))
        if display.notch == nil { XCTAssertEqual(frame.midX, display.frame.midX) }
        let chat = display.stickyChat(below: frame)
        XCTAssertEqual(chat.size, CGSize(width: 384, height: 336))
        XCTAssertFalse(chat.intersects(camera))
        XCTAssertEqual(frame.minY - chat.maxY, display.notch != nil && frame.height == 24 ? 8 : 4)
        XCTAssertEqual(frame.midX, chat.midX)
      }
    }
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

  func testCaptureRespondsToVelocityAndMenuBarOffset() {
    let initial = retina.companion(minimal: false, files: false)
    func sample(_ x: CGFloat, _ y: CGFloat, velocity: CGFloat = 0) -> MagneticSnapEngine.Sample {
      MagneticSnapEngine.drag(
        initial: initial, start: .init(x: 750, y: 610), pointer: .init(x: x, y: y),
        velocity: .init(x: 0, y: velocity), screen: retina, docked: false, idle: false, quota: false)
    }
    XCTAssertNil(sample(756, 890).target)
    XCTAssertEqual(sample(756, 890, velocity: 820).target, retina.indicator(idle: false, quota: false))
    XCTAssertGreaterThan(sample(756, 976).attraction, sample(756, 918).attraction)
    XCTAssertNil(sample(756, 978, velocity: -560).target)
    for x in [5, 210, 1500] {
      XCTAssertEqual(sample(CGFloat(x), 970).target, retina.indicator(idle: false, quota: false))
    }
  }

  func testDampedDetachmentMovesFreelyAfterThreshold() {
    let initial = retina.indicator(idle: false, quota: true)
    let start = CGPoint(x: initial.midX, y: initial.midY)
    func sample(_ distance: CGFloat) -> MagneticSnapEngine.Sample {
      MagneticSnapEngine.drag(
        initial: initial, start: start, pointer: CGPoint(x: start.x, y: start.y - distance),
        velocity: .zero, screen: retina, docked: true, idle: false, quota: true)
    }
    let held = sample(20)
    XCTAssertEqual(held.target, initial)
    XCTAssertFalse(held.detached)
    XCTAssertLessThan(initial.minY - held.frame.minY, 10)
    XCTAssertGreaterThan(initial.minY - held.frame.minY, 0)
    let detached = sample(120)
    XCTAssertTrue(detached.detached)
    XCTAssertNil(detached.target)
    XCTAssertEqual(detached.frame.width, 144)
    XCTAssertEqual(detached.frame.midY, start.y - 120)
    XCTAssertEqual(detached.attraction, 0)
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
      groups.toggle(key, count: 1)
      groups.didClose(key, remaining: 0, action: groups.generation)
      XCTAssertNil(groups.retained)
      groups.sidebarAction()
      XCTAssertTrue(groups.visible(key, count: 0))
      groups.toggle(key, count: 0)
      XCTAssertEqual(groups.retained, key)
      groups.sidebarAction()
      XCTAssertFalse(groups.visible(key, count: 0))
      XCTAssertEqual(try JSONDecoder().decode(GroupRetention.Key.self, from: JSONEncoder().encode(key)), key)
    }
  }

  func testPinOrderingKeepsStableGroupsAndDistinctRuntimes() {
    let a = GroupRetention.Key.worktree(source: "a", host: "local", id: "main")
    let b = GroupRetention.Key.worktree(source: "b", host: "local", id: "main")
    let c = GroupRetention.Key.host("gpu-01")
    let d = GroupRetention.Key.host("local")
    var pins = GroupRetention(pinned: [b, b])
    XCTAssertEqual(pins.pinned, [b])
    XCTAssertFalse(pins.visible(a, count: 0))
    pins.toggle(c, count: 0)
    XCTAssertEqual(pins.ordered([d, a, b, c], key: { $0 }), [c, b, d, a])
    pins.toggle(c, count: 1)
    XCTAssertEqual(pins.ordered([d, a, b, c], key: { $0 }), [b, d, a, c])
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
