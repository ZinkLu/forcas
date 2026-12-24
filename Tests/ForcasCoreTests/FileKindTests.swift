import Foundation
import XCTest

@testable import ForcasCore

final class FileKindTests: XCTestCase {
  func testTheNameDecidesTheIcon() {
    let expected: [String: FileKind] = [
      "App.swift": .swift, "a.ts": .typescript, "a.d.ts": .typescript, "View.TSX": .react,
      "a.mjs": .javascript, "package.json": .json, "README.md": .markdown, "pill.elyx": .elyx,
      "run.sh": .shell, "Makefile": .shell, "main.py": .code, "ci.yml": .config, ".env": .config,
      "Cargo.lock": .config, "a.svg": .image, "a.pdf": .pdf, "a.mov": .video, "a.m4a": .audio,
      "a.tar.gz": .archive, "LICENSE": .text, "LICENSE.md": .markdown, "log.txt": .text, "swift": .unknown,
      "a.": .unknown, "": .unknown, ".gitignore": .unknown
    ]
    for (name, kind) in expected { XCTAssertEqual(FileKind(name: name), kind, name) }
    XCTAssertEqual(FileKind.typescript.icon, "file-type-typescript")
  }

  // MARK: - Rows

  private func rows() -> FileRows {
    FileRows(
      [("a", true), ("a/b", true), ("a/b/c.md", false), ("a/d.md", false), ("ab", true), ("e.md", false)]
        .map { path, isFolder in
          WorkspaceFile(
            components: path.split(separator: "/").map(String.init), isDirectory: isFolder, canOpen: true)
        })
  }

  func testAPlaceInTheListIsARow() {
    let rows = rows()
    XCTAssertNil(rows.index(at: 7))
    XCTAssertEqual(rows.index(at: 8), 0)
    XCTAssertEqual(rows.index(at: 31.5), 0)
    XCTAssertEqual(rows.index(at: 32), 1)
    XCTAssertEqual(rows.index(at: 8 + 6 * 24 - 1), 5)
    XCTAssertNil(rows.index(at: 8 + 6 * 24))
    XCTAssertNil(FileRows([]).index(at: 20))
  }

  func testAFileStandsForItsFolder() {
    let rows = rows()
    func folder(_ row: Int) -> [String] { rows.folder(at: 8 + 24 * CGFloat(row) + 12) }
    XCTAssertEqual(folder(0), ["a"])
    XCTAssertEqual(folder(2), ["a", "b"])
    XCTAssertEqual(folder(3), ["a"])
    XCTAssertEqual(folder(5), [])
    XCTAssertEqual(folder(40), [], "the space below is the root")
    XCTAssertEqual(rows.span(of: ["a"]), 0..<4)
    XCTAssertEqual(rows.span(of: ["a", "b"]), 1..<3)
    XCTAssertEqual(rows.span(of: ["ab"]), 4..<5)
    XCTAssertEqual(rows.span(of: []), 0..<6)
    XCTAssertEqual(rows.span(of: ["gone"]).count, 0)
  }
}
