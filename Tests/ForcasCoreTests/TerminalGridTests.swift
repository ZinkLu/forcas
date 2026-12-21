import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class TerminalGridTests: XCTestCase {
  func testBulkRowsPreserveStylesGraphemesConcealedTextAndErasedBackgrounds() throws {
    let grid = try TerminalGrid(.init(columns: 320, rows: 12))
    let long = String(repeating: "0123456789", count: 26)
    grid.write(Data((long + "\u{1b}[1;4;9mBold\u{1b}[0mA\u{301}中🦊!\u{1b}[8msecret\u{1b}[0mZ").utf8))
    let screen = try grid.screen()
    let runs = screen.rows[0]
    XCTAssertEqual(runs.first?.text, long)
    XCTAssertEqual(runs.first?.width, 260)
    XCTAssertEqual(runs[1].text, "Bold")
    XCTAssertTrue(runs[1].bold && runs[1].underline && runs[1].strike)
    XCTAssertEqual(runs[2].text, "A\u{301}")
    XCTAssertEqual(runs[3].text, "中")
    XCTAssertEqual(runs[4].text, "🦊")
    XCTAssertEqual(runs.last?.column, 276)
    XCTAssertFalse(screen.visibleText.contains("secret"))
    grid.write(Data("\r\n\u{1b}[48;2;17;120;170m\u{1b}[K\u{1b}[0m".utf8))
    let painted = try grid.screen()
    XCTAssertEqual(painted.rows[0], runs)
    XCTAssertEqual(painted.rows[1].map(\.width).reduce(0, +), 320)
    XCTAssertEqual(painted.rows[1].last?.background.green, 120)
    grid.write(Data("\u{1b}[K".utf8))
    XCTAssertTrue(try grid.screen().rows[1].isEmpty)
  }

  func testSplitAnsiUTF8WideGraphemesCursorAndIncrementalRows() throws {
    let grid = try TerminalGrid(.init(columns: 40, rows: 10))
    let sequence = "\u{1b}[1;38;2;12;153;89mA中文e\u{301}B\u{1b}[0m\u{1b}]12;#FF7024\u{7}\u{1b}[5 q"
    for byte in sequence.utf8 { grid.write(Data([byte])) }
    let first = try grid.screen()
    XCTAssertEqual(first.rows[0].map(\.text).joined(), "A中文e\u{301}B")
    XCTAssertEqual(first.rows[0].map(\.column), [0, 1, 3, 5, 6])
    XCTAssertEqual(first.rows[0][1].width, 2)
    XCTAssertEqual(first.rows[0].first?.foreground.green, 153)
    XCTAssertEqual(first.rows[0].first?.bold, true)
    XCTAssertEqual(first.cursor?.color.red, 255)
    XCTAssertEqual(first.cursor?.color.green, 112)
    XCTAssertEqual(first.cursor?.column, 7)
    XCTAssertEqual(first.cursor?.shape, .bar)
    grid.write(Data("\r\nsecond\u{1b}[?25l".utf8))
    let next = try grid.screen()
    XCTAssertEqual(next.rows[0], first.rows[0])
    XCTAssertEqual(next.rows[1].first?.text, "second")
    XCTAssertNil(next.cursor)
    grid.write(Data("\r\u{1b}[Koverwrite\u{1b}[?1h\u{1b}[?2004h".utf8))
    let last = try grid.screen()
    XCTAssertEqual(last.rows[1].first?.text, "overwrite")
    XCTAssertTrue(last.applicationCursor)
    XCTAssertTrue(last.bracketedPaste)
  }

  func testScrollResizeBlinkBackgroundAndAlternateScreen() throws {
    let grid = try TerminalGrid(.init(columns: 24, rows: 8))
    for i in 0..<31 { grid.write(Data("line \(i)\r\n".utf8)) }
    let bottom = try grid.screen()
    XCTAssertTrue(bottom.atBottom)
    XCTAssertGreaterThan(bottom.totalRows, 8)
    grid.scroll(to: 0)
    let first = try grid.screen()
    XCTAssertEqual(first.scrollOffset, 0)
    XCTAssertEqual(first.rows.first?.first?.text, "line 0")
    grid.scroll(to: first.totalRows)
    grid.write(Data("\u{1b}[?1049h\u{1b}[2J\u{1b}[H\u{1b}[48;2;88;53;91mTUI".utf8))
    let alternate = try grid.screen()
    XCTAssertEqual(alternate.rows[0].first?.text, "TUI")
    XCTAssertEqual(alternate.rows[0].first?.background.red, 88)
    grid.write(Data("\u{1b}[?1049l".utf8))
    try grid.resize(.init(columns: 60, rows: 13))
    let restored = try grid.screen()
    XCTAssertEqual(restored.rows.count, 13)
    XCTAssertTrue(restored.visibleText.contains("line 30"))
    XCTAssertFalse(restored.visibleText.contains("TUI"))
  }
}
