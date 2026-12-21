import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import ForcasChatUI

extension AgentFixtures {
  static func queued(
    _ id: String, body: JSONValue = mail(), paused: Bool = false, state: JSONValue = "waiting"
  )
    throws -> OrcaQueueCard
  {
    try XCTUnwrap(
      OrcaQueueCard([
        "messageId": .string(id), "body": body, "position": 0, "state": state, "paused": .bool(paused)
      ]))
  }
}

final class WaitingAgentMailTests: XCTestCase {
  @MainActor
  func testQueuePresentationSeparatesOnlyLiveMailAndReturnsTheEditedCard() throws {
    let mail = try AgentFixtures.queued("mail")
    let other = try AgentFixtures.queued("other")
    let paused = try AgentFixtures.queued("pause", paused: true)
    let returned = try AgentFixtures.queued("return", state: "returned")
    let person = try AgentFixtures.queued(
      "person",
      body: [
        "kind": "message", "role": "user", "blocks": [["type": "text", "text": "Notes"]]
      ])
    let all = [mail, paused, person, other, returned]
    let standard = QueuePresentation(all, transcript: true)
    XCTAssertEqual(standard.mail, [mail, other])
    XCTAssertEqual(standard.composer, [paused, person, returned])
    XCTAssertEqual(QueuePresentation(all, transcript: false).composer, all)
    let editing = QueuePresentation(all, editing: "mail", transcript: true)
    XCTAssertEqual(editing.mail, [other])
    XCTAssertEqual(editing.composer, [mail, paused, person, returned])
    let row = try XCTUnwrap(WaitingAgentMail.preview(mail))
    XCTAssertEqual(row.item.observedAt, 0)
    XCTAssertEqual(AgentMessagePart.parts(row.item, workers: []).first?.report, "d")
    let scope = UUID()
    XCTAssertNil(QueueDrag(scope: scope, message: mail.id).source(in: all, scope: scope, target: person))
    XCTAssertNil(QueueDrag(scope: scope, message: person.id).source(in: all, scope: scope, target: mail))
  }
}

extension ChatStreamPolishTests {
  @MainActor
  func testRenderQueuedAgentMail() async throws {
    guard let folder = ProcessInfo.processInfo.environment["FORCAS_CHAT_STREAM_RENDER_DIR"] else { return }
    _ = NSApplication.shared
    let directory = URL(fileURLWithPath: folder, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let card = try AgentFixtures.queued("mail")
    var actions = QueueActions()
    actions.sendable = { _ in true }
    actions.editable = { _ in true }
    actions.removable = { _ in true }
    actions.resume = {}
    for scheme in [ColorScheme.light, .dark] {
      try await capture("queued-mail", scheme: scheme, in: directory) {
        WaitingAgentMail(
          card: card, turn: .init(working: true), actions: actions,
          callbacks: WorkerFixtures.callbacks(), resume: true)
      }
    }
  }
}
