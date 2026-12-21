import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class TerminalInputTests: XCTestCase {
  func testApplicationCursorModifiersAndFunctionKeys() {
    XCTAssertEqual(TerminalInput.encode(.up), "\u{1b}[A")
    XCTAssertEqual(TerminalInput.encode(.left, application: true), "\u{1b}OD")
    XCTAssertEqual(
      TerminalInput.encode(.right, modifiers: [.control, .option], application: true), "\u{1b}[1;7C")
    XCTAssertEqual(TerminalInput.encode(.end, modifiers: [.shift]), "\u{1b}[1;2F")
    XCTAssertEqual(TerminalInput.encode(.pageDown, modifiers: [.shift, .control]), "\u{1b}[6;6~")
    XCTAssertEqual(TerminalInput.encode(.backspace, modifiers: [.option]), "\u{1b}\u{7f}")
    XCTAssertEqual(TerminalInput.encode(.tab, modifiers: [.shift]), "\u{1b}[Z")
    XCTAssertEqual(TerminalInput.encode(.enter, modifiers: [.shift]), "\n")
    XCTAssertEqual(TerminalInput.encode(.function(1)), "\u{1b}OP")
    XCTAssertEqual(TerminalInput.encode(.function(4), modifiers: [.control]), "\u{1b}[1;5S")
    XCTAssertEqual(TerminalInput.encode(.function(12)), "\u{1b}[24~")
    XCTAssertEqual(TerminalInput.encode(.function(21)), "")
    XCTAssertEqual(TerminalInput.control("c"), "\u{3}")
    XCTAssertEqual(TerminalInput.control("d"), "\u{4}")
    XCTAssertEqual(TerminalInput.control("/"), "\u{1f}")
    XCTAssertEqual(TerminalInput.control(" "), "\0")
    XCTAssertEqual(TerminalInput.control("?"), "\u{7f}")
    XCTAssertNil(TerminalInput.control("中"))
  }

  func testBracketedPasteStripsEmbeddedControlTerminatorsAndKeepsUTF8() {
    let body = String(repeating: "星✨a", count: 12_345)
    let chunks = TerminalInput.paste("\0\u{1b}[201~\r\n" + body + "\u{9b}", bracketed: true)
    XCTAssertGreaterThan(chunks.count, 2)
    XCTAssertTrue(chunks.allSatisfy { $0.utf8.count <= 32_768 && !$0.isEmpty })
    XCTAssertEqual(chunks.joined(), "\u{1b}[200~[201~\n" + body + "\u{1b}[201~")
    XCTAssertEqual(TerminalInput.paste("a\r\nb\nc", bracketed: false), ["a\rb\rc"])
    XCTAssertEqual(TerminalInput.paste("\0", bracketed: false), [])
  }

  func testSGRMouseAndGhosttyApplicationModes() throws {
    let bytes =
      "\u{1b}[?1049h\u{1b}[?1h\u{1b}[?1002h\u{1b}[?1004h\u{1b}[?1006h\u{1b}[?2004h"
      + "\u{1b}]2;swift test\u{7}\u{1b}]7;file://localhost/tmp/project\u{7}"
    let screen = try TerminalScreen.decode(Data(bytes.utf8), viewport: .init(columns: 80, rows: 24))
    XCTAssertTrue(screen.alternate)
    XCTAssertTrue(screen.applicationCursor)
    XCTAssertTrue(screen.focusEvents)
    XCTAssertTrue(screen.bracketedPaste)
    XCTAssertTrue(screen.sgrMouse)
    XCTAssertEqual(screen.mouseMode, 1002)
    XCTAssertEqual(screen.title, "swift test")
    XCTAssertEqual(screen.workingDirectory, "file://localhost/tmp/project")
    let point = TerminalCell(column: 107, row: 19)
    XCTAssertEqual(
      TerminalInput.mouse(
        button: 0, at: point, release: false, sgr: true,
        modifiers: [.shift, .control]), "\u{1b}[<20;108;20M")
    XCTAssertEqual(TerminalInput.mouse(button: 0, at: point, release: true, sgr: true), "\u{1b}[<0;108;20m")
    XCTAssertNil(TerminalInput.mouse(button: 1, at: point, release: true, sgr: false))
    XCTAssertEqual(
      TerminalInput.mouse(button: 0, at: .init(column: 1, row: 2), release: false, sgr: false),
      "\u{1b}[M \"#")
  }

  func testBackwardsSelectionPreservesWideCellsSpacesAndStyleBoundaries() throws {
    let screen = try TerminalScreen.decode(
      Data("abc\u{1b}[31m你好\u{1b}[0m!\r\n\u{1b}[4Gfoo bar".utf8),
      viewport: .init(columns: 80, rows: 24))
    let selected = TerminalSelection(.init(column: 5, row: 1), .init(column: 1, row: 0))
    XCTAssertEqual(selected.columns(in: 0, width: 80), 1..<80)
    XCTAssertEqual(selected.columns(in: 1, width: 80), 0..<6)
    XCTAssertNil(selected.columns(in: 2, width: 80))
    XCTAssertEqual(selected.text(from: screen), "bc你好!\n   foo")
    let partial = TerminalSelection(.init(column: 4, row: 0), .init(column: 4, row: 0))
    XCTAssertEqual(partial.text(from: screen), "你")
  }
}
