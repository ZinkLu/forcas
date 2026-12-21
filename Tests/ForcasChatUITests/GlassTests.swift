import SwiftUI
import XCTest

@testable import ForcasChatUI

final class GlassTests: XCTestCase {
  func testSemanticColorsAdaptToAppearance() {
    XCTAssertNotEqual(Glass(.light).agent, Glass(.dark).agent)
    XCTAssertNotEqual(Glass(.light).amber, Glass(.light).secondary)
  }
}

extension GlassTests {
  func testTierRespectsHostAndTransparencyIndependentlyOfContrast() {
    for tier in [GlassTier.liquid, .frost, .solid] {
      XCTAssertEqual(tier.resolved(reduceTransparency: true), .solid)
      XCTAssertEqual(tier.resolved(reduceTransparency: false, runtime: false), .solid)
      XCTAssertEqual(tier.resolved(reduceTransparency: false), tier == .liquid ? .supported : tier)
    }
    for scheme in [ColorScheme.light, .dark] {
      let high = Glass(scheme, contrast: .increased)
      XCTAssertNotEqual(Glass(scheme).focus, high.focus)
      XCTAssertNotEqual(Glass(scheme).secondary, high.secondary)
      XCTAssertNotEqual(Glass(scheme).selected, high.selected)
    }
    var environment = EnvironmentValues()
    environment.glassTier = .frost
    XCTAssertEqual(environment.glassTier, .frost)
  }

  func testTabularFiguresAndContinuousLensMetrics() {
    XCTAssertEqual(Font.chat(11), Font.system(size: 11, weight: .regular).monospacedDigit())
    XCTAssertNotEqual(Font.chat(11), .chatMono(11))
    XCTAssertEqual(GlassSurface.composer(focused: false).radius, 16)
    XCTAssertEqual(GlassSurface.composer(focused: true).radius, 16)
    XCTAssertEqual(GlassSurface.composer(focused: false).edgeWidth, 0.5)
    XCTAssertEqual(GlassSurface.composer(focused: true).edgeWidth, 1)
  }

  @MainActor func testActivityMarksReserveOneOpticalSlotEvenWhenEmpty() {
    let marks: [(ActivityMark, CGFloat)] = [(.working, 8), (.needsYou, 6), (.done, 4.5), (.idle, 0)]
    for (mark, diameter) in marks {
      XCTAssertEqual(mark.diameter, diameter)
      let host = NSHostingView(rootView: ActivityDot(mark).environment(\.pauseActivityAnimation, true))
      XCTAssertEqual(host.fittingSize, CGSize(width: 12, height: 12))
    }
  }
}
