import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

extension WorkerFeedTests {
  func testQueuedAgentMailUsesCurrentQueueOperationAndNeverResubmitsThePrompt() async throws {
    let client = MockWebSocketTransport()
    let store = connected(client)
    let draft = store.activeDraft
    let body: JSONValue = [
      "kind": "message", "role": "user", "blocks": [["type": "text", "text": "Results"]],
      "from": ["kind": "agent", "senders": [["name": "Atlas", "party": ["address": "dispatch:d"]]]]
    ]
    func publish(paused: Bool = false) {
      draft.queue.publish(
        [
          "queuedMessages": [
            [
              "messageId": "queued", "position": 0, "body": body, "state": "waiting", "paused": .bool(paused)
            ]
          ]
        ], submissions: .null)
    }
    publish()
    draft.text = "Personal draft"
    let mail = try XCTUnwrap(draft.queue.cards.first)
    XCTAssertFalse(store.canChange(mail))
    draft.followUps = OrcaFollowUps(
      agent: "codex",
      inventory: ["agents": [["agent": "codex", "capabilities": ["steering": "inject"]]]],
      capabilities: .init(status: [
        "capabilities": [
          "agent-session.queued-messages.v2", "agent-session.queued-message-edit.v1"
        ]
      ]))
    draft.followUpEpoch = store.connectionID
    draft.followUpAgent = store.followUpAgent
    XCTAssertTrue(store.canSendNow(mail))
    XCTAssertTrue(store.canChange(mail, edit: true))
    store.editQueued(mail, in: draft)
    let editor = try XCTUnwrap(draft.editor)
    XCTAssertEqual(editor.text, "Results")
    XCTAssertFalse(store.canSendNow(mail))
    store.endEditing(editor, in: draft)
    publish(paused: true)
    await store.removeQueued(mail, in: draft)
    await store.sendQueued(mail, in: draft)
    let stale = await client.calls
    XCTAssertTrue(stale.isEmpty)
    publish()
    await client.on("agentSession.queuedMessageSend") { _ in
      [
        "ok": true,
        "value": [
          "clientMessageId": "c",
          "submission": [
            "queuedMessageId": "queued", "clientMessageId": "c", "dispatchState": "accepted"
          ]
        ]
      ]
    }
    await client.on("agentSession.history") { _ in
      ["page": ["sessionId": "session_a", "fence": 1, "queuedMessages": []]]
    }
    store.liveTurn.working = true
    await store.steerHead(in: draft)
    XCTAssertTrue(draft.queue.cards.isEmpty)
    publish()
    await client.on("agentSession.queuedMessageDelete") { _ in
      ["ok": true, "value": ["messageId": "queued", "deleted": true]]
    }
    await store.removeQueued(mail, in: draft)
    let calls = await client.calls
    XCTAssertEqual(
      calls.map(\.method).filter { $0 != "agentSession.history" },
      ["agentSession.queuedMessageSend", "agentSession.queuedMessageDelete"])
    XCTAssertEqual(calls.first?.params?["messageId"], "queued")
    XCTAssertNil(calls.first?.params?["body"])
    XCTAssertTrue(draft.queue.cards.isEmpty)
    XCTAssertEqual(draft.text, "Personal draft")
  }
}
