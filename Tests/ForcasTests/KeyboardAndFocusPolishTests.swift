import AppKit
import ForcasChatUI
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

final class KeyboardAndFocusPolishTests: XCTestCase {
  @MainActor
  func testComposerFocusRequestsYieldToPresentationsAndTerminals() async throws {
    let ui = try await RenderExamples.window(.bots)
    XCTAssertNil(ui.composerFocus)
    ui.requestComposerFocus()
    let first = try XCTUnwrap(ui.composerFocus)
    ui.requestComposerFocus()
    let second = try XCTUnwrap(ui.composerFocus)
    XCTAssertGreaterThan(second.id, first.id)
    // A composer that handled an older request can't clear a newer one.
    ui.composerFocusHandled(first)
    XCTAssertEqual(ui.composerFocus, second)
    ui.composerFocusHandled(second)
    XCTAssertNil(ui.composerFocus)
    // A popover or sheet cancels the request and refuses new ones while it's open.
    ui.requestComposerFocus()
    ui.show(.quickJump)
    XCTAssertNil(ui.composerFocus)
    ui.requestComposerFocus()
    XCTAssertNil(ui.composerFocus)
    ui.show(nil)
    ui.hover.enter(
      RenderExamples.project, anchor: .init(x: 8, y: 161, width: 40, height: 40), immediate: true)
    XCTAssertNotNil(ui.hover.group)
    ui.requestComposerFocus()
    XCTAssertNil(ui.composerFocus)
    ui.hover.clear()
    // A terminal has no composer, so it never gets a request.
    ui.store.selection = RenderExamples.terminal
    ui.requestComposerFocus()
    XCTAssertNil(ui.composerFocus)
    ui.store.selection = RenderExamples.chat
    ui.requestComposerFocus()
    XCTAssertNotNil(ui.composerFocus)
    ui.cancelComposerFocus()
    XCTAssertNil(ui.composerFocus)
  }

  @MainActor
  func testChoosingAChatAsksForTheKeyboardAfterItOpens() async throws {
    let ui = try await RenderExamples.window(.bots)
    ui.requestComposerFocus()
    ui.select(RenderExamples.chat)
    // The previous chat's composer can't take the keyboard on the way out.
    XCTAssertNil(ui.composerFocus)
    try await settle { ui.composerFocus != nil }
    XCTAssertNotNil(ui.composerFocus)
    // A click or Tab while the chat opens leaves the keyboard where the user put it.
    ui.select(RenderExamples.chat)
    ui.cancelComposerFocus()
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertNil(ui.composerFocus)
    // Opening a popover while the chat opens does the same.
    ui.select(RenderExamples.chat)
    ui.show(.subscriptions)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertNil(ui.composerFocus)
  }

  func testRailPopoversStayOnTheGridInsideTheCompanion() {
    XCTAssertEqual(CompanionLayout.railPopoverTop(200, height: 188), 200)
    XCTAssertEqual(CompanionLayout.railPopoverTop(203, height: 188), 200)
    XCTAssertEqual(CompanionLayout.railPopoverTop(4, height: 188), 12)
    XCTAssertEqual(CompanionLayout.railPopoverTop(600, height: 224), 396)
    XCTAssertEqual(CompanionLayout.railPopoverTop(600, height: 213.5), 404)
    XCTAssertEqual(CompanionLayout.railPopoverTop(300, height: 700), 12)
  }

  @MainActor
  func testMinimalHostPickerOpensBesideTheAddButton() {
    XCTAssertEqual(SSHHostPicker.height(rows: 0), 84)
    XCTAssertEqual(SSHHostPicker.height(rows: 4), 224)
    XCTAssertEqual(SSHHostPicker.height(rows: 20), 368)
    let rail = CompanionLayout.rail + 4
    // The search field sits level with the button.
    let add = CGRect(x: 12, y: 305, width: 32, height: 32)
    XCTAssertEqual(SSHHostPicker.railOffset(beside: add, height: 224), .init(width: rail, height: 296))
    // Far down the rail, the picker rises just enough to keep its bottom margin.
    for height in [SSHHostPicker.height(rows: 4), SSHHostPicker.height(rows: 20)] {
      let low = SSHHostPicker.railOffset(beside: .init(x: 12, y: 590, width: 32, height: 32), height: height)
      XCTAssertEqual(low.width, rail)
      XCTAssertLessThanOrEqual(low.height + height, CompanionLayout.height - 12)
      XCTAssertGreaterThan(low.height + height, CompanionLayout.height - 16)
    }
    // Near the top it keeps the top margin.
    let high = SSHHostPicker.railOffset(beside: .init(x: 12, y: 8, width: 32, height: 32), height: 224)
    XCTAssertEqual(high.height, 12)
    XCTAssertEqual(SSHHostPicker.railOffset(beside: nil, height: 224), .init(width: rail, height: 140))
  }

  @MainActor
  func testJumpTagTruncatesInsideItsSlot() {
    _ = NSApplication.shared
    func fitted(_ detail: String, primary: Bool) -> CGSize {
      NSHostingController(rootView: JumpTag(detail: detail, primary: primary))
        .sizeThatFits(in: CGSize(width: 400, height: 36))
    }
    let long = "Studio Mac · build-farm-eu-west-1.internal"
    for primary in [true, false] {
      let tag = fitted(long, primary: primary)
      XCTAssertLessThanOrEqual(tag.width, JumpTag.limit)
      XCTAssertGreaterThan(tag.width, JumpTag.limit - 16)
      XCTAssertEqual(tag.height, 20)
      // Asked for its ideal size, as a fixed-size parent asks, it still keeps to the slot.
      let ideal = NSHostingView(rootView: JumpTag(detail: long, primary: primary)).fittingSize
      XCTAssertLessThanOrEqual(ideal.width, JumpTag.limit)
      // A short tag keeps its own width, so the title keeps the rest of the row.
      let short = fitted("Local", primary: primary)
      XCTAssertGreaterThan(short.width, 20)
      XCTAssertLessThan(short.width, 60)
    }
  }

  @MainActor
  private func settle(_ done: () -> Bool) async throws {
    for _ in 0..<100 {
      if done() { return }
      try await Task.sleep(for: .milliseconds(10))
    }
  }
}
