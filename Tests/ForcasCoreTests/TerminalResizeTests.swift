import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class TerminalResizeTests: XCTestCase {
  private let initial = TerminalViewport(columns: 80, rows: 24)
  private let retina = TerminalCellSize(width: 13, height: 32)
  private let single = TerminalCellSize(width: 7, height: 16)

  func testSizeQueriesUseBackingPixelsAndLive2048ReportsOnlyOnce() throws {
    let grid = try TerminalGrid(initial, cellSize: retina)
    let query = Data("\u{1b}[14t\u{1b}[16t\u{1b}[18t".utf8)
    XCTAssertEqual(
      String(decoding: grid.writeLive(query), as: UTF8.self),
      "\u{1b}[4;768;1040t\u{1b}[6;32;13t\u{1b}[8;24;80t")
    grid.write(Data("\u{1b}[?2048h".utf8))
    let size = TerminalViewport(columns: 100, rows: 32)
    let live = try grid.resizeLive(size, cellSize: retina)
    XCTAssertEqual(String(decoding: live, as: UTF8.self), "\u{1b}[48;32;100;1024;1300t")
    XCTAssertTrue(try grid.resizeLive(size, cellSize: retina).isEmpty)
    let scaleChange = try grid.resizeLive(size, cellSize: single)
    XCTAssertEqual(String(decoding: scaleChange, as: UTF8.self), "\u{1b}[48;32;100;512;700t")
    XCTAssertEqual(
      String(decoding: grid.writeLive(query), as: UTF8.self),
      "\u{1b}[4;512;700t\u{1b}[6;16;7t\u{1b}[8;32;100t")
  }

  func testPreviewSurvivesStaleEchoAndAcceptsAuthoritativeHostOrModeChange() async throws {
    let decoder = TerminalDecoder(stream: 2, cellSize: retina)
    func host(_ size: TerminalViewport, sequence: Int64, reason: String = "apply-layout") async throws {
      let layout: JSONValue = [
        "cols": .int(Int64(size.columns)), "rows": .int(Int64(size.rows)),
        "seq": .int(sequence), "reason": .string(reason)
      ]
      _ = try await decoder.consume(.init(opcode: .resized, streamID: 2, payload: layout.encodeToData()))
    }
    _ = try await decoder.consume(
      .init(opcode: .snapshotStart, streamID: 2, payload: initial.json.encodeToData()))
    _ = try await decoder.consume(.init(opcode: .snapshotEnd, streamID: 2))
    let medium = TerminalViewport(columns: 90, rows: 32)
    let final = TerminalViewport(columns: 101, rows: 36)
    _ = try await decoder.preview(medium, cellSize: retina)
    _ = try await decoder.preview(final, cellSize: retina)
    try await host(medium, sequence: 11)
    let preview = try await decoder.screen()
    XCTAssertEqual(preview?.viewport, final)
    try await host(final, sequence: 12)
    try await host(initial, sequence: 10)
    let latest = try await decoder.screen()
    XCTAssertEqual(latest?.viewport, final)
    try await host(medium, sequence: 13)
    let external = try await decoder.screen()
    XCTAssertEqual(external?.viewport, medium)
    _ = try await decoder.preview(final, cellSize: retina)
    try await host(medium, sequence: 14, reason: "mode-change")
    let mode = try await decoder.screen()
    XCTAssertEqual(mode?.viewport, medium)
  }

  func testResizeDuringSnapshotDoesNotEmitReportsOrDisturbSnapshotCoordinates() async throws {
    let decoder = TerminalDecoder(stream: 4)
    let target = TerminalViewport(columns: 50, rows: 20)
    _ = try await decoder.consume(
      .init(opcode: .snapshotStart, streamID: 4, payload: initial.json.encodeToData()))
    let bytes = Data("\u{1b}[?2048hhello\u{1b}[16t".utf8)
    let history = try await decoder.consume(.init(opcode: .snapshotChunk, streamID: 4, payload: bytes))
    XCTAssertTrue(history.replies.isEmpty)
    let preview = try await decoder.preview(target, cellSize: single)
    XCTAssertTrue(preview.replies.isEmpty)
    let commit = try await decoder.consume(.init(opcode: .snapshotEnd, streamID: 4))
    XCTAssertTrue(commit.replies.isEmpty)
    let screen = try await decoder.screen()
    XCTAssertEqual(screen?.viewport, target)
    XCTAssertTrue(screen?.visibleText.hasPrefix("hello") == true)
    let live = try await decoder.consume(
      .init(opcode: .output, streamID: 4, payload: Data("\u{1b}[16t".utf8)))
    XCTAssertEqual(String(decoding: live.replies, as: UTF8.self), "\u{1b}[6;16;7t")
  }
}
