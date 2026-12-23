import AppKit
import OrcaProtocol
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
  func testAHostWithWindowsGetsThePageInsteadOfThePopup() {
    let presenter = VisualPresenter()
    var opened: [String] = []
    var callbacks = ChatCallbacks()
    callbacks.openPreview = { opened = [$0, $1] }
    callbacks.visualEscape = { _ in XCTFail("The chat has nothing to close") }
    let target = VisualTarget(id: UUID(), file: "plot.html", title: "Plot", callbacks: callbacks)
    presenter.preview(target)
    presenter.open(target)
    XCTAssertEqual(opened, ["plot.html", "Plot"])
    XCTAssertNil(presenter.popup)
    XCTAssertNil(presenter.hover)
  }

  @MainActor
  func testOnlyPagesAndDiagramsHaveHTML() throws {
    XCTAssertEqual(PreviewContent.page("<p>").html(isDark: true), "<p>")
    let source = "flowchart LR\nA --> B"
    let diagram = try XCTUnwrap(PreviewContent.diagram(source).html(isDark: false))
    XCTAssertTrue(diagram.contains("A --&gt; B"))
    XCTAssertTrue(diagram.contains("max-height:none"))
    XCTAssertFalse(ChatDocumentHTML.diagram(source, dark: false).contains("max-height:none"))
    XCTAssertNil(PreviewContent.markdown("# A").html(isDark: false))
    XCTAssertNil(PreviewContent.pictures([], 0).html(isDark: false))
  }

  @MainActor
  func testDocumentReadIsDeferredLocalAndSizeLimited() async {
    var requests: [String] = []
    var callbacks = ChatCallbacks()
    callbacks.readVisual = { file in
      requests.append(file)
      return String(repeating: "a", count: OrcaVisualImages.longestPage + 1)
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
  func testEscapeReturnsKeyboardToTheSameTrigger() async throws {
    _ = NSApplication.shared
    let presenter = VisualPresenter()
    let callbacks = ChatCallbacks()
    let rect = NSRect(x: 0, y: 0, width: 624, height: 588)
    var id: UUID?
    let content = ChatVisual(file: "plot.html", title: "Plot", callbacks: callbacks)
      .padding(16).frame(width: rect.width, height: rect.height)
      .modifier(VisualOverlays(presenter: presenter))
      .environment(\.glassTier, .solid)
      .overlayPreferenceValue(VisualAnchors.self) { anchors in
        Color.clear.onChange(of: anchors.keys.first, initial: true) { _, next in id = next }
          .allowsHitTesting(false)
      }
    let host = NSHostingView(rootView: content)
    let window = NSWindow(contentRect: rect, styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = rect
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(60))
    let trigger = try XCTUnwrap(id)
    presenter.open(VisualTarget(id: trigger, file: "plot.html", title: "Plot", callbacks: callbacks))
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(presenter.popup?.id, trigger)
    for (key, code) in [("\u{1B}", 53), ("\r", 36)] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
          characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: UInt16(code)))
      window.sendEvent(event)
      try await Task.sleep(for: .milliseconds(90))
      XCTAssertEqual(presenter.popup?.id, code == 53 ? nil : trigger)
      XCTAssertNil(presenter.hover)
    }
    XCTAssertFalse(window.isVisible)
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
