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
    XCTAssertEqual(TerminalInput.encode(.enter, modifiers: [.shift]), "\u{1b}[27;2;13~")
    XCTAssertEqual(TerminalInput.encode(.function(1)), "\u{1b}OP")
    XCTAssertEqual(TerminalInput.encode(.function(4), modifiers: [.control]), "\u{1b}[1;5S")
    XCTAssertEqual(TerminalInput.encode(.function(12)), "\u{1b}[24~")
    XCTAssertEqual(TerminalInput.encode(.function(21)), "\u{1b}[42~")
    XCTAssertEqual(TerminalInput.encode(.function(26)), "")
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

  func testNativeKeyboardUsesTheActiveKittyStackAndLegacyModes() throws {
    let grid = try TerminalGrid(.init(columns: 80, rows: 24))
    func vt(_ commands: String) { grid.write(Data(commands.utf8)) }
    func send(
      _ key: TerminalInput.Key, _ flags: TerminalModifiers = [], _ action: TerminalKeystroke.Action = .press,
      _ text: String = ""
    ) -> String {
      let stroke = TerminalKeystroke(
        key, action: action, modifiers: flags, text: text,
        unshifted: text.lowercased().unicodeScalars.first?.value ?? 0)
      return String(decoding: grid.encode(.key(stroke)).first ?? Data(), as: UTF8.self)
    }
    XCTAssertEqual(send(.printable(99), .control, .press, "c"), "\u{3}")
    XCTAssertEqual(send(.printable(102), .option, .press, "f"), "\u{1b}f")
    XCTAssertEqual(send(.printable(101), [.option, .rightOption], .press, "é"), "é")
    XCTAssertEqual(send(.up, [], .release), "")
    vt("\u{1b}[?1h")
    XCTAssertEqual(send(.up), "\u{1b}OA")
    vt("\u{1b}[>31u")
    XCTAssertEqual(try grid.screen().kittyKeyboardFlags, 31)
    XCTAssertEqual(send(.enter), "\u{1b}[13u")
    XCTAssertEqual(send(.enter, [], .repeated), "\u{1b}[13;1:2u")
    XCTAssertEqual(send(.enter, [], .release), "\u{1b}[13;1:3u")
    XCTAssertEqual(send(.printable(97), [], .press, "a"), "\u{1b}[97;;97u")
    XCTAssertEqual(send(.up, [.shift, .control], .release), "\u{1b}[1;6:3A")
    vt("\u{1b}[<u")
    XCTAssertEqual(try grid.screen().kittyKeyboardFlags, 0)
    XCTAssertEqual(send(.enter), "\r")
    XCTAssertEqual(send(.enter, [], .release), "")
    vt("\u{1b}[?1004h\u{1b}[?2004h")
    XCTAssertEqual(grid.encode(.focus(true)), [Data("\u{1b}[I".utf8)])
    XCTAssertEqual(grid.encode(.paste("a\nb")), [Data("\u{1b}[200~a\nb\u{1b}[201~".utf8)])
  }

  func testNativePointerTrackingPixelsAndMotionDeduplication() throws {
    let grid = try TerminalGrid(.init(columns: 80, rows: 24))
    func send(_ action: TerminalPointer.Action, _ button: TerminalPointer.Button?, _ column: Int = 4)
      -> String
    {
      let point = TerminalPointer(
        action, button: button, cell: .init(column: column, row: 2),
        pixelX: 61, pixelY: 72, cellWidth: 13, cellHeight: 32)
      return String(decoding: grid.encode(.pointer(point)).first ?? Data(), as: UTF8.self)
    }
    XCTAssertEqual(send(.press, .left), "")
    grid.write(Data("\u{1b}[?1002h\u{1b}[?1006h".utf8))
    XCTAssertEqual(send(.press, .left), "\u{1b}[<0;5;3M")
    XCTAssertEqual(send(.motion, .left), "")
    XCTAssertEqual(send(.motion, .left, 5), "\u{1b}[<32;6;3M")
    XCTAssertEqual(send(.motion, nil), "")
    XCTAssertEqual(send(.release, .left), "\u{1b}[<0;5;3m")
    XCTAssertEqual(send(.press, .wheelUp), "\u{1b}[<64;5;3M")
    XCTAssertEqual(send(.press, .wheelLeft), "\u{1b}[<66;5;3M")
    XCTAssertEqual(send(.press, .wheelRight), "\u{1b}[<67;5;3M")
    grid.write(Data("\u{1b}[?1003h\u{1b}[?1016h".utf8))
    XCTAssertEqual(send(.motion, nil), "\u{1b}[<35;61;72M")
    XCTAssertEqual(send(.press, .right), "\u{1b}[<2;61;72M")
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
