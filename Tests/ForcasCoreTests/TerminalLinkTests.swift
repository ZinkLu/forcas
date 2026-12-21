import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class TerminalLinkTests: XCTestCase {
  func testOSC8AndPlainURLsCoverWideCellsSoftWrapsAndPunctuation() throws {
    let grid = try TerminalGrid(.init(columns: 20, rows: 8))
    grid.write(Data("\u{1b}]8;id=x;https://example.org/id\u{1b}\\点这里\u{1b}]8;;\u{1b}\\\r\n".utf8))
    let explicit = try XCTUnwrap(grid.link(at: .init(column: 3, row: 0)))
    XCTAssertEqual(explicit.range.start, .init(column: 0, row: 0))
    XCTAssertEqual(explicit.range.end, .init(column: 5, row: 0))
    XCTAssertTrue(explicit.explicit)
    XCTAssertEqual(
      explicit.resolve(local: false, directory: nil)?.url.absoluteString, "https://example.org/id")
    grid.write(Data("🦊 see (https://example.org/a_(b)?x=2).".utf8))
    let plain = try XCTUnwrap(grid.link(at: .init(column: 4, row: 2)))
    XCTAssertFalse(plain.explicit)
    XCTAssertEqual(plain.text, "https://example.org/a_(b)?x=2")
    XCTAssertEqual(plain.range.start, .init(column: 8, row: 1))
    XCTAssertEqual(plain.range.end.row, 2)
    XCTAssertEqual(plain.resolve(local: false, directory: nil)?.url.absoluteString, plain.text)
  }

  func testSnapshotLinksAreExclusiveTrackedAndInvalidatedByReplacementText() throws {
    let metadata = TerminalMetadata([
      "oscLinks": [
        ["row": 0, "startCol": 2, "endCol": 6, "uri": "https://example.org/"],
        ["row": -1, "startCol": 0, "endCol": 8, "uri": "https://bad.invalid/"],
        ["row": 0, "startCol": 6, "endCol": 6, "uri": "file:///etc/"],
        ["row": 0, "startCol": 1024, "endCol": 1200, "uri": "file:///tmp/"]
      ]
    ])
    XCTAssertEqual(metadata.links.count, 1)
    let grid = try TerminalGrid(.init(columns: 20, rows: 8))
    grid.write(Data("  docs  ".utf8))
    try grid.apply(metadata, from: .snapshot)
    let inside = TerminalCell(column: 5, row: 0)
    XCTAssertTrue(grid.link(at: inside)?.explicit == true)
    XCTAssertNil(grid.link(at: .init(column: 6, row: 0)))
    try grid.resize(.init(columns: 48, rows: 8))
    XCTAssertEqual(grid.link(at: inside)?.text, "https://example.org/")
    grid.write(Data("\r  edit".utf8))
    XCTAssertFalse(grid.link(at: inside)?.explicit == true)
    grid.write(Data("\u{1b}c  docs".utf8))
    XCTAssertTrue(grid.savedLinks.isEmpty)
    XCTAssertFalse(grid.link(at: inside)?.explicit == true)
  }

  func testOnlyLocalFilesAndWebSchemesCanOpenAndExecutablesAreRevealed() throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "forcas-link-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "File Name.swift")
    try Data("Hello".utf8).write(to: file)
    let grid = try TerminalGrid(.init(columns: 64, rows: 8))
    grid.write(Data("🦊 \"./File Name.swift:4:7\"".utf8))
    let candidate = try XCTUnwrap(grid.link(at: .init(column: 10, row: 0)))
    XCTAssertEqual(candidate.text, "./File Name.swift:4:7")
    XCTAssertEqual(
      candidate.resolve(local: true, directory: root.path)?.url.path, file.resolvingSymlinksInPath().path)
    XCTAssertNil(candidate.resolve(local: false, directory: root.path))
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    XCTAssertTrue(candidate.resolve(local: true, directory: root.path)?.reveal == true)
    for uri in [
      "javascript:alert(1)", "file://remote/usr/bin/open", "data:text/html,foo",
      "ssh://other", "https://user:secret@example.org", "file:///tmp/%00"
    ] {
      let invalid = TerminalLinkCandidate(text: uri, range: candidate.range, explicit: true)
      XCTAssertNil(invalid.resolve(local: true, directory: root.path))
    }
  }

  func testSemanticPromptJumpMovesByCommandsNotLines() throws {
    let grid = try TerminalGrid(.init(columns: 64, rows: 8))
    for index in 0..<12 {
      grid.write(
        Data(
          "\u{1b}]133;A\u{7}$ \u{1b}]133;B\u{7}cmd-\(index)\r\n\u{1b}]133;C\u{7}a\r\nb\r\n\u{1b}]133;D;0\u{7}"
            .utf8))
    }
    let bottom = try grid.screen().scrollOffset
    grid.jumpToPrompt(-1)
    let prior = try grid.screen()
    XCTAssertLessThan(prior.scrollOffset, bottom)
    XCTAssertTrue(prior.visibleText.hasPrefix("$ cmd-"))
    grid.jumpToPrompt(-1)
    let older = try grid.screen()
    XCTAssertEqual(older.scrollOffset, prior.scrollOffset - 3)
    grid.jumpToPrompt(1)
    XCTAssertEqual(try grid.screen().scrollOffset, prior.scrollOffset)
  }
}
