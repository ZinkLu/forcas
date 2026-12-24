import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import ForcasChatUI

/// The chat of the small panel at the notch.
@MainActor
final class CompactChatTests: XCTestCase {
  private func item(_ id: String, _ body: JSONValue) throws -> OrcaChatItem {
    try XCTUnwrap(
      OrcaChatItem.parse(["itemId": .string(id), "body": body, "sequence": 1, "observedAt": 1000]))
  }

  private func message(_ id: String, _ text: String, role: String = "assistant") throws -> OrcaChatItem {
    try item(
      id, ["kind": "message", "role": .string(role), "blocks": [["type": "text", "text": .string(text)]]])
  }

  private func tool(_ id: String, _ name: String, _ state: String) throws -> OrcaChatItem {
    try item(id, ["kind": "tool-call", "name": .string(name), "state": .string(state)])
  }

  private func conversation() throws -> [OrcaChatItem] {
    try [
      message("ask", "Check it", role: "user"), tool("a", "Read", "completed"),
      tool("b", "Bash", "failed"), message("answer", "Done.")
    ].flatMap(\.fragments)
  }

  // MARK: - Strips

  func testStepsFoldIntoOneRowInTheOrderOfTheChatPage() throws {
    let items = try conversation()
    let segments = ActivitySegment.segments(items, working: false)
    let rows = items.map { ChatRow(item: $0) }
    let list = ActivityRows(segments, rows: rows, turn: .init(), heads: [:], callbacks: .init())
    XCTAssertEqual(list.rows.map(\.id), ["ask", "stack:a", "answer"])
    XCTAssertEqual(list.stacks["stack:a"]?.steps.map(\.kind), [.read, .run])
    let page = CanvasProjection(
      .init(
        segments: segments, rows: rows, turn: .init(), heads: [:], queue: .init([], transcript: true),
        queueActions: .init(), callbacks: .init()))
    XCTAssertEqual(page.rows.map(\.id), list.rows.map(\.id))
  }

  func testWorkersThatWaitShareOneLine() throws {
    let mira = try WorkerFixtures.approval("a")
    let atlas = try WorkerFixtures.approval("b", name: "Atlas")
    let noah = try WorkerFixtures.approval("c", name: "Noah")
    XCTAssertEqual(CompactApprovals.title([mira]), "Mira · 1 approval")
    XCTAssertEqual(CompactApprovals.title([mira, mira]), "Mira · 2 approvals")
    XCTAssertEqual(CompactApprovals.title([mira, atlas]), "Mira and Atlas · 2 approvals")
    XCTAssertEqual(CompactApprovals.title([mira, atlas, noah]), "Mira and 2 others · 3 approvals")
  }
}
