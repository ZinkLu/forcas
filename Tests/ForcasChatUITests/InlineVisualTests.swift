import AppKit
import SwiftUI
import XCTest

@testable import ForcasChatUI

final class InlineVisualTests: XCTestCase {
  func testHoverFitsAboveOrBelowTheSingleLineTrigger() {
    XCTAssertEqual(VisualGeometry.trigger, 32)
    XCTAssertEqual(VisualGeometry.hover, CGSize(width: 320, height: 220))
    XCTAssertEqual(VisualGeometry.popup, CGSize(width: 560, height: 420))
    let size = CGSize(width: 624, height: 588)
    let top = CGRect(x: 16, y: 4, width: 592, height: 32)
    XCTAssertEqual(VisualGeometry.position(for: top, in: size), CGPoint(x: 448, y: 154))
    let bottom = top.offsetBy(dx: 0, dy: 460)
    XCTAssertEqual(VisualGeometry.position(for: bottom, in: size), CGPoint(x: 448, y: 346))
  }

  @MainActor
  func testRepeatedFilesAndEscapeHaveOneOwner() {
    let presenter = VisualPresenter()
    var callback: (@MainActor () -> Bool)?
    var callbacks = ChatCallbacks()
    callbacks.visualEscape = { callback = $0 }
    let one = VisualTarget(id: UUID(), file: "plot.html", title: "First", callbacks: callbacks)
    let two = VisualTarget(id: UUID(), file: "plot.html", title: "Second", callbacks: callbacks)
    presenter.preview(one)
    presenter.preview(two)
    presenter.leave(one.id)
    XCTAssertEqual(presenter.hover?.id, two.id)
    presenter.open(two)
    presenter.preview(one)
    presenter.open(one)
    XCTAssertNil(presenter.hover)
    XCTAssertEqual(presenter.popup?.id, two.id)
    XCTAssertEqual(callback?(), true)
    XCTAssertNil(callback)
    XCTAssertNil(presenter.popup)
    XCTAssertNil(presenter.hover)
  }

  @MainActor
  func testDocumentReadIsDeferredLocalAndSizeLimited() async {
    var requests: [String] = []
    var callbacks = ChatCallbacks()
    callbacks.readVisual = { file in
      requests.append(file)
      return String(repeating: "a", count: 524_289)
    }
    let invalid = VisualTarget(id: UUID(), file: "../a.html", title: "Plot", callbacks: callbacks)
    let bad = await invalid.load()
    XCTAssertNil(bad)
    let valid = VisualTarget(id: UUID(), file: "a.html", title: "Plot", callbacks: callbacks)
    XCTAssertTrue(requests.isEmpty)
    let large = await valid.load()
    XCTAssertEqual(requests, ["a.html"])
    XCTAssertNil(large)
  }

  @MainActor
  func testPopupRestoresScrollAndCancelsQueuedAutoFollow() {
    _ = NSApplication.shared
    let reader = TranscriptReader()
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 580, height: 360))
    scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 1_200))
    reader.scroll = scroll
    let start = CGPoint(x: 0, y: 216)
    scroll.contentView.scroll(to: start)
    reader.presentingVisual(true)
    reader.scheduleSnap { XCTFail("Popup must keep the original reading position") }
    reader.applySnap()
    scroll.contentView.scroll(to: .zero)
    reader.presentingVisual(false)
    XCTAssertEqual(scroll.contentView.bounds.origin, start)
  }
}
