import Foundation
import XCTest

@testable import ForcasCore

final class PanelResizeTests: XCTestCase {
  private let display = DisplayGeometry(
    id: "desk", frame: CGRect(x: -1440, y: -300, width: 1440, height: 960),
    visible: CGRect(x: -1440, y: -240, width: 1440, height: 876), scale: 2)
  private let extent = NotchExtent(avatars: 2)

  func testEveryHostKeepsItsSeamAndCenterWhileTheFreeCornerFollowsThePointer() throws {
    let laptop = DisplayGeometry(
      frame: .init(x: 0, y: 0, width: 1512, height: 982),
      visible: .init(x: 0, y: 0, width: 1512, height: 948), scale: 2, safeTop: 34,
      leftArea: .init(x: 0, y: 948, width: 664, height: 34),
      rightArea: .init(x: 848, y: 948, width: 664, height: 34))
    for host in [DockHost.hardware, .menuBar, .glass(.top), .glass(.bottom), .glass(.left), .glass(.right)] {
      let screen = host == .hardware || host == .glass(.top) ? laptop : display
      let metrics = DockMetrics(screen, bar: host == .glass(.top) ? .hidden : .clear)
      let placement = DockPlacement(edge: host.edge, display: screen.id, onHousing: host == .hardware)
      let anchor = metrics.rest(extent, at: placement)
      let initial = metrics.panel(from: anchor, on: host)
      XCTAssertTrue(screen.visible.contains(initial))
      let left = host.edge == .right
      let bottom = host.edge == .top
      let point = CGPoint(
        x: left ? initial.minX + 8 : initial.maxX - 8, y: bottom ? initial.minY + 8 : initial.maxY - 8)
      let grip = try XCTUnwrap(WindowGrip(at: point, of: initial, radius: 24, attachedTo: host.edge))
      let larger = metrics.resizedPanel(
        initial, from: anchor, on: host, grip: grip, by: .init(dx: left ? -44 : 44, dy: bottom ? -23 : 23))
      XCTAssertEqual(larger.width, initial.width + (host.edge.isVertical ? 44 : 88))
      XCTAssertEqual(larger.height, initial.height + (host.edge.isVertical ? 46 : 23))
      if host.edge.isVertical {
        XCTAssertEqual(larger.midY, anchor.midY)
        XCTAssertEqual(left ? larger.maxX : larger.minX, left ? initial.maxX : initial.minX)
      } else {
        XCTAssertEqual(larger.midX, anchor.midX)
        XCTAssertEqual(bottom ? larger.maxY : larger.minY, bottom ? initial.maxY : initial.minY)
      }
      XCTAssertEqual(metrics.panel(from: anchor, on: host, preferred: larger.size), larger)
    }
  }

  func testOnlyExposedEdgesAndCornersHaveGrips() {
    let frame = CGRect(x: 0, y: 0, width: 420, height: 400)
    func grip(_ x: CGFloat, _ y: CGFloat, _ edge: DockEdge) -> WindowGrip? {
      WindowGrip(at: CGPoint(x: x, y: y), of: frame, radius: 24, attachedTo: edge)
    }
    XCTAssertNil(grip(200, 399, .top))
    XCTAssertNil(grip(200, 1, .bottom))
    XCTAssertNil(grip(1, 200, .left))
    XCTAssertNil(grip(419, 200, .right))
    XCTAssertNil(grip(210, 200, .top))
    XCTAssertEqual(grip(1, 399, .top), WindowGrip(x: .low, y: nil))
    XCTAssertEqual(grip(1, 399, .left), WindowGrip(x: nil, y: .high))
    XCTAssertEqual(grip(412, 8, .left), WindowGrip(x: .high, y: .low))
    XCTAssertEqual(grip(200, 2, .top), WindowGrip(x: nil, y: .low))
  }

  func testDragAcrossCenteringLimitKeepsTrackingAndClampsToVisibleFrame() throws {
    let metrics = DockMetrics(display, bar: .clear)
    let anchor = metrics.rest(extent, at: metrics.placement(.top, middle: display.visible.minX + 258))
    let initial = metrics.panel(from: anchor, on: .menuBar)
    let corner = try XCTUnwrap(WindowGrip(x: .high, y: .low))
    func drag(_ x: CGFloat, _ y: CGFloat) -> CGRect {
      metrics.resizedPanel(initial, from: anchor, on: .menuBar, grip: corner, by: .init(dx: x, dy: y))
    }
    let clamped = drag(100, 0)
    XCTAssertEqual(clamped.minX, display.visible.minX + DockMetrics.shoulder)
    XCTAssertEqual(clamped.maxX, initial.maxX + 100)
    XCTAssertEqual(clamped.height, initial.height)
    XCTAssertEqual(drag(0, 0), initial)
    XCTAssertEqual(drag(-2000, 2000).size, DockMetrics.panelMinimum)
    let full = drag(2000, -2000)
    XCTAssertEqual(full.size, display.visible.insetBy(dx: 8, dy: 8).size)
    XCTAssertTrue(display.visible.contains(full.insetBy(dx: -DockMetrics.shoulder, dy: 0)))
    XCTAssertEqual(full.maxY, display.visible.maxY)
    XCTAssertEqual(drag(3.13, -1.29).maxX, initial.maxX + 3)
    XCTAssertEqual(drag(3.13, -1.29).height, initial.height + 1.5)
  }

  func testDockAndSmallScreensConstrainTheWholeFootprint() {
    for visible in [
      CGRect(x: -1360, y: -300, width: 1360, height: 936), display.visible,
      CGRect(x: -1440, y: -300, width: 300, height: 260)
    ] {
      let screen = DisplayGeometry(frame: display.frame, visible: visible, scale: 1)
      let metrics = DockMetrics(screen, bar: .clear)
      for edge in DockEdge.allCases {
        let place = DockPlacement(edge: edge, position: 1, display: screen.id)
        let panel = metrics.panel(
          from: metrics.rest(extent, at: place), on: place.host(on: screen, bar: .clear),
          preferred: .init(width: 5000, height: 5000))
        let footprint = panel.insetBy(dx: edge.isVertical ? 0 : -8, dy: edge.isVertical ? -8 : 0)
        XCTAssertTrue(visible.contains(footprint))
        XCTAssertEqual(panel.size, visible.insetBy(dx: 8, dy: 8).size)
      }
    }
  }

  @MainActor
  func testOnlyChangedDimensionsAreSavedAndBadPreferencesFallBack() {
    let preferences = TestPreferences()
    let store = CompanionStore(preferences: preferences, preview: .init())
    let large = CGSize(width: 830.5, height: 690)
    store.keepPanelSize(from: store.panelSize, to: large)
    let constrained = CGSize(width: 600, height: 500)
    store.keepPanelSize(from: constrained, to: .init(width: 540, height: 500))
    let reopened = CompanionStore(preferences: preferences, preview: .init())
    XCTAssertEqual(reopened.panelSize, CGSize(width: 540, height: 690))
    for invalid in [["400"], ["nan", "440"], ["600", "inf"], ["0", "420"]] {
      preferences.lists["notch.panelSize"] = invalid
      XCTAssertEqual(
        CompanionStore(preferences: preferences, preview: .init()).panelSize, DockMetrics.panelSize)
    }
  }
}
