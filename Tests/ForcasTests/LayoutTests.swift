import ForcasCore
import XCTest

final class LayoutTests: XCTestCase {
  func testCompanionFrames() {
    let screen = DisplayGeometry(
      frame: .init(x: 0, y: 0, width: 1440, height: 900),
      visible: .init(x: 0, y: 64, width: 1440, height: 804), scale: 2)
    XCTAssertEqual(screen.companion(minimal: false, files: false).size, CGSize(width: 864, height: 632))
    XCTAssertEqual(screen.companion(minimal: true, files: false).width, 720)
    XCTAssertEqual(screen.companion(minimal: false, files: true).width, 1080)
  }
}
