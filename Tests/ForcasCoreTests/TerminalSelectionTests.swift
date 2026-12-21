import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class TerminalSelectionTests: XCTestCase {
  func testDragAcrossScrollbackBothWaysTrimsLinesAndUnwrapsSoftBreaks() throws {
    let grid = try TerminalGrid(.init(columns: 20, rows: 8))
    let long = "12345678901234567890wrapped"
    let lines = ["header  ", "  世界🦊   ", long, "", "finish  "] + (0..<25).map { "line \($0)" }
    grid.write(Data(lines.joined(separator: "\r\n").utf8))
    let bottom = try grid.screen()
    XCTAssertGreaterThan(bottom.scrollOffset, 10)
    let high = TerminalCell(column: 0, row: 0)
    let low = TerminalCell(column: 10, row: 5)
    grid.select(.init(low, high), unit: .cells)
    let expected = "header\n  世界🦊\n" + long + "\n\nfinish"
    XCTAssertEqual(grid.copySelection(), expected)
    grid.scroll(to: 0)
    let top = try grid.screen()
    XCTAssertEqual(top.selectedRange, .init(high, low))
    XCTAssertEqual(top.selectedRange?.text(from: top), expected)
    grid.select(.init(high, low), unit: .cells)
    try grid.resize(.init(columns: 40, rows: 9))
    XCTAssertEqual(grid.copySelection(), expected)
    let tracked = try grid.screen()
    XCTAssertEqual(tracked.selectedRange?.end.row, 4)
    grid.select(.init(high, high), unit: .all)
    XCTAssertEqual(grid.copySelection()?.components(separatedBy: "\n").last, "line 24")
    grid.select(nil, unit: .cells)
    XCTAssertNil(grid.copySelection())
  }

  func testSmartSelectionHandlesStyledWordsWideGraphemesAndWholeLogicalLines() throws {
    let grid = try TerminalGrid(.init(columns: 20, rows: 8))
    grid.write(Data("  (de\u{1b}[31mploy\u{1b}[0m) 你好  \r\n     012345678901234567890    ".utf8))
    let word = TerminalCell(column: 5, row: 0)
    grid.select(.init(word, word), unit: .words)
    XCTAssertEqual(grid.copySelection(), "deploy")
    let wide = TerminalCell(column: 12, row: 0)
    grid.select(.init(wide, wide), unit: .cells)
    XCTAssertEqual(grid.copySelection(), "你")
    let line = TerminalCell(column: 1, row: 2)
    grid.select(.init(line, line), unit: .lines)
    XCTAssertEqual(grid.copySelection(), "     012345678901234567890")
    grid.select(.init(line, word), unit: .lines)
    XCTAssertEqual(grid.copySelection(), "  (deploy) 你好\n     012345678901234567890")
  }
}
