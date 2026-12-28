import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

extension WorkerFeedTests {
  func testOnlyTheSelectedCardCanSteerAndFingerprintConflictsRefreshOnce() async throws {
    let client = MockWebSocketTransport()
    let store = connected(client)
    let draft = store.activeDraft
    store.liveTurn.working = true
    draft.followUps = OrcaFollowUps(
      agent: "codex", inventory: ["agents": [["agent": "codex", "capabilities": ["steering": "inject"]]]],
      capabilities: .init(status: [
        "capabilities": [
          "agent-session.queued-messages.v2", "agent-session.queued-message-send-fingerprint.v1"
        ]
      ]))
    draft.followUpEpoch = store.connectionID
    draft.followUpAgent = store.followUpAgent
    let body: JSONValue = ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "Shown"]]]
    let first: JSONValue = ["messageId": "a", "position": 0, "state": "waiting", "body": body]
    let second: JSONValue = ["messageId": "b", "position": 1, "state": "waiting", "body": body]
    func publish(_ next: JSONValue, submissions: JSONValue = .null) {
      draft.queue.publish(
        ["queuedMessages": .array([first, second]), "nextQueuedMessageId": next],
        submissions: submissions)
    }
    for target: JSONValue in [.null, "missing"] {
      publish(target)
      XCTAssertNil(draft.queue.nextCard)
      await store.steerHead(in: draft)
    }
    publish(
      "b",
      submissions: [
        "submissions": [
          ["clientMessageId": "c", "queuedMessageId": "b", "dispatchState": "accepted"]
        ]
      ])
    XCTAssertEqual(draft.queue.cards.map(\.id), ["a"])
    XCTAssertNil(draft.queue.nextCard)
    await store.steerHead(in: draft)
    publish(
      "b",
      submissions: [
        "submissions": [
          ["clientMessageId": "c", "queuedMessageId": "b", "dispatchState": "refused"]
        ]
      ])
    let selected = try XCTUnwrap(draft.queue.nextCard)
    XCTAssertEqual(selected.id, "b")
    let shown = draft.queue
    publish("a")
    await store.steerHead(in: draft, displayed: shown)
    publish("b")
    await store.steerHead(in: draft, displayed: shown)
    let held: JSONValue = ["messageId": "b", "position": 1, "state": "waiting", "body": body, "paused": true]
    draft.queue.publish(
      ["queuedMessages": .array([first, held]), "nextQueuedMessageId": "b"], submissions: .null)
    await store.steerHead(in: draft)
    await store.sendQueued(selected, in: draft)
    let before = await client.calls
    XCTAssertTrue(before.isEmpty)
    draft.queue.publish(["queuedMessages": .array([first, second])], submissions: .null)
    XCTAssertEqual(draft.queue.nextCard?.id, "a")
    publish("b")
    await client.on("agentSession.queuedMessageSend") { _ in
      [
        "ok": false,
        "refusal": [
          "code": "agent_session_operation_invalid",
          "message": "The queue changed. Check the latest messages and try again."
        ]
      ]
    }
    await client.on("agentSession.history") { _ in
      [
        "page": [
          "sessionId": "session_a", "fence": 1, "queuedMessages": .array([first]),
          "nextQueuedMessageId": .null
        ]
      ]
    }
    await store.steerHead(in: draft)
    let calls = await client.calls
    XCTAssertEqual(calls.map(\.method), ["agentSession.queuedMessageSend", "agentSession.history"])
    let params = try XCTUnwrap(calls.first?.params)
    let fingerprint = try XCTUnwrap(selected.fingerprint(session: "session_a"))
    XCTAssertEqual(params["messageId"], "b")
    XCTAssertEqual(params["expectedBodyFingerprint"], .string(fingerprint))
    let digest = CanonicalFingerprint.payloadFingerprint(
      method: "agentSession.queuedMessageSend",
      sessionId: "session_a", fields: ["messageId": "b", "expectedBodyFingerprint": .string(fingerprint)])
    XCTAssertEqual(params["envelope"]?["payloadFingerprint"], .string(digest))
    XCTAssertEqual(draft.queue.cards.map(\.id), ["a"])
    XCTAssertEqual(draft.actionError, OrcaChatAction.Failure.changed.localizedDescription)
  }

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
    XCTAssertNil(calls.first?.params?["expectedBodyFingerprint"])
    XCTAssertTrue(draft.queue.cards.isEmpty)
    XCTAssertEqual(draft.text, "Personal draft")
  }
}
