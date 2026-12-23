import SwiftUI
import XCTest

@testable import ForcasChatUI

final class GlassTests: XCTestCase {
  func testSemanticColorsAdaptToAppearance() {
    XCTAssertNotEqual(Glass(.light).agent, Glass(.dark).agent)
    XCTAssertNotEqual(Glass(.light).amber, Glass(.light).secondary)
  }

  func testPageAndNativeColorsComeFromOneRunOfTheGenerator() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let css = try String(contentsOf: root.appending(path: "Scripts/Canvas/src/tokens.css"), encoding: .utf8)
    let swift = try String(
      contentsOf: root.appending(path: "Sources/ForcasChatUI/Theme/DesignTokens.swift"), encoding: .utf8)

    func block(_ selector: String) throws -> [String: String] {
      let start = try XCTUnwrap(css.range(of: selector + " {"))
      let body = try XCTUnwrap(css[start.upperBound...].split(separator: "}").first)
      let entry = /--elyx-([\w-]+): ([^;]+);/
      return Dictionary(uniqueKeysWithValues: body.matches(of: entry).map { (String($0.1), String($0.2)) })
    }
    let shared = try block(":root")
    let themes = try [block("[data-theme='light']"), block("[data-theme='dark']")]
    func page(_ name: String, _ theme: [String: String]) throws -> [Double] {
      let value = try XCTUnwrap(theme[name] ?? shared[name], name)
      if let alias = value.wholeMatch(of: /var\(--elyx-([\w-]+)\)/) {
        return try page(String(alias.1), theme)
      }
      return value.matches(of: /[\d.]+/).compactMap { Double($0.0) }
    }

    let member = /\/\/\/ `([\w.-]+)`\n  public var \w+: Color \{ ink\(([^)]+)\) \}/
    let members = swift.matches(of: member)
    XCTAssertEqual(members.count, shared.count)
    for color in members {
      let name = color.1.replacingOccurrences(of: ".", with: "-")
      let values = color.2.split(separator: ", ")
      let alphas = values.dropFirst(2).compactMap { Double($0) }
      for (index, theme) in themes.enumerated() {
        let rgb = try XCTUnwrap(UInt32(values[index].dropFirst(2), radix: 16), name)
        let alpha = (index == 1 ? alphas.last : alphas.first) ?? 1
        let native = [rgb >> 16, rgb >> 8 & 255, rgb & 255].map(Double.init) + [alpha]
        XCTAssertEqual(native, try page(name, theme), name)
      }
    }
  }

  func testSurfacesKeepTheDesignOpacityAndCloseUpWithoutBlur() {
    func alpha(_ color: Color) -> Float { color.resolve(in: .init()).opacity }
    for scheme in [ColorScheme.light, .dark] {
      let glass = Glass(scheme)
      let high = Glass(scheme, contrast: .increased)
      for role in [GlassSurface.panel, .compactPanel, .hover] {
        XCTAssertEqual(alpha(role.fill(glass, solid: false)), 0.94, accuracy: 0.001)
        XCTAssertEqual(role.fill(glass, solid: false), glass.overlay)
        XCTAssertEqual(alpha(role.fill(glass, solid: true)), 1)
      }
      XCTAssertEqual(GlassSurface.sidebar.fill(glass, solid: false), glass.surfaceSidebar)
      XCTAssertGreaterThanOrEqual(alpha(GlassSurface.sidebar.fill(high, solid: false)), 0.899)
      XCTAssertEqual(alpha(glass.shell), 1)
      XCTAssertNotEqual(glass.active, glass.track)
      for index in 0..<3 {
        XCTAssertGreaterThan(alpha(glass.rail(index, line: true)), alpha(glass.rail(index)))
      }
    }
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
