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

  /// `git status`, `ls --color` and the like: every colour a program can name, as text and as a block.
  func testEveryNamedColourIsReadableInBothModesAndBlocksKeepTheirs() throws {
    for palette in [TerminalPalette.light, .dark] {
      let grid = try TerminalGrid(.init(columns: 40, rows: 20), palette: palette)
      for index in 0..<16 { grid.write(Data("\u{1b}[38;5;\(index)mtext\u{1b}[39m\r\n".utf8)) }
      let screen = try grid.screen()
      XCTAssertEqual(tint(screen.background), palette.background)
      for index in 0..<16 {
        let run = try XCTUnwrap(screen.rows[index].first)
        XCTAssertGreaterThanOrEqual(
          tint(run.foreground).contrast(with: palette.background), palette.minimumContrast)
        XCTAssertEqual(tint(run.foreground), palette.text(palette.ansi[index]))
      }
      grid.write(Data("\u{1b}[2J\u{1b}[H\u{1b}[42m  \u{1b}[49m\u{1b}[32m█\u{1b}[39mplain".utf8))
      let row = try grid.screen().rows[0]
      XCTAssertEqual(row.first.map { tint($0.background) }, palette.ansi[2])
      XCTAssertEqual(row.first { $0.text == "█" }.map { tint($0.foreground) }, palette.ansi[2])
      XCTAssertEqual(row.last.map { tint($0.foreground) }, palette.foreground)
    }
  }

  func testNewColoursKeepTheTextTheScrollPositionAndWhatAProgramChose() throws {
    let grid = try TerminalGrid(.init(columns: 24, rows: 8))
    for line in 0..<31 { grid.write(Data("line \(line)\r\n".utf8)) }
    grid.write(Data("\u{1b}]4;1;#123456\u{7}\u{1b}]12;#FF7024\u{7}".utf8))
    grid.scroll(to: 5)
    let before = try grid.screen()
    XCTAssertEqual(tint(before.background), TerminalPalette.dark.background)
    // No program asked for light and dark.
    XCTAssertTrue(grid.use(.light).isEmpty)
    let after = try grid.screen()
    XCTAssertEqual(after.scrollOffset, 5)
    XCTAssertEqual(after.visibleText, before.visibleText)
    XCTAssertEqual(tint(after.background), TerminalPalette.light.background)
    XCTAssertEqual(after.rows[0].first.map { tint($0.foreground) }, TerminalPalette.light.foreground)
    grid.scroll(to: after.totalRows)
    grid.write(Data("\u{1b}[41m \u{1b}[0m".utf8))
    let end = try grid.screen()
    XCTAssertEqual(end.rows.flatMap { $0 }.last.map { tint($0.background).hex }, "#123456")
    XCTAssertEqual(end.cursor?.color.red, 255)
  }

  func testSelectedTextIsReadableOnEveryBackground() throws {
    let faint = try XCTUnwrap(
      TerminalPalette([
        "mode": "light", "theme": ["selectionBackground": "#ffee88", "selectionForeground": "#eedd77"]
      ]))
    for palette in [TerminalPalette.light, .dark, faint] {
      let screen = try TerminalGrid(.init(columns: 24, rows: 8), palette: palette).screen()
      XCTAssertEqual(tint(screen.foreground), palette.foreground)
      XCTAssertEqual(tint(screen.selectionBackground), palette.selection.over(palette.background))
      XCTAssertGreaterThanOrEqual(
        tint(screen.selectionForeground).contrast(with: tint(screen.selectionBackground)),
        palette.minimumContrast)
    }
    let light = try TerminalGrid(.init(columns: 24, rows: 8), palette: .light).screen()
    XCTAssertEqual(tint(light.selectionBackground).hex, "#accef7")
    XCTAssertEqual(light.selectionForeground, light.foreground)
  }

  /// `OSC 10` and `OSC 11`. Editors and theme scripts use them.
  func testTheSelectionIsMixedFromTheColoursAProgramChose() throws {
    let grid = try TerminalGrid(.init(columns: 24, rows: 8), palette: .dark)
    grid.write(Data("\u{1b}]10;#fdf6e3\u{7}\u{1b}]11;#002b36\u{7}".utf8))
    let screen = try grid.screen()
    XCTAssertEqual(tint(screen.foreground).hex, "#fdf6e3")
    XCTAssertEqual(tint(screen.background).hex, "#002b36")
    XCTAssertEqual(
      tint(screen.selectionBackground), TerminalPalette.dark.selection.over(tint(screen.background)))
    XCTAssertEqual(screen.selectionForeground, screen.foreground)
  }

  func testAProgramHearsWhetherTheTerminalIsLightOrDark() throws {
    let grid = try TerminalGrid(.init(columns: 24, rows: 8))
    let ask = Data("\u{1b}[?996n".utf8)
    XCTAssertEqual(String(decoding: grid.writeLive(ask), as: UTF8.self), "\u{1b}[?997;1n")
    grid.write(Data("\u{1b}[?2031h".utf8))
    XCTAssertEqual(String(decoding: grid.use(.light), as: UTF8.self), "\u{1b}[?997;2n")
    XCTAssertEqual(String(decoding: grid.writeLive(ask), as: UTF8.self), "\u{1b}[?997;2n")
    // The same mode in other colours is no news.
    let theme = TerminalPalette(["mode": "light", "theme": ["background": "#fafafa"]])
    XCTAssertTrue(try grid.use(XCTUnwrap(theme)).isEmpty)
    XCTAssertEqual(tint(try grid.screen().background).hex, "#fafafa")
    grid.write(Data("\u{1b}[?2031l".utf8))
    XCTAssertTrue(grid.use(.dark).isEmpty)
  }

  func testAReplacementSnapshotKeepsTheColours() async throws {
    let decoder = TerminalDecoder(stream: 3)
    _ = try await decoder.use(.light)
    let start: JSONValue = ["cols": 20, "rows": 4]
    _ = try await decoder.consume(
      .init(opcode: .snapshotStart, streamID: 3, payload: start.encodeToData()))
    _ = try await decoder.consume(.init(opcode: .snapshotChunk, streamID: 3, payload: Data("hi".utf8)))
    _ = try await decoder.consume(.init(opcode: .snapshotEnd, streamID: 3, payload: Data()))
    let screen = try await decoder.screen()
    XCTAssertEqual(screen.map { tint($0.background) }, TerminalPalette.light.background)
  }

  private func tint(_ color: TerminalColor) -> TerminalTint { color.tint }
}
