import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class TerminalSearchTests: XCTestCase {
  private func seed(_ text: String) async throws -> TerminalDecoder {
    let decoder = TerminalDecoder(stream: 4)
    let viewport = TerminalViewport(columns: 20, rows: 8)
    _ = try await decoder.consume(
      .init(opcode: .snapshotStart, streamID: 4, payload: viewport.json.encodeToData()))
    _ = try await decoder.consume(.init(opcode: .snapshotChunk, streamID: 4, payload: Data(text.utf8)))
    _ = try await decoder.consume(.init(opcode: .snapshotEnd, streamID: 4))
    return decoder
  }

  func testHistorySearchHighlightsAllVisibleMatchesAndCyclesThroughScrollback() async throws {
    let decoder = try await seed("onE\r\n" + String(repeating: "empty\r\n", count: 80) + "one ONE")
    let initial = try await decoder.find("one")
    let results = try XCTUnwrap(initial?.matches)
    XCTAssertEqual(results.count, 3)
    XCTAssertEqual(results.position, 1)
    XCTAssertEqual(results.visible.count, 2)
    XCTAssertEqual(results.current?.start, .init(column: 4, row: 81))
    XCTAssertTrue(initial?.atBottom == true)
    let second = try await decoder.find("one", step: .older)
    XCTAssertEqual(second?.matches?.position, 2)
    XCTAssertEqual(second?.matches?.current?.start.column, 0)
    let third = try await decoder.find("one", step: .older)
    XCTAssertEqual(third?.matches?.position, 3)
    XCTAssertEqual(third?.matches?.current?.start.row, 0)
    XCTAssertEqual(third?.scrollOffset, 0)
    XCTAssertEqual(third?.matches?.visible.count, 1)
    let newest = try await decoder.find("one", step: .older)
    XCTAssertEqual(newest?.matches?.position, 1)
    let oldest = try await decoder.find("one", step: .newer)
    XCTAssertEqual(oldest?.matches?.position, 3)
    let reset = try await decoder.find("")
    XCTAssertNil(reset?.matches)
  }

  func testSearchMatchesSoftWrapsWideTextAndRefreshesOnOutputAndAltScreen() async throws {
    let decoder = try await seed("123456789012345678界abc\r\n🦊中文")
    let wrapped = try await decoder.find("界abc")
    XCTAssertEqual(wrapped?.matches?.current?.start, .init(column: 18, row: 0))
    XCTAssertEqual(wrapped?.matches?.current?.end, .init(column: 2, row: 1))
    let wide = try await decoder.find("中文")
    XCTAssertEqual(wide?.matches?.count, 1)
    XCTAssertEqual(wide?.matches?.current?.start.column, 2)
    XCTAssertEqual(wide?.matches?.current?.end.column, 5)
    let missing = try await decoder.find("swift")
    XCTAssertEqual(missing?.matches?.count, 0)
    XCTAssertEqual(missing?.matches?.position, 0)
    func send(_ text: String) async throws -> TerminalMatches? {
      _ = try await decoder.consume(.init(opcode: .output, streamID: 4, payload: Data(text.utf8)))
      return try await decoder.screen()?.matches
    }
    let first = try await send("\r\nswift")
    XCTAssertEqual(first?.position, 1)
    XCTAssertEqual(first?.visible.count, 1)
    let alt = try await send("\u{1b}[?1049h\u{1b}[Hswift swift")
    XCTAssertEqual(alt?.count, 2)
    let primary = try await send("\u{1b}[?1049l")
    XCTAssertEqual(primary?.count, 1)
  }
}
