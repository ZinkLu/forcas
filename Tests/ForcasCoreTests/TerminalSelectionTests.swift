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

  func testMarksFollowTheScrollPositionFromBackToFront() throws {
    let grid = try TerminalGrid(.init(columns: 20, rows: 4))
    for line in 0..<12 { grid.write(Data("line \(line) end\r\n".utf8)) }
    grid.scroll(to: 3)
    let screen = try grid.screen()
    func cells(_ from: Int, _ to: Int, row: Int, end: Int? = nil) -> TerminalSelection {
      .init(.init(column: from, row: row), .init(column: to, row: end ?? row))
    }
    let current = cells(0, 3, row: 5)
    let matches = TerminalMatches(
      query: "line", count: 12, position: 2, current: current,
      visible: [cells(0, 3, row: 3), current, cells(0, 3, row: 6)])
    // It starts above the screen and ends in its third row.
    let marks = screen.marks(selection: cells(5, 6, row: 1, end: 5), matches: matches)
    XCTAssertEqual(marks.map(\.kind), [.match, .match, .selection, .selection, .selection, .currentMatch])
    XCTAssertEqual(marks.map(\.row), [0, 3, 0, 1, 2, 2])
    XCTAssertEqual(marks.map(\.columns), [0..<4, 0..<4, 0..<20, 0..<20, 0..<7, 0..<4])
    XCTAssertTrue(screen.marks(selection: cells(0, 9, row: 0), matches: nil).isEmpty, "above the screen")
    XCTAssertTrue(screen.marks(selection: nil, matches: nil).isEmpty)
  }

  /// Marked text is drawn again in another colour, so every run that reaches into the cells is needed.
  func testAMarkFindsTheRunsThatReachIntoIt() throws {
    let screen = try TerminalScreen.decode(
      Data("ab\u{1b}[31mcdef\u{1b}[0mg 中文".utf8), viewport: .init(columns: 20, rows: 4))
    XCTAssertEqual(screen.runs(in: 0, 3..<5).map(\.text), ["cdef"])
    XCTAssertEqual(screen.runs(in: 0, 1..<7).map(\.text), ["ab", "cdef", "g "])
    XCTAssertEqual(screen.runs(in: 0, 9..<10).map(\.text), ["中"], "the second half of a wide character")
    XCTAssertTrue(screen.runs(in: 0, 14..<20).isEmpty)
    XCTAssertTrue(screen.runs(in: 1, 0..<20).isEmpty)
    XCTAssertTrue(screen.runs(in: 9, 0..<20).isEmpty)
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
