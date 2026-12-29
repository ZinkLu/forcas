import Foundation
import OrcaProtocol
import XCTest

final class ChatProtocolTests: XCTestCase {
  func testClaudePickerRetainsSelectedAndSearchedAliasesWithoutChangingValidation() {
    let catalog = OrcaModelCatalog([
      "current": ["model": "old"],
      "models": [
        ["id": "old", "hidden": true, "legacy": true],
        ["id": "alias", "label": "Sonnet alias", "hidden": true],
        ["id": "previous", "isLegacy": true], ["id": "current"],
        ["id": "claude-3-5-sonnet"], ["id": "next", "legacy": false]
      ]
    ])
    XCTAssertEqual(
      catalog.pickerModels().map(\.id), ["current", "claude-3-5-sonnet", "next", "old", "previous"])
    XCTAssertEqual(catalog.pickerModels(selected: "alias").first?.id, "alias")
    XCTAssertEqual(catalog.pickerModels(matching: "SONNET").map(\.id), ["alias", "claude-3-5-sonnet", "old"])
    XCTAssertEqual(catalog.pickerModels(selected: "current", matching: "old").map(\.id), ["current", "old"])
    XCTAssertTrue(catalog.accepts(.init(model: "alias")))
  }

  func testCatalogOnlyOffersListedModelsWithTheirAdvertisedEfforts() throws {
    let raw: JSONValue = [
      "current": [
        "model": "missing", "effort": "old", "reportedModel": "a", "fastMode": true,
        "acceptedInputSources": ["fastMode": "user"]
      ],
      "models": [
        ["id": "a", "label": "A", "efforts": [["value": "low"], ["value": "high"]]],
        [
          "id": "b", "efforts": [["value": "medium"]], "supportsFastMode": false,
          "chatEfforts": [["value": "medium"], ["value": "persistent", "label": "Persistent"]]
        ],
        ["id": "b"], ["id": "old"], ["id": "\n"], ["id": "missing"]
      ], "listedModelIds": ["a", "b", "\n"]
    ]
    let catalog = OrcaModelCatalog(raw)
    XCTAssertEqual(catalog.models.map(\.id), ["a", "b"])
    XCTAssertEqual(catalog.reportedModel, "a")
    XCTAssertEqual(catalog.currentModel, "missing")
    XCTAssertFalse(catalog.accepts(.init(model: "missing")))
    XCTAssertFalse(catalog.accepts(.init(model: "b", effort: "high")))
    XCTAssertFalse(catalog.accepts(.init(model: "a", effort: "persistent")))
    XCTAssertEqual(catalog.model("b")?.efforts.map(\.id), ["medium", "persistent"])
    XCTAssertEqual(
      catalog.sendOptions(.init(model: "b", effort: "persistent")),
      ["model": "b", "effort": "persistent"])
    XCTAssertEqual(catalog.sendOptions(.init(model: "a")), ["model": "a", "fastMode": "true"])
  }

  func testUnknownEffortsAndIncompleteListingsCannotConfirmSelection() {
    let models: JSONValue = [["id": "a", "effortsKnown": false, "efforts": [["value": "high"]]]]
    let partial = OrcaModelCatalog(["models": models])
    XCTAssertFalse(partial.accepts(.init(model: "a", effort: "high")))
    let listing = OrcaModelCatalog(["models": models, "listingInProgress": true])
    XCTAssertTrue(listing.loading)
    XCTAssertNil(listing.sendOptions(.init(model: "a")))
    XCTAssertNil(
      OrcaModelCatalog(["unavailable": "denied", "models": models]).sendOptions(.init(model: "a")))
    XCTAssertNil(OrcaModelCatalog(["models": models, "listedModelIds": []]).model("a"))
  }

  func testPerTurnSelectionAndLegacyOptionsUseOnlyNegotiatedFields() {
    XCTAssertNil(OrcaModelCapabilities(status: [:]).sendField)
    XCTAssertEqual(
      OrcaModelCapabilities(status: ["capabilities": ["agent-session.send-options.v1"]]).sendField, .options)
    let modern = OrcaModelCapabilities(status: [
      "capabilities": [
        "agent-session.send-options.v1", "agent-session.send-selection.v1", "agent-session.create-options.v1",
        "agentSession.create.options-mode.v1"
      ]
    ])
    XCTAssertEqual(modern.sendField, .selection)
    XCTAssertTrue(modern.canCreateWithModel && modern.canReplaceOnCreate)
    let fields: [String: JSONValue] = [
      "selection": ["model": "a", "effort": "high"], "body": ["kind": "message"]
    ]
    let params = OrcaChatMutation.parameters(
      method: "agentSession.send", session: "s", fence: 3,
      operation: "test", fields: fields)
    XCTAssertNil(params["options"])
    XCTAssertEqual(params["selection"]?["effort"], "high")
    XCTAssertEqual(params["envelope"]?["expectedRuntimeFence"], 3)
    XCTAssertEqual(
      params["envelope"]?["payloadFingerprint"]?.stringValue,
      CanonicalFingerprint.payloadFingerprint(method: "agentSession.send", sessionId: "s", fields: fields))
  }

  func testTerminalTranscriptIDIsNotAChatOnTheExactWorkspace() throws {
    let tree = try XCTUnwrap(OrcaWorkspace(["worktreeId": "main", "hostId": "local"]))
    let listing: JSONValue = [
      "agents": [
        ["kind": "terminal", "worktreeId": "main", "hostId": "local", "orcaSessionId": "pt"],
        ["kind": "terminal", "worktreeId": "main", "hostId": "local", "orcaSessionId": "pt"],
        ["kind": "terminal", "worktreeId": "main", "hostId": "local", "orcaSessionId": nil],
        ["kind": "chat", "worktreeId": "main", "hostId": "remote", "orcaSessionId": "other"],
        ["kind": "chat", "worktreeId": "different", "hostId": "local", "orcaSessionId": "other"],
        ["kind": "chat", "worktreeId": "main", "hostId": "local", "orcaSessionId": "chat"]
      ]
    ]
    let rows = tree.listedChats(in: listing)
    XCTAssertEqual(rows.map(\.id), ["chat"])
    let tabs = tree.tabs(snapshot: nil, agents: listing, terminals: [])
    XCTAssertEqual(tabs.map(\.id), [.unavailableAgent("pt"), .chat("chat")])
    XCTAssertTrue(tabs[0].isTerminal)
    XCTAssertNil(tabs[0].terminal)
    XCTAssertNil(tabs[0].chat)
  }

  func testReadOnlyTranscriptRejectsOtherSessionsAndUnexpectedSource() throws {
    let raw: JSONValue = [
      "orcaSessionId": "one", "kind": "terminal", "source": "transcript", "limited": true,
      "entries": [
        ["kind": "message", "role": "user", "text": "检查示例"],
        ["kind": "message", "role": "assistant", "text": "已完成", "tools": [["name": "Read"]]],
        ["kind": "approval", "text": "A prior request", "pending": true]
      ]
    ]
    let page = try OrcaTranscript(raw, session: "one", expectingTerminal: true)
    XCTAssertEqual(page.items.count, 4)
    XCTAssertTrue(page.terminal && page.limited)
    XCTAssertEqual(page.items.last?.kind, .systemNote(text: "A prior request"))
    XCTAssertThrowsError(try OrcaTranscript(raw, session: "two", expectingTerminal: true))
    XCTAssertThrowsError(try OrcaTranscript(raw, session: "one", expectingTerminal: false))
  }
}
