import AppKit
import ForcasChatUI
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore
@testable import OrcaProtocol

/// A terminal in light and dark: its overlays, the header above it, and what stands out in its text.
/// The numbers are those of `terminal-follow.elyx` and `terminal-contrast.elyx`.
@MainActor
final class TerminalAppearanceTests: XCTestCase {
  private let environment = EnvironmentValues()

  private func tint(_ color: Color) -> TerminalTint { TerminalTint(color, in: environment) }

  private func hex(_ color: TerminalColor) -> String { color.tint.hex }

  // MARK: - Colors

  func testTheDesignAndTheCoreAgreeOnBothBuiltInPalettes() {
    for (scheme, palette) in [(ColorScheme.light, TerminalPalette.light), (.dark, .dark)] {
      let glass = Glass(scheme)
      XCTAssertEqual(tint(glass.terminalBg), palette.background)
      XCTAssertEqual(tint(glass.terminalInk), palette.foreground)
      XCTAssertEqual(tint(glass.terminalCursor), palette.cursor)
      XCTAssertEqual(
        tint(glass.terminalSelection).over(palette.background), palette.selection.over(palette.background))
      let names = [
        glass.terminalBlack, glass.terminalRed, glass.terminalGreen, glass.terminalYellow, glass.terminalBlue,
        glass.terminalMagenta, glass.terminalCyan, glass.terminalWhite, glass.terminalBrightBlack,
        glass.terminalBrightRed, glass.terminalBrightGreen, glass.terminalBrightYellow,
        glass.terminalBrightBlue, glass.terminalBrightMagenta, glass.terminalBrightCyan,
        glass.terminalBrightWhite
      ]
      XCTAssertEqual(names.map(tint), palette.ansi)
      XCTAssertEqual(TerminalColor(palette.background).scheme, scheme)
    }
  }

  /// The boards ask for 4.5:1 on every label and for panels that let at most 6 % of the terminal through.
  func testEveryLabelOnATerminalsPanelsIsReadable() {
    for (scheme, palette) in [(ColorScheme.light, TerminalPalette.light), (.dark, .dark)] {
      let glass = Glass(scheme)
      let overlay = tint(glass.terminalOverlay)
      let menu = tint(glass.surfacePopover)
      XCTAssertGreaterThanOrEqual(Double(overlay.alpha) / 255, 0.94)
      XCTAssertGreaterThanOrEqual(Double(menu.alpha) / 255, 0.94)
      let labels: [(TerminalTint, Color)] = [
        (overlay, glass.terminalInk), (overlay, glass.terminalMuted), (menu, glass.primary),
        (menu, glass.secondary)
      ]
      for (panel, label) in labels {
        let base = panel.over(palette.background)
        XCTAssertGreaterThanOrEqual(tint(label).over(base).contrast(with: base), 4.5)
      }
    }
  }

  func testMatchesTakeTheDesignsColorsAndStayReadableOnAHostsBackground() {
    func colors(_ scheme: ColorScheme, _ background: UInt32) -> (
      found: TerminalMarkColors, current: TerminalMarkColors
    ) {
      let glass = Glass(scheme)
      let base = TerminalColor(TerminalTint(background))
      return (
        .init(glass.terminalMatch, glass.terminalMatchInk, on: base, in: environment),
        .init(glass.terminalMatchCurrent, glass.terminalMatchCurrentInk, on: base, in: environment)
      )
    }
    let light = colors(.light, 0xFFFFFF)
    XCTAssertEqual([light.found.fill, light.found.ink].map(hex), ["#ffeebd", "#2e3434"])
    XCTAssertEqual([light.current.fill, light.current.ink].map(hex), ["#ffcc42", "#2e3434"])
    let dark = colors(.dark, 0x07080B)
    XCTAssertEqual([dark.found.fill, dark.found.ink].map(hex), ["#413520", "#ffe8ad"])
    XCTAssertEqual([dark.current.fill, dark.current.ink].map(hex), ["#ffcf57", "#07080b"])
    for (scheme, background) in [
      (ColorScheme.light, 0xFDF6E3), (.light, 0x9A9A9A), (.dark, 0x002B36), (.dark, 0x5A6A78)
    ]
      as [(ColorScheme, UInt32)]
    {
      let pair = colors(scheme, background)
      for mark in [pair.found, pair.current] {
        let base = mark.fill.tint
        XCTAssertGreaterThanOrEqual(mark.ink.tint.contrast(with: base), base.isDark ? 3 : 4.5)
      }
    }
  }

  // MARK: - Places

  func testTheMenuStaysInsideTheTerminal() {
    let room = CGSize(width: 592, height: 556)
    let menu = TerminalMenuView.placed(at: .init(x: 40, y: 60), in: room)
    XCTAssertEqual(menu.row, 28)
    XCTAssertEqual(menu.frame, CGRect(x: 40, y: 60, width: 192, height: 140))
    XCTAssertEqual(
      TerminalMenuView.placed(at: .init(x: 580, y: 550), in: room).frame.origin, CGPoint(x: 400, y: 416))
    // The lowest terminal has eight rows.
    let low = TerminalMenuView.placed(at: .init(x: 100, y: 100), in: .init(width: 150, height: 128))
    XCTAssertEqual(low.row, 25)
    XCTAssertEqual(low.frame, CGRect(x: 0, y: 0, width: 150, height: 128))
  }

  func testTheLinkLineStandsBelowThePointerAndInsideTheTerminal() {
    let room = CGSize(width: 592, height: 556)
    let size = CGSize(width: 344, height: 32)
    func origin(_ link: CGRect) -> CGPoint { BesideLink.origin(of: size, link: link, in: room) }
    XCTAssertEqual(origin(.init(x: 80, y: 432, width: 93, height: 16)), CGPoint(x: 80, y: 468))
    XCTAssertEqual(origin(.init(x: 400, y: 0, width: 93, height: 16)), CGPoint(x: 248, y: 36))
    XCTAssertEqual(origin(.init(x: 0, y: 512, width: 93, height: 32)), CGPoint(x: 0, y: 472), "no room below")
    let whole = CGSize(width: 592, height: 32)
    let link = CGRect(x: 80, y: 0, width: 512, height: 16)
    XCTAssertEqual(BesideLink.origin(of: whole, link: link, in: room).x, 0)
  }

  // MARK: - Notices

  func testEveryNoticeSaysWhatStillWorks() {
    let all: [(TerminalNotice, String, String?, String)] = [
      (.reconnecting, "Reconnecting…", "Input paused", "refresh-cw"),
      (.syncing, "Syncing snapshot…", "Input paused", "refresh-cw"),
      (.lost, "Connection lost", nil, "alert-circle"),
      (.readOnly(isLive: true), "Read-only", "Live output", "alert-circle"),
      (.readOnly(isLive: false), "Read-only", "Previous output only", "alert-circle"),
      (.exited, "Process exited", "History only", "alert-circle"),
      (.changed, "Session changed", nil, "alert-circle"), (.connecting, "Connecting…", nil, "refresh-cw")
    ]
    for (notice, message, reason, icon) in all {
      XCTAssertEqual(notice.message, message)
      XCTAssertEqual(notice.reason, reason)
      XCTAssertEqual(TerminalNoticeView.icon(notice), icon)
      let isBundled = AppResources.url(icon, extension: "svg") != nil
      XCTAssertTrue(isBundled || DesignGlyph.shapes.keys.contains(icon), icon)
    }
  }

  // MARK: - On a Mac

  private func check(
    _ image: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat, _ hex: String, line: UInt = #line
  ) throws {
    // The picture is sRGB. AppKit returns its numbers as they are but calls them Generic RGB, so converting
    // them to sRGB would change them.
    let color = try XCTUnwrap(image.colorAt(x: Int(x), y: Int(y)))
    let wanted = try XCTUnwrap(TerminalTint(css: hex))
    for (part, value) in [
      (color.redComponent, wanted.red), (color.greenComponent, wanted.green),
      (color.blueComponent, wanted.blue)
    ] {
      XCTAssertEqual(part * 255, CGFloat(value), accuracy: 4, "\(hex) at \(x), \(y)", line: line)
    }
  }

  /// Cells without text show their fill, so one pixel in the middle of each is enough.
  func testMarkedCellsArePaintedOverInBothPalettes() throws {
    let wanted = [
      (TerminalPalette.light, ["#ffffff", "#ffeebd", "#accef7", "#ffcc42", "#cc0000"]),
      (.dark, ["#07080b", "#413520", "#253a59", "#ffcf57", "#ff9e94"])
    ]
    for (palette, fills) in wanted {
      let screen = try TerminalScreen.decode(
        Data("\u{1b}[41m                    \u{1b}[0m".utf8), viewport: .init(columns: 40, rows: 10),
        palette: palette)
      func cells(_ from: Int, _ to: Int, _ row: Int) -> TerminalSelection {
        .init(.init(column: from, row: row), .init(column: to, row: row))
      }
      let current = cells(12, 14, 2)
      let canvas = TerminalCanvas(
        screen: screen, selection: cells(6, 19, 2),
        matches: .init(
          query: " ", count: 2, position: 1, current: current, visible: [cells(1, 3, 2), current]))
      let renderer = ImageRenderer(
        content: canvas.environment(\.colorScheme, TerminalColor(palette.background).scheme)
          .frame(width: 40 * TerminalLayout.cellWidth, height: 10 * TerminalLayout.row))
      let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
      let middle = 2.5 * TerminalLayout.row
      func x(_ column: CGFloat) -> CGFloat { (column + 0.5) * TerminalLayout.cellWidth }
      try check(image, x(30), middle, fills[0])
      try check(image, x(2), middle, fills[1])
      try check(image, x(8), middle, fills[2])
      try check(image, x(13), middle, fills[3])
      // A block of color keeps the palette's own one.
      try check(image, x(10), 0.5 * TerminalLayout.row, fills[4])
    }
  }

  /// A host can use a dark theme in light mode. The header is part of that terminal then, not of the window.
  func testTheHeaderTakesTheColorsOfItsTerminal() async throws {
    for scheme in [ColorScheme.light, .dark] {
      for palette in [TerminalPalette.light, .dark] {
        let ui = try await RenderExamples.window(.term)
        ui.store.session.terminal.use(palette)
        try await withWindow(ui, scheme, Color.clear) { view in
          let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
          view.cacheDisplay(in: view.bounds, to: image)
          let scale = CGFloat(image.pixelsWide) / view.bounds.width
          let shade = try XCTUnwrap(
            image.colorAt(x: Int(248 * scale), y: Int(8 * scale))?.usingColorSpace(.sRGB))
          XCTAssertEqual(shade.greenComponent > 0.5, palette.mode == .light, "\(scheme) \(palette.mode)")
        }
      }
    }
  }

  func testTheWindowTellsTerminalsItsAppearance() async throws {
    _ = NSApplication.shared
    let ui = try await RenderExamples.window(.term)
    ui.store.terminalMode = .dark
    let size = ui.companion.size
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: CompanionScene(ui: ui).environment(\.allowsRuntimeRequests, false))
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    for (name, mode) in [(NSAppearance.Name.aqua, TerminalPalette.Mode.light), (.darkAqua, .dark)] {
      window.appearance = NSAppearance(named: name)
      let end = ContinuousClock.now + .seconds(2)
      while ui.store.terminalMode != mode, ContinuousClock.now < end {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(15))
      }
      XCTAssertEqual(ui.store.terminalMode, mode)
    }
  }
}
