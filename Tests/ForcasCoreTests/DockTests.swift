import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class DockTests: XCTestCase {
  /// An external display: a 24 pt menu bar, nothing else.
  private let plain = DisplayGeometry(
    id: "plain", frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
    visible: CGRect(x: 0, y: 0, width: 1280, height: 776), scale: 2)
  /// A MacBook. Its housing is 184 wide, and macOS 27 reports half a point.
  private let laptop = DisplayGeometry(
    id: "laptop", frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visible: CGRect(x: 0, y: 0, width: 1512, height: 948), scale: 2, safeTop: 33.5,
    leftArea: CGRect(x: 0, y: 948.5, width: 664, height: 33.5),
    rightArea: CGRect(x: 848, y: 948.5, width: 664, height: 33.5))
  private let three = NotchExtent(avatars: 3, workers: 3, page: .workers)

  private func display(_ visible: CGRect) -> DisplayGeometry {
    DisplayGeometry(id: "d", frame: plain.frame, visible: visible, scale: 2)
  }

  // MARK: - Host

  func testEveryEdgeAndMenuBarGetsItsOwnMaterial() throws {
    for state in MenuBarState.allCases {
      let own: DockHost = state != .hidden ? .menuBar : .glass(.top)
      XCTAssertEqual(DockPlacement.first(on: plain).host(on: plain, bar: state), own)
      XCTAssertEqual(DockPlacement.first(on: laptop).host(on: laptop, bar: state), .hardware)
      let beside = DockPlacement(edge: .top, position: 0.2, display: "laptop")
      XCTAssertEqual(beside.host(on: laptop, bar: state), own)
      let gone = DockPlacement(edge: .top, display: "laptop", onHousing: true)
      XCTAssertEqual(gone.host(on: plain, bar: state), own, "No housing to stand on")
      for edge in [DockEdge.left, .right, .bottom] {
        XCTAssertEqual(DockPlacement(edge: edge, display: "").host(on: laptop, bar: state), .glass(edge))
      }
    }
  }

  func testTheMenuBarIsBorrowedOnlyWhenItHasABackground() {
    func state(_ display: DisplayGeometry, _ macOS: Int, shown: Bool = true, solid: Bool = false)
      -> MenuBarState
    {
      MenuBarState(on: display, isShown: shown, macOS: macOS, reducesTransparency: solid)
    }
    XCTAssertEqual(state(plain, 14), .opaque)
    XCTAssertEqual(state(plain, 15), .opaque)
    XCTAssertEqual(state(plain, 26), .clear)
    XCTAssertEqual(state(plain, 27, solid: true), .opaque)
    let hidden = display(plain.frame)
    for macOS in [14, 26, 27] {
      XCTAssertEqual(state(hidden, macOS), .hidden)
      XCTAssertEqual(state(hidden, macOS, solid: true), .hidden)
      // Beside the camera the room stays, so only the system can say it.
      XCTAssertEqual(state(laptop, macOS, shown: false), .hidden)
    }
    XCTAssertEqual(state(plain, 26, shown: false), .clear, "Without a housing the room says it")
  }

  // MARK: - Size

  func testTheHeightOfTheHousingIsRoundedUp() throws {
    let housing = try XCTUnwrap(laptop.notch)
    XCTAssertEqual(housing, CGRect(x: 664, y: 948, width: 184, height: 34))
    XCTAssertEqual(laptop.barHeight, 34)
    XCTAssertNil(plain.notch)
  }

  func testLengthsOfEveryStateOnEveryHost() {
    let menu = DockMetrics(plain, bar: .opaque)
    let island = DockMetrics(laptop, bar: .clear)
    let states: [(NotchExtent, row: CGFloat, column: CGFloat, island: CGFloat)] = [
      (.init(avatars: 1), 40, 40, 256),
      (.init(avatars: 1, workers: 3, page: .workers), 80, 80, 272),
      (three, 104, 104, 312),
      (.init(avatars: 3, workers: 120, page: .workers), 120, 104, 312),
      (.init(avatars: 3, rings: 3, page: .usage), 144, 144, 376),
      (.init(avatars: 3, rings: 4, page: .usage), 160, 160, 376)
    ]
    for (extent, row, column, wide) in states {
      for edge in [DockEdge.top, .bottom] {
        XCTAssertEqual(menu.size(extent, on: .glass(edge)), CGSize(width: row, height: 28))
      }
      for edge in [DockEdge.left, .right] {
        XCTAssertEqual(menu.size(extent, on: .glass(edge)), CGSize(width: 28, height: column))
      }
      XCTAssertEqual(menu.size(extent, on: .menuBar), CGSize(width: row, height: 28))
      XCTAssertEqual(island.size(extent, on: .hardware), CGSize(width: wide, height: 34))
    }
    XCTAssertEqual(NotchExtent.workerLabel(99), "99")
    XCTAssertEqual(NotchExtent.workerLabel(100), "99+")
  }

  // MARK: - At rest

  func testRestingNotchIsFlushWithItsEdge() throws {
    let metrics = DockMetrics(plain, bar: .clear)
    func rest(_ edge: DockEdge, _ position: Double) -> CGRect {
      metrics.rest(three, at: .init(edge: edge, position: position, display: "plain"))
    }
    XCTAssertEqual(rest(.top, 0.5), CGRect(x: 588, y: 748, width: 104, height: 28))
    XCTAssertEqual(rest(.bottom, 0.5), CGRect(x: 588, y: 0, width: 104, height: 28))
    XCTAssertEqual(rest(.left, 0.25), CGRect(x: 0, y: 548, width: 28, height: 104))
    XCTAssertEqual(rest(.right, 0.25), CGRect(x: 1252, y: 548, width: 28, height: 104))
    // The Apple menu, hot corners and window corners stay free.
    XCTAssertEqual(rest(.top, 0).minX, 56)
    XCTAssertEqual(rest(.top, 1).maxX, 1224)
    XCTAssertEqual(rest(.left, 0).maxY, 744)
    XCTAssertEqual(rest(.right, 1).minY, 56)

    let bar = DockMetrics(plain, bar: .opaque).rest(three, at: .first(on: plain))
    XCTAssertEqual(bar, rest(.top, 0.5), "Both menu bar styles dock below the bar")
    let hidden = DockMetrics(display(plain.frame), bar: .hidden)
    XCTAssertEqual(
      hidden.rest(three, at: .init(edge: .top, display: "d")),
      CGRect(x: 588, y: 772, width: 104, height: 28), "Without a menu bar it hugs the edge")
    let island = DockMetrics(laptop, bar: .clear).rest(three, at: .first(on: laptop))
    XCTAssertEqual(island, CGRect(x: 600, y: 948, width: 312, height: 34))
    XCTAssertEqual(island.midX, try XCTUnwrap(laptop.notch).midX)
  }

  func testTheEndWithTheBotsStaysWhileTheOtherEndGrows() {
    let metrics = DockMetrics(plain, bar: .clear)
    let four = NotchExtent(avatars: 3, rings: 4, page: .usage)
    for edge in [DockEdge.top, .bottom, .left, .right] {
      let place = DockPlacement(edge: edge, display: "plain")
      let first = metrics.rest(three, at: place)
      let lead = DockMetrics.lead(of: first, on: edge)
      let next = metrics.rest(four, at: place, lead: lead)
      XCTAssertEqual(DockMetrics.lead(of: next, on: edge), lead)
      XCTAssertEqual(edge.isVertical ? next.height : next.width, 160)
      XCTAssertEqual(metrics.rest(three, at: place, lead: lead), first)
    }
    // At the end of the edge there is no room left, so the whole notch moves back.
    let last = DockPlacement(edge: .top, position: 1, display: "plain")
    let lead = DockMetrics.lead(of: metrics.rest(three, at: last), on: .top)
    XCTAssertEqual(metrics.rest(four, at: last, lead: lead).maxX, 1224)
  }

  func testItKeepsAwayFromTheIslandAndFromTheDock() {
    let island = DockMetrics(laptop, bar: .clear)
    // 92 + 64 around the middle of the camera mean the housing, and 24 more stay empty.
    XCTAssertTrue(island.meansHousing(756 + 156))
    XCTAssertFalse(island.meansHousing(756 + 157))
    let beside = island.rest(three, at: island.placement(.top, middle: 756 + 160))
    XCTAssertEqual(beside.minX, 756 + 180)

    let docks: [(DockEdge, CGRect)] = [
      (.bottom, CGRect(x: 0, y: 70, width: 1280, height: 706)),
      (.left, CGRect(x: 70, y: 0, width: 1210, height: 776)),
      (.right, CGRect(x: 0, y: 0, width: 1210, height: 776))
    ]
    for (edge, visible) in docks {
      let metrics = DockMetrics(display(visible), bar: .clear)
      XCTAssertEqual(metrics.dockEdge, edge)
      XCTAssertFalse(metrics.accepts(edge, at: CGPoint(x: 640, y: 400)))
      XCTAssertTrue(metrics.accepts(edge, at: CGPoint(x: 200, y: 150)))
      // The Dock came later. The notch moves to the nearest place beside it.
      let rect = metrics.rest(three, at: .init(edge: edge, position: 0.4, display: "d"))
      if edge.isVertical { XCTAssertEqual(rect.minY, 624) } else { XCTAssertEqual(rect.maxX, 296) }
    }
    let quiet = DockMetrics(display(CGRect(x: 0, y: 4, width: 1280, height: 772)), bar: .clear)
    XCTAssertNil(quiet.dockEdge, "A hidden Dock can still take a few points")
    XCTAssertTrue(quiet.accepts(.bottom, at: CGPoint(x: 640, y: 0)))
  }

  func testAnEdgeSharedWithAnotherDisplayLetsThePointerThrough() {
    let other = CGRect(x: 1280, y: 400, width: 1000, height: 800)
    let metrics = DockMetrics(plain, bar: .clear, others: [plain.frame, other])
    XCTAssertFalse(metrics.accepts(.right, at: CGPoint(x: 1270, y: 600)))
    XCTAssertTrue(metrics.accepts(.right, at: CGPoint(x: 1270, y: 200)), "The other one starts higher up")
    XCTAssertTrue(metrics.accepts(.left, at: CGPoint(x: 5, y: 600)))
  }

  func testAMenuBarTakesTheNotchAlsoBelowAnotherDisplay() {
    let above = CGRect(x: 0, y: plain.frame.maxY, width: 1280, height: 800)
    let point = CGPoint(x: 640, y: 790)
    XCTAssertGreaterThan(plain.barHeight, 0)
    XCTAssertTrue(DockMetrics(plain, bar: .clear, others: [above]).accepts(.top, at: point))
    let bare = DisplayGeometry(id: "bare", frame: plain.frame, visible: plain.frame, scale: 1)
    XCTAssertFalse(DockMetrics(bare, bar: .hidden, others: [above]).accepts(.top, at: point))
  }

  func testOnlyTheSharedPartOfTheTopEdgeRequiresADwell() throws {
    let upper = DisplayGeometry(
      id: "upper", frame: CGRect(x: 400, y: 800, width: 1280, height: 800),
      visible: CGRect(x: 400, y: 800, width: 1280, height: 776), scale: 1)
    let displays = [plain, upper]
    func sample(
      _ x: CGFloat, _ y: CGFloat, after previous: MagneticSnapEngine.Capture = .free,
      at time: TimeInterval = 0
    ) throws -> MagneticSnapEngine.Sample {
      let point = CGPoint(x: x, y: y)
      let screen = try XCTUnwrap(MagneticSnapEngine.windowScreen(at: point, on: displays))
      let metrics = DockMetrics(screen, bar: .clear, others: displays.map(\.frame))
      return MagneticSnapEngine.drag(
        initial: plain.companion(minimal: false, files: false), start: .init(x: 640, y: 600), pointer: point,
        velocity: .zero, on: metrics, extent: three, previous: previous, at: time)
    }
    XCTAssertEqual(try sample(300, 798).placement?.display, plain.id)
    XCTAssertEqual(try sample(300, 794, after: .exposed).capture, .exposed)
    XCTAssertEqual(try sample(300, 793.5, after: .exposed).capture, .free)
    let waiting = try sample(401, 799, after: .exposed)
    XCTAssertNil(waiting.placement, "Sliding onto the seam cancels the preview")
    XCTAssertEqual(waiting.capture, .waiting(until: 0.25))
    XCTAssertEqual(try sample(300, 798, after: waiting.capture).capture, .exposed)
    XCTAssertEqual(try sample(640, 776, after: waiting.capture, at: 0.249).capture, waiting.capture)
    XCTAssertEqual(try sample(640, 775.5, after: waiting.capture, at: 0.249).capture, .free)
    let held = try sample(640, 800, after: waiting.capture, at: 0.25)
    XCTAssertEqual(held.capture, .shared)
    XCTAssertEqual(held.placement?.display, plain.id)
    XCTAssertEqual(held.target?.maxY, plain.visible.maxY)
    XCTAssertEqual(try sample(640, 770, after: held.capture).capture, .shared)
    XCTAssertEqual(try sample(640, 769.5, after: held.capture).capture, .free)
    for y: CGFloat in [798, 799.5, 800, 801] {
      let crossing = try sample(640, y)
      XCTAssertNil(crossing.target)
      XCTAssertNil(crossing.placement)
      XCTAssertEqual(crossing.attraction, 0)
    }
    XCTAssertEqual(try sample(640, 1598).placement?.display, upper.id)
    XCTAssertEqual(try sample(640, 1594, after: .exposed).capture, .exposed)
    XCTAssertEqual(try sample(640, 1593.5, after: .exposed).capture, .free)
    XCTAssertEqual(try sample(640, 1600).target?.maxY, upper.visible.maxY)
  }

  func testSharedTopUsesTheFullHousingOr28PointsWithoutAMenuBar() throws {
    for lower in [laptop, display(plain.frame)] {
      let above = lower.frame.offsetBy(dx: 0, dy: lower.frame.height)
      let metrics = DockMetrics(lower, bar: .hidden, others: [above])
      let bottom = lower.notch?.minY ?? lower.frame.maxY - 28
      func sample(_ y: CGFloat, after previous: MagneticSnapEngine.Capture = .free, at time: TimeInterval = 0)
        -> MagneticSnapEngine.Sample
      {
        MagneticSnapEngine.drag(
          initial: lower.companion(minimal: false, files: false), start: .zero,
          pointer: .init(x: lower.frame.midX, y: y), velocity: .zero, on: metrics, extent: three,
          previous: previous, at: time)
      }
      XCTAssertEqual(sample(bottom - 0.5).capture, .free)
      let waiting = sample(bottom)
      XCTAssertEqual(waiting.capture, .waiting(until: 0.25))
      let held = sample(bottom, after: waiting.capture, at: 0.25)
      let placement = try XCTUnwrap(held.placement)
      XCTAssertEqual(placement, .first(on: lower))
      XCTAssertEqual(placement.host(on: lower, bar: .hidden), lower.notch == nil ? .glass(.top) : .hardware)
      XCTAssertEqual(held.target?.maxY, lower.frame.maxY)
      XCTAssertEqual(sample(bottom - 6, after: held.capture).capture, .shared)
      XCTAssertEqual(sample(bottom - 6.5, after: held.capture).capture, .free)
    }
  }

  func testPlacesSurviveARestartAndAnUnpluggedDisplay() throws {
    let place = DockPlacement(edge: .right, position: 0.3, display: "desk")
    XCTAssertEqual(DockPlacement(stored: place.stored), place)
    let housing = DockPlacement.first(on: laptop)
    XCTAssertTrue(housing.onHousing)
    XCTAssertEqual(DockPlacement(stored: housing.stored), housing)
    XCTAssertFalse(DockPlacement.first(on: plain).onHousing)
    for broken in [[], ["top"], ["middle", "0.5", "d", "edge"], ["top", "nan", "d", "edge"]] {
      XCTAssertNil(DockPlacement(stored: broken))
    }

    let away = place.resolved(on: [plain, laptop], main: laptop)
    XCTAssertEqual(away.display, laptop)
    XCTAssertEqual(away.placement, DockPlacement(edge: .right, position: 0.3, display: "laptop"))
    let back = housing.resolved(on: [plain], main: plain)
    XCTAssertEqual(back.placement, DockPlacement(edge: .top, position: 0.5, display: "plain"))
    XCTAssertEqual(housing.resolved(on: [plain, laptop], main: plain).display, laptop)
  }

  // MARK: - The small panel

  func testPanelGrowsOutOfTheEdgeOfItsNotch() throws {
    func panel(_ place: DockPlacement, _ display: DisplayGeometry, _ bar: MenuBarState) -> CGRect {
      let metrics = DockMetrics(display, bar: bar)
      return metrics.panel(
        from: metrics.rest(three, at: place), on: place.host(on: display, bar: bar))
    }
    let top = DockPlacement(edge: .top, display: "plain")
    XCTAssertEqual(panel(top, plain, .opaque), CGRect(x: 430, y: 376, width: 420, height: 400))
    XCTAssertEqual(panel(top, plain, .clear), CGRect(x: 430, y: 376, width: 420, height: 400))
    XCTAssertEqual(panel(top, display(plain.frame), .hidden), CGRect(x: 430, y: 400, width: 420, height: 400))
    let left = DockPlacement(edge: .left, position: 0.5, display: "plain")
    XCTAssertEqual(panel(left, plain, .clear), CGRect(x: 0, y: 200, width: 420, height: 400))
    let high = DockPlacement(edge: .right, position: 0, display: "plain")
    XCTAssertEqual(
      panel(high, plain, .clear), CGRect(x: 860, y: 368, width: 420, height: 400), "8 pt below the menu bar")
    let corner = DockPlacement(edge: .bottom, position: 1, display: "plain")
    XCTAssertEqual(panel(corner, plain, .clear), CGRect(x: 852, y: 0, width: 420, height: 400))
    XCTAssertEqual(
      panel(.first(on: laptop), laptop, .clear), CGRect(x: 546, y: 548, width: 420, height: 400))
    // The collapsed notch can sit beside the camera. The panel keeps the same seam as it grows past it.
    let beside = DockPlacement(edge: .top, position: 0.25, display: "laptop")
    XCTAssertEqual(panel(beside, laptop, .clear).maxY, 948)
    XCTAssertEqual(panel(beside, laptop, .hidden), CGRect(x: 168, y: 548, width: 420, height: 400))
    let near = DockPlacement(edge: .top, position: 0.35, display: "laptop")
    XCTAssertEqual(panel(near, laptop, .hidden).maxY, 948)

    let low = DisplayGeometry(
      frame: CGRect(x: 0, y: 0, width: 640, height: 360),
      visible: CGRect(x: 0, y: 0, width: 640, height: 336), scale: 1)
    XCTAssertEqual(panel(.first(on: low), low, .clear).height, 320)
    let wide = DisplayGeometry(
      frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
      visible: CGRect(x: 0, y: 0, width: 1512, height: 948), scale: 2, safeTop: 32,
      leftArea: CGRect(x: 0, y: 950, width: 630, height: 32),
      rightArea: CGRect(x: 882, y: 950, width: 630, height: 32))
    XCTAssertEqual(panel(.first(on: wide), wide, .clear).width, 420, "The panel opens below the camera")
  }
}

// MARK: - Dragging

extension DockTests {
  func testStagesTurnAtTheirThresholds() {
    func next(_ stage: DragStage, _ lift: CGFloat) -> DragStage {
      DockEngine.advance(stage, lifts: [.top: lift, .left: 400])
    }
    let held = DragStage.attached(.top)
    let loose = DragStage.capsule(landing: .top)
    XCTAssertEqual(next(held, 31.5), held)
    XCTAssertEqual(next(held, 32.5), loose)
    XCTAssertEqual(next(loose, 24.5), loose, "It lets go at 32 and takes hold at 24")
    XCTAssertEqual(next(loose, 23.5), held)
    XCTAssertEqual(next(loose, 83.5), loose)
    XCTAssertEqual(next(loose, 84.5), .preview)
    XCTAssertEqual(next(.preview, 76.5), .preview)
    XCTAssertEqual(next(.preview, 75.5), loose)
    // One frame can skip stages.
    XCTAssertEqual(next(held, 200), .preview)
    XCTAssertEqual(next(.preview, 3), held)
    XCTAssertEqual(DockEngine.advance(loose, lifts: [:]), .preview, "No edge takes it")
  }

  func testACornerDoesNotFlickerBetweenItsEdges() {
    let top = DragStage.capsule(landing: .top)
    XCTAssertEqual(DockEngine.advance(top, lifts: [.top: 50, .left: 40]), top)
    XCTAssertEqual(DockEngine.advance(top, lifts: [.top: 57, .left: 40]), .capsule(landing: .left))
    XCTAssertEqual(
      DockEngine.advance(.capsule(landing: .left), lifts: [.top: 30, .left: 40]), .capsule(landing: .left))
  }

  private struct Press {
    let drag: DockDrag
    let start: CGPoint
  }

  /// Pressed in the middle of the resting notch.
  private func press(_ edge: DockEdge, _ metrics: DockMetrics, position: Double = 0.5) -> Press {
    let place = DockPlacement(edge: edge, position: position, display: metrics.display.id)
    let rect = metrics.rest(three, at: place)
    let point = CGPoint(x: rect.midX, y: rect.midY)
    return Press(
      drag: DockDrag(rect, at: place, extent: three, on: metrics, pressed: point), start: point)
  }

  func testPullingFromEveryEdgeStretchesLetsGoAndOpensTheWindow() throws {
    let metrics = DockMetrics(plain, bar: .clear)
    let ways: [(DockEdge, CGVector)] = [
      (.top, .init(dx: 0, dy: -1)), (.bottom, .init(dx: 0, dy: 1)), (.left, .init(dx: 1, dy: 0)),
      (.right, .init(dx: -1, dy: 0))
    ]
    for (edge, way) in ways {
      let press = self.press(edge, metrics)
      var drag = press.drag
      let start = press.start
      func pull(_ lift: CGFloat) -> DockDrag.Sample {
        drag.move(to: CGPoint(x: start.x + way.dx * lift, y: start.y + way.dy * lift), on: metrics)
      }
      let held = pull(16)
      XCTAssertEqual(held.stage, .attached(edge))
      XCTAssertEqual(held.host, edge == .top ? .menuBar : .glass(edge))
      XCTAssertEqual(edge.isVertical ? held.frame.width : held.frame.height, 33, "28 + 20 × ¼")
      XCTAssertEqual(edge.isVertical ? held.frame.height : held.frame.width, 106)
      XCTAssertNil(held.landing)

      let loose = pull(40)
      XCTAssertEqual(loose.stage, .capsule(landing: edge))
      XCTAssertEqual(loose.frame.size, CGSize(width: 112, height: 36))
      let landing = try XCTUnwrap(loose.landing)
      XCTAssertEqual(landing, metrics.rest(three, at: .init(edge: edge, display: "plain")))
      guard case .dock(let place) = loose.release else { return XCTFail("It lands on \(edge)") }
      XCTAssertEqual(metrics.rest(three, at: place), landing, "Letting go does what is drawn")

      XCTAssertEqual(pull(80).frame.size, CGSize(width: 144, height: 48))
      let preview = pull(90)
      XCTAssertEqual(preview.stage, .preview)
      XCTAssertEqual(preview.frame.size, CGSize(width: 336, height: 156))
      XCTAssertNil(preview.landing)
      XCTAssertEqual(preview.release, .openWindow)
      XCTAssertEqual(pull(78).release, .openWindow)
      XCTAssertEqual(pull(70).stage, .capsule(landing: edge))
      XCTAssertEqual(pull(10).stage, .attached(edge))
    }
  }

  func testAlongTheEdgeItSlidesWithThePointer() {
    let metrics = DockMetrics(plain, bar: .opaque)
    let press = self.press(.top, metrics)
    var drag = press.drag
    let start = press.start
    let moved = drag.move(to: CGPoint(x: start.x + 200, y: start.y - 6), on: metrics)
    XCTAssertEqual(moved.stage, .attached(.top))
    XCTAssertEqual(moved.host, .menuBar)
    XCTAssertEqual(moved.frame.midX, start.x + 200, accuracy: 0.5)
    let far = drag.move(to: CGPoint(x: 1275, y: start.y), on: metrics)
    XCTAssertEqual(far.frame.midX, 1172, accuracy: 0.5)
    XCTAssertEqual(far.release, .dock(metrics.placement(.top, middle: 1172)))
  }

  func testNearTheCameraItBecomesTheIslandAndHoldsStill() {
    let metrics = DockMetrics(laptop, bar: .clear)
    let press = self.press(.top, metrics, position: 0.2)
    var drag = press.drag
    let start = press.start
    let near = drag.move(to: CGPoint(x: 756 + 150, y: start.y), on: metrics)
    XCTAssertEqual(near.host, .hardware)
    XCTAssertEqual(near.frame.midX, 756)
    XCTAssertEqual(near.release, .dock(.first(on: laptop)))
    let nearer = drag.move(to: CGPoint(x: 756 - 100, y: start.y), on: metrics)
    XCTAssertEqual(nearer.frame, near.frame)
    let beside = drag.move(to: CGPoint(x: 756 - 170, y: start.y), on: metrics)
    XCTAssertEqual(beside.host, .menuBar)
    XCTAssertEqual(beside.frame.maxX, 756 - 180, accuracy: 0.5)
  }

  func testAnEdgeDrawsTheCapsuleButNotBackToTheOneItLeft() {
    XCTAssertEqual(DockEngine.pull(64), 0)
    XCTAssertEqual(DockEngine.pull(24), 8.4, accuracy: 0.001)
    let metrics = DockMetrics(plain, bar: .clear)
    let press = self.press(.bottom, metrics)
    var drag = press.drag
    let start = press.start
    func middle(_ lift: CGFloat) -> CGFloat {
      drag.move(to: CGPoint(x: start.x, y: start.y + lift), on: metrics).frame.midY - start.y
    }
    XCTAssertEqual(middle(40), 40, accuracy: 0.5)
    XCTAssertEqual(middle(70), 70, accuracy: 0.5)
    XCTAssertLessThan(middle(40), 36, "It was away, so the edge draws it again")
    // The left edge was never touched. The capsule keeps 8 pt from the side of the display.
    let left = drag.move(to: CGPoint(x: 14 + 40, y: 400), on: metrics)
    XCTAssertEqual(left.stage, .capsule(landing: .left))
    XCTAssertEqual(left.frame.minX, 8)
    let placed = drag.move(to: CGPoint(x: 14 + 20, y: 400), on: metrics)
    XCTAssertEqual(placed.host, .glass(.left))
    XCTAssertGreaterThan(placed.frame.height, placed.frame.width, "A row turns into a column")
  }

  func testALongNotchHeldAtItsEndStaysUnderThePointer() {
    let metrics = DockMetrics(plain, bar: .clear)
    let place = DockPlacement(edge: .left, display: "plain")
    let rect = metrics.rest(three, at: place)
    let pressed = CGPoint(x: 14, y: rect.maxY - 4)
    var drag = DockDrag(rect, at: place, extent: three, on: metrics, pressed: pressed)
    let pointer = CGPoint(x: 74, y: pressed.y)
    XCTAssertTrue(drag.move(to: pointer, on: metrics).frame.contains(pointer))
  }

  func testCrossingToAnotherDisplayAndReduceMotion() {
    let desk = DisplayGeometry(
      id: "desk", frame: CGRect(x: 1280, y: 0, width: 1000, height: 800),
      visible: CGRect(x: 1280, y: 0, width: 1000, height: 776), scale: 1)
    let home = DockMetrics(plain, bar: .clear, others: [desk.frame])
    let next = DockMetrics(desk, bar: .clear, others: [plain.frame])
    let press = self.press(.top, home)
    var drag = press.drag
    let start = press.start
    _ = drag.move(to: CGPoint(x: 1200, y: start.y), on: home)
    let there = drag.move(to: CGPoint(x: 1400, y: start.y), on: next)
    XCTAssertEqual(there.stage, .attached(.top))
    guard case .dock(let place) = there.release else { return XCTFail("It lands on the other display") }
    XCTAssertEqual(place.display, "desk")
    XCTAssertEqual(drag.move(to: CGPoint(x: 1290, y: 400), on: next).stage, .preview, "They meet here")

    var still = press.drag
    let calm = still.move(to: CGPoint(x: start.x, y: start.y - 20), on: home, isReduced: true)
    XCTAssertEqual(calm.frame.size, CGSize(width: 104, height: 28), "It follows, but nothing stretches")
  }
}

// MARK: - What the panel opens

@MainActor
final class SmallPanelTests: XCTestCase {
  private func chat(_ bot: String, _ id: String?, _ activity: CompanionActivity, _ stamp: Double)
    -> CompanionRow
  {
    .init(
      .bot(source: "r", bot: bot, chat: id), title: id ?? bot, icon: .asset("claude"), activity: activity,
      updated: stamp, agent: "claude")
  }

  private func work(_ id: String, _ activity: CompanionActivity, _ stamp: Double) -> CompanionRow {
    let key = OrcaWorkspace.Key(host: "local", worktree: "main")
    return .init(
      .worktree(source: "r", key: key, tab: .chat(id)), title: id, icon: .asset("codex"),
      activity: activity, updated: stamp)
  }

  private func bot(
    _ name: String, _ activity: CompanionActivity, _ stamp: Double, _ rows: [CompanionRow] = []
  ) -> CompanionGroup {
    .init(
      header: chat(name, nil, activity, stamp), main: chat(name, name + "-main", .idle, stamp),
      rows: rows)
  }

  private func project(_ name: String, _ rows: [CompanionRow]) -> CompanionGroup {
    .init(
      header: .init(.project(source: "r", id: name), title: name, icon: .project(icon: nil, color: nil)),
      rows: rows)
  }

  func testPanelKeepsTheSelectedChatEvenWhenAnotherChatIsWaiting() {
    let selected = chat("reed", "r1", .idle, 1)
    let snapshot = CompanionSnapshot(
      bots: [bot("reed", .idle, 3, [selected])],
      projects: [project("site", [work("s", .needsYou, 5)])])
    let store = CompanionStore(
      preferences: TestPreferences(), preview: snapshot, mode: .bots, selected: selected.id)
    XCTAssertEqual(store.panelTarget, selected.id)
    XCTAssertNil(CompanionStore(preferences: TestPreferences(), preview: .init()).panelTarget)
  }

  func testOnlyANewReplyWhileFoldedOverridesTheRememberedPage() {
    let selected = work("review", .idle, 1)
    let reply = chat("reed", "r1", .unread, 2)
    let group = bot("reed", .unread, 2, [reply])
    let snapshot = CompanionSnapshot(bots: [group], projects: [project("site", [selected])])
    let store = CompanionStore(
      preferences: TestPreferences(), preview: snapshot, mode: .projects, selected: selected.id)
    func signals(_ stamp: Double) -> [StickyDockMemory.BotGroupSignal] {
      [
        .init(
          bot: group.id, mainChat: group.main?.id, needsYouCount: 0,
          chats: [.init(bot: group.id, chat: reply.id, activity: .unread, updated: stamp)])
      ]
    }
    store.stickyMemory.enterNotch(currentPage: selected.id, bots: signals(2), connectedSources: ["r"])
    XCTAssertFalse(store.stickyMemory.observe(bots: signals(2), connectedSources: ["r"]))
    XCTAssertEqual(store.panelTarget, selected.id)
    XCTAssertTrue(store.stickyMemory.observe(bots: signals(3), connectedSources: ["r"]))
    XCTAssertEqual(store.panelTarget, reply.id)
    store.stickyMemory.leaveNotch(currentPage: selected.id)
    XCTAssertEqual(store.panelTarget, selected.id)
  }

  func testTheTitleNamesTheChatAndNeverTheBot() {
    let group = bot("Reed", .idle, 3, [chat("Reed", "Plan the release", .idle, 1)])
    let snapshot = CompanionSnapshot(
      bots: [group], projects: [project("Site", [work("Fix login", .idle, 1)])])
    func title(_ target: CompanionTarget?) -> String {
      let store = CompanionStore(
        preferences: TestPreferences(), preview: snapshot, mode: target?.mode ?? .bots, selected: target)
      return store.panelTitle
    }
    XCTAssertEqual(title(group.main?.id), "Main Chat")
    XCTAssertEqual(title(group.id), "Main Chat")
    XCTAssertEqual(title(group.rows[0].id), "Plan the release")
    XCTAssertEqual(title(work("Fix login", .idle, 1).id), "Fix login")
    XCTAssertEqual(title(.project(source: "r", id: "Site")), "Projects")
    XCTAssertEqual(title(nil), "Bots")
  }

  func testADraftAndTheNotchsPlaceAreKept() {
    let draft = ChatDraft()
    XCTAssertFalse(draft.isStarted)
    draft.text = "  \n"
    XCTAssertFalse(draft.isStarted)
    draft.text = "Ship it"
    XCTAssertTrue(draft.isStarted)

    let preferences = TestPreferences()
    let store = CompanionStore(preferences: preferences)
    XCTAssertNil(store.notchPlace)
    let place = DockPlacement(edge: .left, position: 0.7, display: "desk")
    store.keepNotch(at: place)
    XCTAssertEqual(CompanionStore(preferences: preferences).notchPlace, place)
  }
}
