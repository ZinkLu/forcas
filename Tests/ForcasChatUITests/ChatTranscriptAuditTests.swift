import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasChatUI

final class ChatTranscriptAuditTests: XCTestCase {
  func testDirectiveLimitAcrossFragmentsAndFenceIsolation() {
    let visual = #"::orca-visual{file="plot.html"}"#
    let hook = #"::orca-webhook{hook="wh_0123456789ABCDEF"}"#
    let idea = #"::orca-idea{text="Review the delta"}"#
    let seven = Array(repeating: visual, count: 7).joined(separator: "\n")
    let input = seven + "\n" + hook + "\n" + hook
    XCTAssertEqual(ChatMarkdown.mountedCount(input), 8)
    let items = [seven, hook + "\n" + hook].enumerated().map { offset, source in
      ChatRow(
        item: .init(
          itemId: String(offset), sequence: 2, kind: .assistantMessage(text: source, isStreaming: false),
          origin: "same"))
    }
    XCTAssertEqual(ChatRow.sections(items).map(\.directiveLimit), [8, 1])
    XCTAssertEqual(ChatMarkdown.idea(idea), "Review the delta")
    XCTAssertNil(ChatMarkdown.directive(idea))
    let fenced = "```\n" + hook + "\n" + visual + "\n```"
    XCTAssertEqual(ChatMarkdown.mountedCount(fenced), 0)
  }

  func testStoppedToolsNeverClaimSuccessOrFailure() throws {
    for state in ["cancelled", "interrupted", "stopped"] {
      let item = try XCTUnwrap(
        OrcaChatItem.parse([
          "itemId": "call",
          "body": ["kind": "tool-call", "name": "Bash", "state": .string(state), "exitCode": 130]
        ]))
      XCTAssertEqual(item.toolStatus, .stopped)
    }
  }
}
