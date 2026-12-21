import AppKit
import ForcasChatUI
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

final class KeyboardAndFocusPolishTests: XCTestCase {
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
}
