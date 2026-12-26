import Foundation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

/// Moving a chat to another Agent: what is shown, what the host keeps and what a message names.
@MainActor
final class AgentSwitchTests: XCTestCase {
  private nonisolated static let switching: [JSONValue] = [
    "agent-session.switch-provider.v2", "agent-session.staged-target-selection.v1",
    "agent-session.picked-agent-commands.v1", "agent-session.send-selection.v1",
    "agent-session.structured.registered-agents.v1", "agent-session.queued-messages.v2",
    "agent-session.attachments.v1"
  ]
  private nonisolated static let sonnet: JSONValue = [
    "agent": "claude", "options": ["model": "sonnet", "effort": "high"]
  ]
  private let codex = "codex"
  private let claude = "claude"

  /// East's project chat runs Codex. Its Bot's Main Chat does too.
  private func opened(
    _ rig: Rig, main: Bool = false, working: Bool = false, capabilities: [JSONValue] = switching
  ) async throws -> ForcasStore {
    let peer = rig.east.peer
    await peer.on("status.get") { _ in ["runtimeId": "East", "capabilities": .array(capabilities)] }
    await peer.on("agentSession.history") { params in
      [
        "page": [
          "sessionId": params?["sessionId"] ?? "", "items": [], "working": .bool(working), "fence": 7,
          "actionablePromptIds": [],
          "latestTurn": ["itemId": "t", "turn": ["turnId": "turn", "userItemId": "u", "state": "running"]]
        ]
      ]
    }
    await peer.on("bots.list") { _ in
      [
        "bots": [
          [
            "id": "bot", "name": "forcass", "agent": "codex", "folderWorkspaceId": "home",
            "chatSessionId": "daily"
          ]
        ]
      ]
    }
    await peer.on("bots.agentChoices") { _ in
      [
        "defaultAgent": "codex",
        "newChatAgents": [
          ["agent": "codex"], ["agent": "claude"], ["agent": "gemini", "unavailable": "not-installed"]
        ]
      ]
    }
    await peer.on("agentSession.agents") { _ in
      [
        "agents": [
          ["agent": "codex", "capabilities": ["steering": "inject", "imagePrompts": false]],
          ["agent": "claude", "capabilities": ["steering": "inject", "imagePrompts": true]]
        ]
      ]
    }
    await peer.on("agentSession.modelCatalog") { params in
      guard params?["agent"] == "claude" else {
        return ["models": [["id": "gpt-5", "label": "GPT-5", "isDefault": true, "efforts": []]]]
      }
      let efforts: JSONValue = [["value": "low", "label": "Low"], ["value": "high", "label": "High"]]
      return [
        "models": [
          ["id": "opus", "label": "Opus", "efforts": efforts],
          [
            "id": "sonnet", "label": "Sonnet", "isDefault": true, "defaultEffort": "high",
            "efforts": efforts
          ]
        ]
      ]
    }
    await peer.on("agentSession.setTargetSelection") { params in
      ["ok": true, "value": ["stagedTargetSelection": params?["targetSelection"] ?? .null]]
    }
    await peer.on("agentSession.send") { params in
      let id = params?["envelope"]?["clientOperationId"] ?? .null
      return [
        "ok": true,
        "value": [
          "clientMessageId": id, "submission": ["clientMessageId": id, "dispatchState": "accepted"]
        ]
      ]
    }
    rig.app.primary.drawsAgentMenu = true
    try await rig.start()
    await publish(rig, working: working)
    await rig.app.select(main ? rig.east.chat : rig.east.session)
    let store = try rig.store(rig.east)
    try await until {
      store.chatReady && store.activeSessionStatus?.publishedAgent == codex
        && store.isActiveSessionWorking == working
    }
    await store.prepareComposer(store.activeDraft)
    return store
  }

  private func publish(
    _ rig: Rig, agent: String = "codex", working: Bool = false, staged: JSONValue? = nil
  ) async {
    let rows: [JSONValue] = ["review-chat", "daily"].map { id in
      var row: [String: JSONValue] = [
        "sessionId": .string(id), "workspaceId": "main", "agent": .string(agent),
        "status": working ? "working" : "idle",
        "updatedAt": .double(Date().timeIntervalSince1970 * 1000)
      ]
      row["stagedTargetSelection"] = staged
      return .object(row)
    }
    await rig.east.peer.emit(
      method: "agentSession.subscribeStatus", result: ["type": "snapshot", "sessions": .array(rows)])
  }

  private func calls(_ rig: Rig, _ method: String) async -> [[String: JSONValue]] {
    await rig.east.peer.calls.filter { $0.method == method }.map { $0.params ?? [:] }
  }

  private func stages(_ rig: Rig) async -> [JSONValue?] {
    await calls(rig, "agentSession.setTargetSelection").map { $0["targetSelection"] }
  }

  private func send(_ text: String, in store: ForcasStore, _ delivery: OrcaChatDelivery = .message) async {
    store.activeDraft.text = text
    await store.submit(store.activeDraft, delivery: delivery)
  }

  func testAPickGoesToTheHostWithTheDefaultModelAndTheMessageNamesIt() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let draft = store.activeDraft
    await store.loadAgentMenu(for: draft)
    XCTAssertEqual(store.agentRows.map(\.id), ["codex", "claude", "gemini"])
    XCTAssertEqual(store.agentRows.map(\.note), [nil, nil, "Not installed"])
    XCTAssertNil(store.agentNote(host: "lab-1"))
    await store.choose(.init(model: "gpt-5"), for: draft)
    XCTAssertFalse(store.acceptsImages)

    await store.chooseAgent(claude, for: draft)
    var staged = await stages(rig)
    XCTAssertEqual(staged, [["agent": "claude"], Self.sonnet])
    XCTAssertEqual(store.nextAgent?.target.json, Self.sonnet)
    XCTAssertEqual(store.shownModels.modelLabel, "Sonnet")
    XCTAssertEqual(store.shownModels.effortLabel, "High")
    XCTAssertEqual(store.agentNote(host: "lab-1"), "Starts with your next message")
    XCTAssertTrue(store.acceptsImages)
    let asked = await calls(rig, "agentSession.modelCatalog").last
    XCTAssertEqual(asked?["agent"], "claude")
    XCTAssertEqual(asked?["sessionId"], "review-chat")

    await store.choose(.init(model: "opus", effort: "low"), for: draft)
    let opus: JSONValue = ["agent": "claude", "options": ["model": "opus", "effort": "low"]]
    staged = await stages(rig)
    XCTAssertEqual(staged.last, opus)
    XCTAssertEqual(draft.models.choice?.model, "gpt-5", "The chat's own Agent keeps its model")

    await send("Review the diff", in: store)
    let sent = await calls(rig, "agentSession.send").last
    XCTAssertEqual(sent?["targetSelection"], opus)
    XCTAssertNil(sent?["selection"])
    XCTAssertNil(sent?["options"])
    XCTAssertNil(sent?["optionsAgent"])
    XCTAssertEqual(draft.text, "")
  }

  func testPickingTheChatsOwnAgentTakesThePickBack() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let draft = store.activeDraft
    await store.loadAgentMenu(for: draft)
    await store.chooseAgent(claude, for: draft)
    await store.chooseAgent(codex, for: draft)
    let staged = await stages(rig)
    XCTAssertEqual(staged.last, .some(.null))
    XCTAssertNil(store.nextAgent)
    await store.chooseAgent(codex, for: draft)
    let again = await stages(rig)
    XCTAssertEqual(again.count, staged.count, "Nothing was left to take back")
    await send("Hi", in: store)
    let sent = await calls(rig, "agentSession.send").last
    XCTAssertEqual(sent?["targetSelection"], ["agent": "codex"])
  }

  func testMainChatAsksBeforeItChangesTheBot() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig, main: true)
    let draft = store.activeDraft
    await store.loadAgentMenu(for: draft)
    await store.chooseAgent(claude, for: draft)
    XCTAssertEqual(draft.agentMenu.question?.title, "Switch forcass to Claude?")
    XCTAssertEqual(
      draft.agentMenu.question?.detail, "Main Chat, new chats and automations will use Claude.")
    var staged = await stages(rig)
    XCTAssertTrue(staged.isEmpty)
    XCTAssertNil(store.nextAgent)
    store.dismissAgentQuestion(for: draft)
    await store.confirmAgent(for: draft)
    staged = await stages(rig)
    XCTAssertTrue(staged.isEmpty)

    await store.chooseAgent(claude, for: draft)
    await store.confirmAgent(for: draft)
    XCTAssertNil(draft.agentMenu.question)
    staged = await stages(rig)
    XCTAssertEqual(staged.last, Self.sonnet)
    // Another model of the same Agent changes nothing for the Bot.
    await store.choose(.init(model: "opus", effort: "low"), for: draft)
    XCTAssertNil(draft.agentMenu.question)
    XCTAssertEqual(store.nextAgent?.target.selection?.model, "opus")
  }

  func testDuringATurnTheMessageWaitsAndNeverSteers() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig, working: true)
    let draft = store.activeDraft
    XCTAssertTrue(store.replyActions.steer)
    await store.loadAgentMenu(for: draft)
    await store.chooseAgent(claude, for: draft)
    XCTAssertEqual(store.agentNote(host: "lab-1"), "Starts after this turn")
    XCTAssertFalse(store.replyActions.steer)
    XCTAssertEqual(store.replyActions.primary, .queue)
    draft.text = "Next"
    XCTAssertFalse(store.canSubmit(.steer))
    await store.submit(draft)
    let sent = await calls(rig, "agentSession.send").last
    XCTAssertEqual(sent?["delivery"], "queue-if-active")
    XCTAssertEqual(sent?["targetSelection"], Self.sonnet)

    let card: JSONValue = [
      "messageId": "q", "position": 0, "state": "waiting", "targetAgent": "claude",
      "body": ["kind": "message", "role": "user", "blocks": [["type": "text", "text": "Next"]]]
    ]
    store.updateQueue(["queuedMessages": [card]], submissions: .null)
    let queued = try XCTUnwrap(draft.queue.cards.first)
    XCTAssertTrue(queued.steerable)
    XCTAssertFalse(store.canSendNow(queued), "It would land in the turn of the old Agent")
  }

  func testARefusedPickLeavesTheChatWhereItIs() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let draft = store.activeDraft
    await store.loadAgentMenu(for: draft)
    await rig.east.peer.on("agentSession.setTargetSelection") { _ in
      [
        "ok": false,
        "refusal": [
          "code": "agent_session_operation_invalid", "message": "Claude can’t run here.",
          "details": ["reason": "pickUnavailable"]
        ]
      ]
    }
    await store.chooseAgent(claude, for: draft)
    XCTAssertNil(store.nextAgent)
    XCTAssertEqual(draft.agentMenu.problem, "Claude can’t run here.")
    XCTAssertEqual(store.agentRows.first { $0.id == "claude" }?.note, "Unavailable")
    await send("Hi", in: store)
    let sent = await calls(rig, "agentSession.send").last
    XCTAssertEqual(sent?["targetSelection"], ["agent": "codex"])

    // The host looks at its Agents again whenever the menu opens.
    await store.loadAgentMenu(for: draft)
    XCTAssertNil(store.agentRows.first { $0.id == "claude" }?.note)
    await rig.east.peer.on("agentSession.setTargetSelection") { _ in throw OrcaRpcError.timeout }
    await store.chooseAgent(claude, for: draft)
    XCTAssertNil(store.nextAgent)
    XCTAssertEqual(draft.agentMenu.problem, "Couldn’t switch Agents. Try again.")
  }

  func testAPickOfAnotherClientIsShownAndSent() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let draft = store.activeDraft
    let fromSettings: JSONValue = [
      "agent": "claude", "options": ["model": "sonnet", "effort": "high"], "modelLabel": "Sonnet",
      "changedBy": ["at": 1, "via": "settings"]
    ]
    await publish(rig, staged: fromSettings)
    try await until { store.nextAgent != nil }
    XCTAssertEqual(store.nextAgent?.outranksSends, true)
    XCTAssertEqual(store.nextAgent?.modelLabel, "Sonnet")
    await store.loadAgentMenu(for: draft)
    XCTAssertEqual(store.shownModels.modelLabel, "Sonnet")
    let staged = await stages(rig)
    XCTAssertTrue(staged.isEmpty, "Looking at the menu changes nothing")
    await send("Go", in: store)
    let sent = await calls(rig, "agentSession.send").last
    XCTAssertEqual(sent?["targetSelection"], Self.sonnet)

    // The chat moved. Nothing of the old Agent goes with it.
    draft.models.choice = .init(model: "gpt-5")
    await publish(rig, agent: claude)
    try await until { store.activeSessionStatus?.publishedAgent == claude }
    XCTAssertNil(store.nextAgent)
    await store.loadModels(for: draft)
    XCTAssertNil(draft.models.choice)
    XCTAssertEqual(draft.models.catalog?.models.map(\.id), ["opus", "sonnet"])
  }

  func testAMessageWaitsForAChoiceThatIsStillOnItsWay() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let draft = store.activeDraft
    await store.loadAgentMenu(for: draft)
    let peer = rig.east.peer
    await peer.setDelay(method: "agentSession.setTargetSelection", duration: .milliseconds(150))
    let choosing = Task { await store.chooseAgent(claude, for: draft) }
    try await until { await stages(rig).count == 1 }
    XCTAssertEqual(store.nextAgent?.target.agent, claude, "Shown before the host answers")
    await send("Go", in: store)
    await choosing.value
    let order = await peer.calls.map(\.method).filter {
      ["agentSession.setTargetSelection", "agentSession.send"].contains($0)
    }
    XCTAssertEqual(order.prefix(2), ["agentSession.setTargetSelection", "agentSession.send"])
    let sent = await calls(rig, "agentSession.send").last
    XCTAssertEqual(sent?["targetSelection"]?["agent"], "claude")

    // Back to Codex fails. The message was meant for Codex, so it stays in the composer.
    await peer.on("agentSession.setTargetSelection") { _ in throw OrcaRpcError.timeout }
    let before = await stages(rig).count
    let back = Task { await store.chooseAgent(codex, for: draft) }
    try await until { await stages(rig).count == before + 1 }
    XCTAssertNil(store.nextAgent)
    let count = await calls(rig, "agentSession.send").count
    await send("For Codex", in: store)
    await back.value
    let after = await calls(rig, "agentSession.send").count
    XCTAssertEqual(after, count)
    XCTAssertEqual(draft.text, "For Codex")
    XCTAssertEqual(store.nextAgent?.target.agent, claude)
    XCTAssertNotNil(draft.agentMenu.problem)
  }

  func testOlderHostsSwitchWithTheMessageOrNotAtAll() async throws {
    let old = try await Rig()
    defer { old.stop() }
    let fixed = try await opened(
      old,
      capabilities: ["agent-session.structured.registered-agents.v1", "agent-session.queued-messages.v2"])
    await fixed.loadAgentMenu(for: fixed.activeDraft)
    XCTAssertEqual(fixed.agentNote(host: "lab-1"), "Update Orca on lab-1 to switch Agents")
    XCTAssertEqual(fixed.agentRows.map(\.isAvailable), [true, false, false])
    await fixed.chooseAgent(claude, for: fixed.activeDraft)
    let none = await stages(old)
    XCTAssertTrue(none.isEmpty)
    XCTAssertNil(fixed.nextAgent)

    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(
      rig, capabilities: Self.switching.filter { $0 != "agent-session.staged-target-selection.v1" })
    await store.loadAgentMenu(for: store.activeDraft)
    await store.chooseAgent(claude, for: store.activeDraft)
    let staged = await stages(rig)
    XCTAssertTrue(staged.isEmpty)
    XCTAssertEqual(store.nextAgent?.target.json, Self.sonnet)
    await send("Go", in: store)
    let sent = await calls(rig, "agentSession.send").last
    XCTAssertEqual(sent?["targetSelection"], Self.sonnet)
  }

  func testTheSlashMenuListsTheNextAgentsCommands() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("agentSession.commands") { params in
      params?["pickedAgent"] == ["agent": "claude"]
        ? ["commands": [["name": "deploy", "kind": "skill"]]]
        : ["commands": [["name": "deploy", "kind": "skill"], ["name": "review", "kind": "command"]]]
    }
    let store = try await opened(rig)
    let draft = store.activeDraft
    try await until { draft.commands.map(\.token) == ["/review", "$deploy"] }
    XCTAssertTrue(store.composerCommands.contains { $0.token == "/review" })
    await store.loadAgentMenu(for: draft)
    await store.chooseAgent(claude, for: draft)
    XCTAssertEqual(draft.commands.map(\.token), ["/deploy"])
    XCTAssertTrue(store.composerCommands.contains { $0.token == "/deploy" })
    XCTAssertFalse(store.composerCommands.contains { $0.token == "/review" || $0.token == "$deploy" })
    // The chat's own Agent still reports its list.
    await rig.east.peer.emit(
      method: "agentSession.subscribe",
      result: ["type": "status", "sessionId": "review-chat", "commands": [["name": "plan"]]])
    await store.chooseAgent(codex, for: draft)
    XCTAssertEqual(draft.commands.map(\.token), ["/review", "$deploy"])
  }

  func testUnfinishedWorkIsSaid() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig)
    let draft = store.activeDraft
    await rig.east.peer.on("agentSession.send") { params in
      let id = params?["envelope"]?["clientOperationId"] ?? .null
      return [
        "ok": true,
        "value": ["clientMessageId": id, "queued": ["messageId": id, "position": 0, "state": "waiting"]]
      ]
    }
    await store.loadAgentMenu(for: draft)
    await store.chooseAgent(claude, for: draft)
    await send("Go", in: store)
    XCTAssertEqual(store.agentNote(host: "lab-1"), "Starts after this task")
  }
}
