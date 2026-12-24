import AppKit
import Foundation
import OrcaProtocol
import SwiftUI
import XCTest

@testable import ForcasChatUI

final class ChatTranscriptAuditTests: XCTestCase {
  func testDirectiveLimitAcrossFragmentsAndAssistantCopy() {
    let visual = #"::orca-visual{file="plot.html"}"#
    let hook = #"::orca-webhook{hook="wh_0123456789ABCDEF"}"#
    let idea = #"::orca-idea{text="Review the delta"}"#
    let seven = Array(repeating: visual, count: 7).joined(separator: "\n")
    let input = seven + "\n" + hook + "\n" + hook
    XCTAssertEqual(ChatMarkdown.mountedCount(input), 8)
    XCTAssertEqual(ChatMarkdown.parse(input).last, .prose(hook))
    let items = [seven, hook + "\n" + hook].enumerated().map { offset, source in
      ChatRow(
        item: .init(
          itemId: String(offset), sequence: 2, kind: .assistantMessage(text: source, isStreaming: false),
          origin: "same"))
    }
    XCTAssertEqual(ChatRow.sections(items).map(\.directiveLimit), [8, 1])
    XCTAssertEqual(ChatMarkdown.parse(idea), [.list("•", "Review the delta")])
    let fenced = "```\n" + hook + "\n" + idea + "\n```"
    XCTAssertEqual(ChatMarkdown.parse(fenced), [.code(language: "", text: hook + "\n" + idea)])
    XCTAssertEqual(
      ChatMarkdown.copyText("  Hi\n\n" + input + "\n\n" + fenced + "\n" + idea),
      "  Hi\n\n" + fenced + "\n" + idea)
    XCTAssertEqual(
      ChatMarkdown.copyText("    " + visual + "\r\n" + hook + "\r\nKeep"), "    " + visual + "\nKeep")
    XCTAssertEqual(ChatMarkdown.parse(visual, assistant: false), [.prose(visual)])
  }

  func testStoppedToolsNeverClaimSuccessOrFailure() throws {
    for state in ["cancelled", "interrupted", "stopped"] {
      let item = try XCTUnwrap(
        OrcaChatItem.parse([
          "itemId": "call",
          "body": ["kind": "tool-call", "name": "Bash", "state": .string(state), "exitCode": 130]
        ]))
      XCTAssertTrue(ExecutionSummary([item]).title.contains("stopped"))
    }
  }

}
