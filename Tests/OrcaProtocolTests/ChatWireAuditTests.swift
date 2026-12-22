import Foundation
import XCTest

@testable import OrcaProtocol

final class ChatWireAuditTests: XCTestCase {
  func testQuietEndingReplacesOnceAndUsesOnlyThreeStreamingSeparators() {
    let examples = [
      "A NO_REPLY NO_REPLY": "A NO_REPLY", "> NO_REPLY": ">", "- NO_REPLY": "-",
      "Use `NO_REPLY`": "Use", " 答复\n**NO_REPLY.**": " 答复", "XNO_REPLY": "XNO_REPLY",
      "a\u{85}NO_REPLY": "a\u{85}NO_REPLY", "a\rNO_REPLY": "a", "a\u{a0}NO_REPLY": "a"
    ]
    for (raw, shown) in examples { XCTAssertEqual(OrcaChatText.words(raw, streaming: false), shown) }
    for value in ["N", "NO", "NO_", "`NO_R", "**NO_REPLY.**"] {
      XCTAssertEqual(OrcaChatText.words("a\t" + value, streaming: true), "a")
    }
    for raw in ["a\rNO_R", "a\u{a0}NO_REPLY", "NO_R!", "NO_REPLY is literal", "***"] {
      XCTAssertEqual(OrcaChatText.words(raw, streaming: true), raw)
    }
  }

  func testSenderFieldsAndMixedBlocksSurviveProjection() throws {
    let raw: JSONValue = [
      "kind": "message", "role": "user", "origin": "connector", "sentAs": "goal",
      "typedBy": ["accountId": "opaque"], "from": ["name": "Contributor"], "botRequest": ["title": "Request"],
      "blocks": [
        ["type": "text", "text": "Keep", "presentation": "normal"], ["type": "image-ref", "path": "a"]
      ]
    ]
    let row = try XCTUnwrap(OrcaChatItem.parse(["itemId": "m", "body": raw]))
    XCTAssertEqual(row.detail.origin, "connector")
    XCTAssertEqual(row.detail.role, "user")
    XCTAssertEqual(row.detail.typedBy, raw["typedBy"])
    XCTAssertEqual(row.detail.from, raw["from"])
    XCTAssertEqual(row.detail.sentAs, "goal")
    XCTAssertEqual(row.detail.textBlocks.first?["presentation"], "normal")
    XCTAssertEqual(row.fragments.count, 3)
    XCTAssertTrue(OrcaChatDetail(["origin": "bot-created"]).automatic)
    XCTAssertTrue(OrcaChatDetail(["origin": "card-answer"]).automatic)
    XCTAssertFalse(OrcaChatDetail(["origin": "connector"]).automatic)
    XCTAssertNotNil(OrcaChatDetail(["kind": "status", "turnLifecycle": ["state": "completed"]]).lifecycle)
  }

  func testOnlyInRangeImageChipsOutsideCodeAndFileReferencesDisappear() {
    let raw =
      "[Image #1]\n\nAsk [Image #2] `[Image #1]` @\"file [Image #1]\" [Image #0] [Image #3]\n~~~\n[Image #1]\n~~~\n[Image #2]"
    let shown = "Ask  `[Image #1]` @\"file [Image #1]\" [Image #0] [Image #3]\n~~~\n[Image #1]\n~~~"
    XCTAssertEqual(OrcaChatText.withoutSentImagePromptMarkers(raw, count: 2), shown)
    XCTAssertEqual(OrcaChatText.withoutSentImagePromptMarkers(raw, count: 0), raw)
    let code = "```swift\n[Image #1]\n```\n[Image #1]"
    XCTAssertEqual(OrcaChatText.withoutSentImagePromptMarkers(code, count: 1), "```swift\n[Image #1]\n```")
    let body: JSONValue = [
      "kind": "message", "role": "user",
      "blocks": [["type": "text", "text": "[Image #1] inspect"], ["type": "image-ref", "path": "a"]]
    ]
    XCTAssertEqual(OrcaChatBlock.parse(body, id: "row").first?.kind, .userMessage(text: "inspect"))
  }

  func testProviderFallbackRequiresTypedExactFrame() {
    var fields: [String: JSONValue] = [
      "text": "codex · idle", "providerFrame": ["provider": "codex", "kind": "idle"]
    ]
    XCTAssertTrue(OrcaChatText.isWordlessProviderFrame(.object(fields)))
    for key in ["tone", "presentation", "failure"] {
      fields[key] = "warning"
      XCTAssertFalse(OrcaChatText.isWordlessProviderFrame(.object(fields)))
      fields[key] = nil
    }
    XCTAssertFalse(
      OrcaChatText.isWordlessProviderFrame([
        "text": "codex · request:x", "providerFrame": ["provider": "codex", "kind": "request:x"]
      ]))
    XCTAssertFalse(
      OrcaChatText.isWordlessProviderFrame([
        "text": "claude · message:system:local_command_output",
        "providerFrame": ["provider": "claude", "kind": "message:system:local_command_output"]
      ]))
    XCTAssertFalse(OrcaChatText.isWordlessProviderFrame(["text": "codex · idle"]))
  }

  func testApprovalSubjectsValidateSchemeAndRequireHostButAllowDecline() {
    for address in ["javascript:alert(1)", "https:///no-host", "file:///tmp/a", "mailto:foo", "not-a-url"] {
      let subject = OrcaChatDetail(["subject": ["kind": "url", "url": .string(address)]]).subject
      XCTAssertFalse(subject.allows("open"), address)
      XCTAssertTrue(subject.allows("decline"))
      XCTAssertFalse(subject.allows("allow_once"))
    }
    XCTAssertEqual(
      OrcaChatDetail(["subject": ["kind": "plan", "text": "Review", "filePath": "plan.md"]]).subject,
      .plan(text: "Review", file: "plan.md"))
    XCTAssertFalse(OrcaChatDetail(["subject": ["kind": "future"]]).subject.allows("allow_once"))
  }

  func testReorderFieldsAndCommandReceiptsAreStrict() throws {
    for after in [false, true] {
      let move = OrcaChatAction.move(id: "a", anchor: "b", after: after)
      XCTAssertEqual(move.method, "agentSession.queuedMessageMove")
      XCTAssertEqual(move.fields, ["messageId": "a", after ? "afterMessageId" : "beforeMessageId": "b"])
      XCTAssertEqual(
        try move.read(["ok": true, "value": ["messageId": "a", "status": "moved"]], operation: "op"), .updated
      )
      XCTAssertThrowsError(
        try move.read(["ok": true, "value": ["messageId": "a", "status": "stale"]], operation: "op"))
    }
    XCTAssertEqual(OrcaChatAction.clear.fields, ["command": "clear"])
    XCTAssertThrowsError(
      try OrcaChatAction.clear.read(
        ["ok": true, "value": ["command": "clear", "state": "unknown"]], operation: "op"))
  }

  func testReportedContextAndUnseenRemainIndependent() throws {
    let options = OrcaComposerOptions([
      "threadGoal": ["current": ["objective": "Ship"]],
      "contextUsage": [
        "current": [
          "used": [
            "kind": "report", "windowTokens": 1000, "usedTokens": 122,
            "categories": [["name": "Messages", "tokens": 122, "deferred": true]]
          ]
        ]
      ]
    ])
    XCTAssertEqual(
      options.context?.usage,
      .init(
        percent: 12, tokens: 122, window: 1000,
        categories: [.init(name: "Messages", tokens: 122, deferred: true)]))
    XCTAssertTrue(options.hostGoal)
    let row = try XCTUnwrap(OrcaBotChatRow.parse(["id": "root", "liveSessionId": "live", "unseen": true]))
    XCTAssertEqual(row.sessionID, "live")
    XCTAssertFalse(row.unread)
    XCTAssertTrue(row.unseen)
  }
}
