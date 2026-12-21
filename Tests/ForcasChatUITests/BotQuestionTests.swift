import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import ForcasChatUI

extension ChatStreamPolishTests {
  private func question(_ id: JSONValue) throws -> ChatRow {
    try AgentFixtures.row(
      [
        "kind": "bot-item-note", "by": "bot", "noteId": "n",
        "entries": [
          [
            "uid": "u", "number": 13, "title": "Release", "status": "needs_you", "event": "commented",
            "text": "Comment", "question": ["id": id, "text": "Which target should I build?"]
          ]
        ]
      ], "question")
  }

  @MainActor
  func testQuestionRefreshIsScopedToQuestionCards() throws {
    var turn = ChatTurnIndicator()
    var callbacks = ChatCallbacks()
    callbacks.botQuestion = { _ in nil }
    let row = try question("e1")
    let ordinary = try AgentFixtures.start()
    let pending = ChatMessage(row: row, turn: turn, callbacks: callbacks)
    let other = ChatMessage(row: ordinary, turn: turn, callbacks: callbacks)
    turn.workerState.questionGeneration += 1
    XCTAssertNotEqual(pending, ChatMessage(row: row, turn: turn, callbacks: callbacks))
    XCTAssertEqual(other, ChatMessage(row: ordinary, turn: turn, callbacks: callbacks))
  }

  @MainActor
  func testRenderBotQuestions() async throws {
    guard let folder = ProcessInfo.processInfo.environment["FORCAS_CHAT_STREAM_RENDER_DIR"] else { return }
    _ = NSApplication.shared
    let directory = URL(fileURLWithPath: folder, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var callbacks = ChatCallbacks()
    callbacks.botQuestion = { _ in
      BotItemQuestionState(["uid": "u", "status": "needs_you", "waitingAsk": "e44", "lastEventId": "e44"])
    }
    let pending = try question("e44")
    let answered = try question("e40")
    for scheme in [ColorScheme.light, .dark] {
      try await capture("bot-questions", scheme: scheme, in: directory) {
        ChatMessage(row: pending, callbacks: callbacks)
        ChatMessage(row: answered, callbacks: callbacks)
      }
    }
  }
}
