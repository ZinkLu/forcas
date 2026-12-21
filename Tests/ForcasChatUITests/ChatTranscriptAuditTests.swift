import Foundation
import OrcaProtocol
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
      let run = ToolRun([item], working: false)
      XCTAssertTrue(run.stopped)
      XCTAssertFalse(run.failed)
      XCTAssertFalse(run.succeeded)
      XCTAssertTrue(ExecutionSummary([item]).title.contains("stopped"))
    }
  }

  func testDisclosureKeysAreStableAndSeparatedByKind() {
    XCTAssertEqual(DisclosureKey.reasoning("m"), "reasoning:m")
    XCTAssertEqual(DisclosureKey.run("m"), "run:m")
    XCTAssertEqual(DisclosureKey.user("m"), "user-message:m")
    let live = OrcaChatItem(
      itemId: "m", sequence: 1, revision: 1, kind: .reasoning(text: "x", isStreaming: true))
    let settled = OrcaChatItem(
      itemId: "m", sequence: 1, revision: 2, kind: .reasoning(text: "xy", isStreaming: false))
    let saved = [DisclosureKey.reasoning(live.id): true]
    XCTAssertEqual(saved[DisclosureKey.reasoning(settled.id)], true)
    XCTAssertNil(saved[DisclosureKey.run(settled.id)])
  }

  func testTopTriggerOnlyAfterReaderMotionAndStickyThresholds() {
    var state = TranscriptAnchor()
    func move(_ y: CGFloat, reader: Bool) {
      _ = state.observe(.init(x: 0, y: y, width: 400, height: 1100), height: 400, interacting: reader)
    }
    move(0, reader: false)
    XCTAssertFalse(state.nearTop)
    move(-700, reader: false)
    move(-696, reader: true)
    XCTAssertTrue(state.following)
    move(-652, reader: true)
    XCTAssertFalse(state.jump)
    move(-651, reader: true)
    XCTAssertTrue(state.jump)
    XCTAssertFalse(state.nearTop)
    move(-600, reader: true)
    XCTAssertTrue(state.nearTop)
    move(-700, reader: false)
    XCTAssertFalse(state.following)
    move(-680, reader: true)
    move(-696, reader: true)
    XCTAssertTrue(state.following)
    XCTAssertFalse(state.jump)
  }
}
