import SwiftUI
import XCTest

@testable import ForcasChatUI

final class GlassTests: XCTestCase {
  func testSemanticColorsAdaptToAppearance() {
    XCTAssertNotEqual(Glass(.light).agent, Glass(.dark).agent)
    XCTAssertNotEqual(Glass(.light).amber, Glass(.light).secondary)
  }
}
