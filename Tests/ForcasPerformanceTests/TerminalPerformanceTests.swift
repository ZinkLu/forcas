import AppKit
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore
@testable import OrcaProtocol

/// Compare parsing with drawing the same output. Timings include SwiftUI updates and a
/// synchronous offscreen bitmap copy, not WindowServer composition or display latency.
@MainActor
final class TerminalPerformanceTests: XCTestCase {
  func testTerminalFrameTimes() throws {
    _ = NSApplication.shared
    let viewport = TerminalViewport(columns: 120, rows: 40)
    let size = CGSize(
      width: ceil(120 * TerminalLayout.cellWidth), height: 40 * TerminalLayout.row)
    let bounds = CGRect(origin: .zero, size: size)
    let grid = try TerminalGrid(viewport)
    let screen = try grid.screen()
    let view = NSHostingView(rootView: TerminalCanvas(screen: screen, focused: false))
    view.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    defer {
      window.contentView = nil
      window.close()
    }
    view.frame = bounds
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = size
    for lines in [40, 1] {
      var parse: [Double] = []
      var draw: [Double] = []
      for frame in 0..<110 {
        let bytes = Data(
          (0..<lines).map { row in
            "\u{1b}[32m[\(frame).\(row)]\u{1b}[0m Building ForcasCore • 中文 🦊 \u{1b}[36mSwift 6\u{1b}[0m\r\n"
          }.joined().utf8)
        try autoreleasepool {
          let start = ContinuousClock.now
          grid.write(bytes)
          let next = try grid.screen()
          let parsed = ContinuousClock.now
          view.rootView = TerminalCanvas(screen: next, focused: false)
          view.layoutSubtreeIfNeeded()
          view.cacheDisplay(in: bounds, to: bitmap)
          let painted = ContinuousClock.now
          if frame >= 10 {
            parse.append(milliseconds(start.duration(to: parsed)))
            draw.append(milliseconds(parsed.duration(to: painted)))
          }
        }
      }
      XCTAssertEqual(draw.count, 100)
      for (stage, samples) in [("parse", parse), ("draw", draw)] {
        let times = samples.sorted()
        print(
          String(
            format: "Terminal 120x40, %d lines/frame %@ p50 %.3f ms p99 %.3f ms",
            lines, stage, times[49], times[98]))
      }
    }
    XCTAssertTrue(try grid.screen().visibleText.contains("109.0"))
  }

  private func milliseconds(_ duration: Duration) -> Double {
    let parts = duration.components
    return Double(parts.seconds) * 1000 + Double(parts.attoseconds) * 1e-15
  }
}
