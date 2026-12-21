import AppKit
import Darwin
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore
@testable import OrcaProtocol

/// Compare parsing with drawing the same output. Timings include SwiftUI updates and a
/// synchronous offscreen bitmap copy, not WindowServer composition or display latency.
@MainActor
final class TerminalPerformanceTests: XCTestCase {
  func testTerminalThroughputAndThreeResidentGrids() throws {
    let viewport = TerminalViewport(columns: 120, rows: 40)
    let line = "\u{1b}[32m[001]\u{1b}[0m Building ForcasCore • 中文 🦊 \u{1b}[36mSwift 6\u{1b}[0m\r\n"
    let packet = Data(String(repeating: line, count: 512).utf8)
    let before = try footprint()
    var grids: [TerminalGrid] = []
    for _ in 0..<3 {
      let grid = try TerminalGrid(viewport)
      for _ in 0..<12 { grid.write(packet) }
      let screen = try grid.screen()
      XCTAssertTrue(screen.visibleText.contains("Building ForcasCore"))
      XCTAssertGreaterThan(screen.totalRows, viewport.rows)
      XCTAssertLessThanOrEqual(screen.totalRows, viewport.rows + 5000)
      grids.append(grid)
    }
    // Process-wide differential, including allocator effects. The PTYs themselves live in Orca.
    let delta = (try footprint() - before) / 1_048_576
    print(
      String(format: "Terminal three 120x40 grids with 5000 history rows, footprint delta %.2f MiB", delta))
    let active = try XCTUnwrap(grids.last)
    let rounds = 256
    let start = ContinuousClock.now
    for _ in 0..<rounds {
      _ = active.writeLive(packet)
      _ = try active.screen()
    }
    let elapsed = milliseconds(start.duration(to: .now)) / 1000
    let throughput = Double(packet.count * rounds) / 1_048_576 / elapsed
    print(String(format: "Terminal mixed VT parse and visible-row extraction %.2f MiB/s", throughput))
    XCTAssertTrue(try grids.allSatisfy { try $0.screen().atBottom })
  }

  private func footprint() throws -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
    let status = withUnsafeMutablePointer(to: &info) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    guard status == KERN_SUCCESS else { throw OrcaRpcError.invalidResponse }
    return Double(info.phys_footprint)
  }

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
