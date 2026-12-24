import Foundation
import OrcaProtocol
import XCTest

@MainActor
final class StructuredChatTests: XCTestCase {
  private func reply(_ text: String, _ from: Int? = nil, tool: Bool = false) -> JSONValue {
    let visible: JSONValue = .string(from == nil ? text : "")
    let body: JSONValue =
      tool
      ? ["kind": "tool-call", "name": "bash", "state": "running", "output": ["head": visible]]
      : ["kind": "message", "role": "assistant", "blocks": [["type": "text", "text": visible]]]
    var item: [String: JSONValue] = ["itemId": tool ? "tool" : "reply", "body": body, "revision": 2]
    if let from { item["textAppend"] = ["text": .string(text), "from": .int(Int64(from))] }
    return .object(item)
  }

  private func batch(_ items: [JSONValue], removed: [JSONValue] = []) -> JSONValue {
    [
      "type": "batch",
      "batch": [
        "items": .array(items), "removedItemIds": .array(removed), "cursor": ["epoch": "a", "sequence": 2]
      ]
    ]
  }

  func testReadReconstructsRepeatedSameRevisionUTF16AndToolDeltasBeforeCoalescing() throws {
    var reader = OrcaLiveAppend(tools: true)
    let start = "图🔎e"
    let initial: JSONValue = [
      "type": "snapshot", "page": ["epoch": "a", "items": [reply(start), reply("A", tool: true)]]
    ]
    _ = try reader.read(initial)
    let frame = try reader.read(batch([reply("\u{301}", 4), reply("成", 5), reply("中", 1, tool: true)]))
    let items = try XCTUnwrap(frame["batch"]?["items"]?.arrayValue)
    XCTAssertEqual(OrcaChatItem.parse(items[1])?.kind, .assistantMessage(text: "图🔎é成", isStreaming: false))
    XCTAssertEqual(items[2]["body"]?["output"]?["head"]?.stringValue, "A中")
    XCTAssertNil(items[2]["textAppend"])
    XCTAssertThrowsError(try reader.read(batch([reply("stale", 1)])))
    _ = try reader.read(initial)
    XCTAssertThrowsError(try reader.read(batch([reply("stale", 4)], removed: ["reply"])))
    _ = try reader.read(initial)
    _ = try reader.read(["type": "reset", "page": ["epoch": "b", "items": []]])
    XCTAssertThrowsError(try reader.read(batch([reply("cross epoch", 4)])))
    var plain = OrcaLiveAppend(tools: false)
    _ = try plain.read(initial)
    XCTAssertThrowsError(try plain.read(batch([reply("not negotiated", 1, tool: true)])))
  }

  func testDeliveryFieldsAndReceiptsOnlyGrantProvenCapabilities() throws {
    XCTAssertNil(OrcaChatDelivery.steer.fields("继续")["delivery"])
    let queue = OrcaChatDelivery.queue.fields("继续")
    XCTAssertEqual(queue["delivery"], "queue-if-active")
    let params = OrcaChatMutation.parameters(
      method: "agentSession.send", session: "s", fence: 3, operation: "o", fields: queue)
    XCTAssertEqual(
      params["envelope"]?["payloadFingerprint"]?.stringValue,
      CanonicalFingerprint.payloadFingerprint(method: "agentSession.send", sessionId: "s", fields: queue))
    let flags = OrcaModelCapabilities(status: ["capabilities": ["agent-session.queued-messages.v2"]])
    let modes = OrcaFollowUps(
      agent: "a", inventory: ["agents": [["agent": "b", "capabilities": ["steering": "inject"]]]],
      capabilities: flags)
    XCTAssertFalse(modes.steer)
    XCTAssertTrue(modes.queue)
    XCTAssertNil(OrcaSendReceipt(["ok": true], operation: "o", text: "q"))
    let ack: JSONValue = [
      "ok": true,
      "value": ["clientMessageId": "o", "queued": ["messageId": "o", "state": "waiting", "position": 1]]
    ]
    XCTAssertNil(OrcaSendReceipt(ack, operation: "other", text: "q"))
    guard case .queued(let card) = OrcaSendReceipt(ack, operation: "o", text: "q") else { return XCTFail() }
    XCTAssertEqual(card.text, "q")
    XCTAssertFalse(card.steering)
    let handoff: JSONValue = [
      "value": [
        "clientMessageId": "o",
        "submission": ["clientMessageId": "new", "queuedMessageId": "o", "dispatchState": "accepted"]
      ]
    ]
    guard case .submission = OrcaSendReceipt(handoff, operation: "o", text: "q") else { return XCTFail() }
    XCTAssertTrue(
      try XCTUnwrap(OrcaSendRefusal(["ok": false, "refusal": ["code": "agent_session_operation_unknown"]]))
        .uncertain)
  }

  func testARefusalTellsTheMessageFromItsID() throws {
    let rewind = try XCTUnwrap(
      OrcaSendRefusal([
        "ok": false,
        "refusal": ["code": "agent_session_operation_unknown", "details": ["reason": "rewindUnconfirmed"]]
      ]))
    XCTAssertFalse(rewind.uncertain, "Orca wrote nothing")
    XCTAssertTrue(rewind.settlesEarlierTries)
    let spent: [JSONValue] = [
      ["code": "agent_session_operation_expired"], ["code": "agent_session_operation_conflict"],
      ["code": "agent_session_operation_invalid", "details": ["reason": "messageIdReused"]]
    ]
    for refusal in spent {
      let refused = try XCTUnwrap(OrcaSendRefusal(["ok": false, "refusal": refusal]))
      XCTAssertTrue(refused.idIsSpent, "\(refusal)")
      XCTAssertFalse(refused.uncertain, "\(refusal)")
      XCTAssertFalse(refused.settlesEarlierTries, "\(refusal)")
    }
    let full = try XCTUnwrap(
      OrcaSendRefusal([
        "ok": false,
        "refusal": ["code": "agent_session_operation_invalid", "details": ["reason": "queueFull"]]
      ]))
    XCTAssertFalse(full.idIsSpent)
    XCTAssertEqual(full.errorDescription, "The chat queue is full. Send it again in a moment.")
  }

  func testARejectedMessageSaysWhyAndWhatHelps() {
    func words(_ rejection: JSONValue, reason: JSONValue = .null, agent: String? = "codex") -> String {
      OrcaRejection(["rejection": rejection, "reason": reason], agent: agent).explanation
    }
    XCTAssertEqual(words(["kind": "notDelivered"]), "Your message didn’t reach the agent. Send it again.")
    XCTAssertEqual(words(["kind": "cancelled"]), "Delivery was cancelled.")
    XCTAssertEqual(
      words(["kind": "notSignedIn"]), "Sign in to the agent on this host. Then send it again.")
    let google = words(["kind": "notSignedIn"], agent: "antigravity")
    XCTAssertTrue(google.contains("couldn’t reach Google"), google)
    XCTAssertEqual(
      OrcaRejection(
        ["rejection": ["kind": "notSignedIn"], "targetSelection": ["agent": "antigravity"]], agent: "codex"
      ).explanation, google, "A message for another Agent names it")

    // Only what is meant for people is shown, never a marker or a provider's log.
    XCTAssertEqual(words(["kind": "new"], reason: "The disk is full."), "The disk is full.")
    XCTAssertEqual(
      words(["kind": "new"], reason: "provider_write_failed"), "Orca couldn’t deliver the message.")
    let limit: JSONValue = ["audience": "person", "text": "Usage limit\n reached"]
    XCTAssertEqual(
      words(["kind": "providerRejected", "detail": limit]),
      "The agent refused the message: Usage limit reached.")
    XCTAssertEqual(
      words(["kind": "providerRejected", "detail": ["audience": "log", "text": "panic: 0x0"]]),
      "The agent refused the message.")

    // The same start fails again until a setting changes.
    let final: JSONValue = ["kind": "startFailed", "startFinal": true]
    XCTAssertEqual(words(final), "The agent couldn’t start. Check the agent’s settings in Orca first.")
    XCTAssertEqual(words(final, reason: "Turn off sandbox mode."), "Turn off sandbox mode.")
  }

  func testEverySendNamesItsAgentAndOnlyOnHostsThatTakeIt() {
    let host = OrcaModelCapabilities(status: ["capabilities": ["agent-session.switch-provider.v2"]])
    let older = OrcaModelCapabilities(status: ["capabilities": ["agent-session.send-selection.v1"]])
    let unnamed: [(String?, OrcaModelCapabilities?)] = [
      ("codex", older), ("codex", nil), ("", host), (nil, host)
    ]
    for delivery in [OrcaChatDelivery.message, .queue, .steer] {
      let plain = delivery.fields("Hi")
      var fields = plain
      OrcaSendTarget.name(in: &fields, agent: "codex", capabilities: host)
      XCTAssertEqual(fields["targetSelection"], ["agent": "codex"])
      XCTAssertNil(fields["optionsAgent"])
      XCTAssertEqual(fields["delivery"], plain["delivery"])
      for (agent, flags) in unnamed {
        fields = plain
        OrcaSendTarget.name(in: &fields, agent: agent, capabilities: flags)
        XCTAssertEqual(fields, plain)
      }
    }
  }

  func testModelChoicesSayWhichAgentTheyWereMadeForAndSwitchesCarryTheirOwn() {
    let host = OrcaModelCapabilities(status: ["capabilities": ["agent-session.switch-provider.v2"]])
    for field in ["selection", "options"] {
      let picked: JSONValue = ["model": "gpt-5", "effort": "high"]
      var fields = OrcaChatDelivery.message.fields("Hi")
      fields[field] = picked
      let chosen = fields
      OrcaSendTarget.name(in: &fields, agent: "codex", capabilities: host)
      XCTAssertEqual(fields[field], picked)
      XCTAssertEqual(fields["optionsAgent"], "codex")
      XCTAssertEqual(fields["targetSelection"], ["agent": "codex"])

      fields = chosen
      let claude = OrcaChatTarget(agent: "claude", selection: .init(model: "sonnet", effort: "high"))
      OrcaSendTarget.name(in: &fields, agent: "codex", target: claude, capabilities: host)
      XCTAssertEqual(
        fields["targetSelection"],
        ["agent": "claude", "options": ["model": "sonnet", "effort": "high"]])
      XCTAssertNil(fields[field])
      XCTAssertNil(fields["optionsAgent"])

      // Choosing the current Agent again is not a switch, so its model stays where hosts expect it.
      fields = chosen
      OrcaSendTarget.name(
        in: &fields, agent: "codex", target: .init(agent: "codex", selection: .init(model: "other")),
        capabilities: host)
      XCTAssertEqual(fields["targetSelection"], ["agent": "codex"])
      XCTAssertEqual(fields[field], picked)
    }
  }

  func testAgentIsOnlyPublishedWhenTheHostNamedIt() throws {
    let named = try XCTUnwrap(OrcaSessionStatus.parse(["sessionId": "s", "agent": "codex"]))
    XCTAssertEqual(named.publishedAgent, "codex")
    let silent = try XCTUnwrap(OrcaSessionStatus.parse(["sessionId": "s"]))
    XCTAssertEqual(silent.agent, "claude")
    XCTAssertNil(silent.publishedAgent)
  }

  func testImageRoutesAreBoundedAndNeverOpenArbitraryURLs() throws {
    let local = OrcaWorkspace.Key(host: "local", worktree: "tree")
    func route(_ path: String) throws -> OrcaChatImageRead {
      try OrcaChatImageRead(.init(path: path), worktree: local, root: "/repo")
    }
    XCTAssertEqual(try route("/repo/icon.png"), .workspace(path: "/repo/icon.png", worktree: "tree"))
    for invalid in [
      "/repo/../secret.png", "/repo-copy/secret.png", "//server/share/icon.png", "/repo/unsafe.svg",
      "file:///repo/icon.png", "/repo/private.txt", "/repo/a.png\0.png"
    ] {
      XCTAssertThrowsError(try route(invalid))
    }
    XCTAssertThrowsError(
      try OrcaChatImageRead(
        .init(path: nil, url: "https://invalid.example/a.png"), worktree: local, root: "/repo"))
    XCTAssertThrowsError(
      try OrcaChatImageRead(
        .init(path: "/repo/icon.png"), worktree: .init(host: "ssh", worktree: "tree"), root: "/repo"))
    let saved = "/store/agent-session-attachments/68C4FC86-D946-49F6-B451-51A3BC2E3D63/photo.jpg"
    XCTAssertEqual(try route(saved), .stored(saved))
    XCTAssertThrowsError(try route("/store/agent-session-attachments/not-an-upload/id.png"))
  }

  func testOnlyTypedImageEventsCanRequestHostTemporaryImages() throws {
    let tree = OrcaWorkspace.Key(host: "local", worktree: "tree")
    for path in [
      "/private/tmp/proof/image.png", "/tmp/frame.png", "/private/var/folders/p0/x/T/chat.png",
      "/var/tmp/image.jpg", #"C:\Users\example\AppData\Local\Temp\frame.png"#
    ] {
      XCTAssertThrowsError(try OrcaChatImageRead(.init(path: path), worktree: tree, root: "/tree"))
      for origin in [OrcaChatImage.Origin.tool, .viewed, .generated, .assistant] {
        let image = OrcaChatImage(path: path, origin: origin)
        XCTAssertEqual(
          try OrcaChatImageRead(image, worktree: tree, root: "/tree"),
          .workspace(path: path, worktree: "tree"))
        XCTAssertThrowsError(
          try OrcaChatImageRead(image, worktree: .init(host: "ssh", worktree: "tree"), root: "/tree"))
        XCTAssertThrowsError(try OrcaChatImageRead(image, worktree: nil, root: nil))
      }
    }
    for path in [
      "/private/tmp-copy/bad.png", "/tmp/../private/bad.png", "/private/tmp/file.pdf", "/tmp/bad.svg",
      "/var/folders/user/dir/Other/private.png", "/tmp/not-an-image", "//net/tmp/file.png",
      "file:///private/tmp/image.png", "https://example.invalid/image.png", "/Users/example/other.png"
    ] {
      XCTAssertThrowsError(
        try OrcaChatImageRead(.init(path: path, origin: .viewed), worktree: tree, root: "/tree"))
    }
  }

  func testPagedReadPinsSnapshotAndRejectsFileChange() async throws {
    let route = OrcaChatImageRead.stored(
      "/store/agent-session-attachments/68C4FC86-D946-49F6-B451-51A3BC2E3D63/photo.jpg")
    let sample = try await route.read(from: ImageChunks(change: false), paged: true)
    XCTAssertEqual(sample, Data([1, 2, 3]))
    do {
      _ = try await route.read(from: ImageChunks(change: true), paged: true)
      XCTFail("Mixed attachment versions")
    } catch OrcaChatImageRead.Failure.changed {}
  }
}

private struct ImageChunks: OrcaUnaryRpcTransport {
  let change: Bool
  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) async throws
    -> JSONValue
  {
    if method == "agentSessionAttachment.read" {
      throw OrcaRpcError.rpcError(code: "too_large", message: "file_too_large")
    }
    guard method == "agentSessionAttachment.readTextChunk" else { throw OrcaRpcError.invalidResponse }
    let key = String(repeating: "a", count: 64)
    if params?["length"] == 1 {
      return ["size": 3, "snapshot": .string(key), "bytesRead": 1, "contentBase64": "AQ==", "eof": false]
    }
    guard params?["expectedSnapshot"]?.stringValue == key else { throw OrcaRpcError.invalidResponse }
    return [
      "size": 3, "snapshot": .string(change ? String(repeating: "b", count: 64) : key),
      "contentBase64": "AQID", "bytesRead": 3, "eof": true
    ]
  }
}
