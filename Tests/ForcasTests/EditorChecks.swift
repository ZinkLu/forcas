import AppKit
import ForcasCore
import OrcaProtocol
import SwiftUI
import WebKit
import XCTest

@testable import Forcas

extension OffscreenTests {
  @MainActor
  static func inspect(_ web: WKWebView, _ command: String) async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      web.evaluateJavaScript(command) { value, error in
        if let error {
          continuation.resume(throwing: error)
        } else if let result = value as? String {
          continuation.resume(returning: result)
        } else {
          continuation.resume(throwing: OrcaFileProblem.unavailable)
        }
      }
    }
  }

  @MainActor
  static func checkEditor(_ web: WKWebView, scheme: ColorScheme) async throws {
    let bridge = try XCTUnwrap(web.navigationDelegate as? EditorBridge)
    for _ in 0..<80 where bridge.presented == nil { try await Task.sleep(for: .milliseconds(50)) }
    XCTAssertNotNil(bridge.presented)
    XCTAssertTrue(web.url?.isFileURL == true)
    XCTAssertEqual(web.url?.lastPathComponent, "index.html")
    let check = #"""
      (() => {
        const all = q => Array.from(document.querySelectorAll(q))
        const boxes = selector => all(selector).filter(node=>getComputedStyle(node).visibility!=='hidden')
          .map(node=>[node.getBoundingClientRect().top,node.getBoundingClientRect().width,node.getBoundingClientRect().height])
        const lines = all('.cm-content .cm-line')
        return JSON.stringify({
          theme:document.documentElement.dataset.theme,
          code:lines.map(line=>line.textContent).join('\n'),
          lines:boxes('.cm-content .cm-line'),
          numbers:boxes('.cm-lineNumbers .cm-gutterElement'),
          markers:boxes('.cm-stripes .cm-gutterElement.added, .cm-stripes .cm-gutterElement.modified'),
          clearLines:lines.every(el=>getComputedStyle(el).backgroundColor==='rgba(0, 0, 0, 0)'),
          offline:all('script').every(el=>el.src.startsWith('file:')),
          editable:document.querySelector('.cm-content').isContentEditable
        })
      })()
      """#
    let result = try await inspect(web, check)
    let raw = try JSONValue.decode(from: result)
    XCTAssertEqual(raw["theme"]?.stringValue, scheme == .dark ? "dark" : "light")
    XCTAssertTrue(raw["code"]?.stringValue?.contains("var latestAgent:") == true)
    XCTAssertFalse(raw["code"]?.stringValue?.contains("var project: Project?") == true)
    XCTAssertEqual(raw["clearLines"], true)
    XCTAssertEqual(raw["offline"], true)
    XCTAssertEqual(raw["editable"], true)
    let lines = try XCTUnwrap(raw["lines"]?.arrayValue)
    let numbers = try XCTUnwrap(raw["numbers"]?.arrayValue)
    let markers = try XCTUnwrap(raw["markers"]?.arrayValue)
    XCTAssertEqual(lines.count, 16)
    XCTAssertEqual(numbers.count, lines.count)
    XCTAssertEqual(markers.count, 4)
    func coordinate(_ entries: [JSONValue], _ column: Int) -> [Int] {
      entries.compactMap { value in
        value.arrayValue.flatMap { $0.indices.contains(column) ? $0[column].intValue : nil }
      }
    }
    XCTAssertEqual(coordinate(numbers, 0), coordinate(lines, 0))
    XCTAssertEqual(coordinate(lines, 2), Array(repeating: 24, count: 16))
    XCTAssertEqual(coordinate(markers, 0), Array(coordinate(lines, 0).dropFirst(5).prefix(4)))
    XCTAssertEqual(coordinate(markers, 1), [2, 2, 2, 2])
    XCTAssertEqual(coordinate(markers, 2), [24, 24, 24, 24])
  }
}
