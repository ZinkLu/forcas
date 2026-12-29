import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class SlashCommandTests: XCTestCase {
  private func open(
    _ rig: Rig, agent: String = "gemini", bot: Bool = false, options: JSONValue = [:],
    commands: [JSONValue] = [], permissionOwn: Bool = false
  ) async throws -> ForcasStore {
    let peer = rig.east.peer
    await peer.on("status.get") { _ in
      [
        "runtimeId": "East",
        "capabilities": .array(
          [
            "agent-session.structured.registered-agents.v1", "agent-session.send-selection.v1",
            "agent-session.queued-messages.v2", "agent-session.queued-commands.v1",
            "agentSession.create.fork.v1", "aiVault.v1"
          ] + (permissionOwn ? ["agent-session.permission-own.v1"] : []))
      ]
    }
    await peer.on("agentSession.history") { params in
      ["page": ["sessionId": params?["sessionId"] ?? "", "items": [], "working": false, "fence": 7]]
    }
    await peer.on("agentSession.options") { _ in options }
    await peer.on("agentSession.commands") { _ in ["commands": .array(commands)] }
    await peer.on("agentSession.conversationCommand") { params in
      ["ok": true, "value": ["command": params?["command"] ?? "", "state": "completed"]]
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
    try await rig.start()
    await peer.emit(
      method: "agentSession.subscribeStatus",
      result: [
        "type": "snapshot",
        "sessions": [
          [
            "sessionId": bot ? "daily" : "review-chat", "workspaceId": bot ? "home" : "main",
            "agent": .string(agent), "status": "idle",
            "updatedAt": .double(Date().timeIntervalSince1970 * 1000)
          ]
        ]
      ])
    await rig.app.select(bot ? rig.east.chat : rig.east.session)
    let store = try rig.store(rig.east)
    try await until { store.chatReady && store.followUpAgent == agent && !store.isActiveSessionWorking }
    await store.prepareComposer(store.activeDraft)
    return store
  }

  private func calls(_ rig: Rig, _ method: String) async -> [[String: JSONValue]] {
    await rig.east.peer.calls.filter { $0.method == method }.map { $0.params ?? [:] }
  }

  func testSteeringChangesWithTheSessionAndRejectsLateOptions() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let peer = rig.east.peer
    await peer.on("agentSession.agents") { _ in
      ["agents": [["agent": "opencode2", "capabilities": ["steering": "queue"]]]]
    }
    let store = try await open(rig, agent: "opencode2", options: ["steering": "queue"])
    let draft = store.activeDraft
    store.liveTurn.working = true
    let old = store.runtimeScope
    XCTAssertFalse(store.replyActions.steer)
    let now = Date().timeIntervalSince1970 * 1000 + 1000
    await peer.emit(
      method: "agentSession.subscribeStatus",
      result: [
        "type": "snapshot",
        "sessions": [
          ["agent": "opencode2", "sessionId": "review-chat", "steering": "inject", "updatedAt": .double(now)],
          ["agent": "opencode2", "sessionId": "other", "steering": "queue", "updatedAt": .double(now)]
        ]
      ])
    try await until { store.canSubmit(.steer) }
    XCTAssertEqual(store.sessionStatuses["other"]?.runtime?.steering, .queue)
    store.acceptRuntimeOptions(.init(["steering": "queue"]), scope: old)
    XCTAssertTrue(store.replyActions.steer)
    await peer.setDelay(method: "agentSession.options", duration: .milliseconds(100))
    await peer.on("agentSession.options") { _ in ["steering": "inject"] }
    let read = Task { await store.loadModels(for: draft) }
    try await until { draft.models.loading }
    await peer.emit(
      method: "agentSession.subscribeStatus",
      result: [
        "type": "status",
        "session": [
          "sessionId": "review-chat", "agent": "opencode2",
          "steering": "queue", "updatedAt": .double(now + 1)
        ]
      ])
    try await until { !store.replyActions.steer }
    store.currentFence += 1
    await read.value
    XCTAssertFalse(store.replyActions.steer)
    await store.loadModels(for: draft)
    XCTAssertTrue(store.replyActions.steer)
    await peer.on("agentSession.options") { _ in [:] }
    await peer.emit(
      method: "agentSession.subscribeStatus",
      result: [
        "type": "status",
        "session": [
          "sessionId": "review-chat", "agent": "opencode2",
          "updatedAt": .double(now + 2)
        ]
      ])
    try await until { !store.replyActions.steer }
    await peer.on("agentSession.agents") { _ in
      ["agents": [["agent": "opencode2", "capabilities": ["steering": "inject"]]]]
    }
    await store.loadFollowUps(for: draft)
    XCTAssertTrue(store.replyActions.steer)
    await peer.on("agentSession.options") { _ in ["steering": "queue"] }
    await store.loadModels(for: draft)
    XCTAssertFalse(store.canSubmit(.steer))
    draft.text = "explicit"
    await store.submit(draft, delivery: .steer)
    XCTAssertEqual(draft.text, "explicit")
    let sent = await calls(rig, "agentSession.send")
    XCTAssertTrue(sent.isEmpty)
  }

  func testFollowUpSettingsSnapshotAndChangesChooseTheDefaultForEachChat() async throws {
    for bot in [true, false] {
      let rig = try await Rig()
      defer { rig.stop() }
      let peer = rig.east.peer
      await peer.on("settings.get") { _ in
        ["settings": ["nativeChatQueueFollowUps": true, "botFollowUps": "steer"]]
      }
      let store = try await open(rig, bot: bot, options: ["steering": "inject"])
      store.liveTurn.working = true
      XCTAssertEqual(store.replyActions.primary, bot ? .steer : .queue)
      await peer.emit(
        method: "runtime.clientEvents.subscribe",
        result: [
          "type": "ready", "snapshot": ["nativeChatQueueFollowUps": false, "botQueueFollowUps": true]
        ])
      try await until { store.replyActions.primary == (bot ? .queue : .steer) }
      await peer.emit(
        method: "runtime.clientEvents.subscribe",
        result: [
          "type": "nativeChatQueueFollowUpsChanged", "queueFollowUps": true
        ])
      await peer.emit(
        method: "runtime.clientEvents.subscribe",
        result: [
          "type": "botQueueFollowUpsChanged", "queueFollowUps": false
        ])
      try await until { store.replyActions.primary == (bot ? .steer : .queue) }
      store.activeDraft.text = "follow-up"
      await store.submit(store.activeDraft)
      let sent = await calls(rig, "agentSession.send")
      XCTAssertEqual(sent.count, 1)
      XCTAssertEqual(sent.first?["delivery"], bot ? nil : "queue-if-active")
      store.acceptRuntimeOptions(.init(["steering": "queue"]), scope: store.runtimeScope)
      XCTAssertEqual(store.replyActions.primary, .queue)
    }
  }

  func testPortableForkAndSessionOverrideStillRequireHostSupport() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await open(rig, agent: "pi", options: ["forkSupport": "supported"])
    let draft = store.activeDraft
    XCTAssertEqual(store.commandMenu.action(for: "/fork"), .control(.fork))
    for capabilities: JSONValue in [
      ["fork": "portable"], ["portableFork": true], ["fork": "tip"], ["fork": "checkpoint"]
    ] {
      await rig.east.peer.on("agentSession.agents") { _ in
        ["agents": [["agent": "pi", "capabilities": capabilities]]]
      }
      await store.loadFollowUps(for: draft)
      draft.models.catalog = OrcaModelCatalog([:])
      XCTAssertEqual(store.commandMenu.action(for: "/fork"), .control(.fork))
      draft.models.catalog = OrcaModelCatalog(["forkSupport": "unsupported"])
      XCTAssertFalse(store.composerCommands.contains { $0.name == "fork" })
    }
    draft.models.catalog = OrcaModelCatalog(["forkSupport": "supported"])
    draft.followUps = OrcaFollowUps(agent: "pi", inventory: nil, capabilities: .init(status: [:]))
    XCTAssertFalse(store.composerCommands.contains { $0.name == "fork" })
  }

  func testHostCanOfferAgentSettingsForChatOnly() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("agentSession.setOption") { params in
      ["ok": true, "value": ["key": params?["key"] ?? ""]]
    }
    let store = try await open(
      rig, agent: "muse", options: ["current": ["permissionMode": "auto"]], permissionOwn: true)
    let changed = await store.setComposerOption("permissionMode", value: "own", for: store.activeDraft)
    XCTAssertTrue(changed)
    let changes = await calls(rig, "agentSession.setOption")
    XCTAssertEqual(changes.map { $0["value"] }, ["own"])
    XCTAssertFalse(ChatAgentSupport.permissions(of: "muse").contains(.own))
  }

  func testPermissionReportsAreScopedToTheCurrentRuntime() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await open(
      rig, agent: "codex",
      options: [
        "current": ["permissionMode": "ask", "reportedPermissionMode": "auto"]
      ])
    XCTAssertEqual(store.chatPermissions.configured, "ask")
    XCTAssertEqual(store.chatPermissions.effective, "auto")
    let scope = store.runtimeScope
    let time = Date().timeIntervalSince1970 * 1000 + 1000
    func publish(_ fence: Int, _ reported: JSONValue, _ updated: Double) async {
      await rig.east.peer.emit(
        method: "agentSession.subscribeStatus",
        result: [
          "type": "status",
          "session": [
            "sessionId": "review-chat", "agent": "codex", "updatedAt": .double(updated),
            "permissionMode": "ask", "launchPermissionMode": "full-access", "runningPermissionMode": "auto",
            "runtimePermission": ["fence": .int(Int64(fence)), "mode": reported]
          ]
        ])
    }
    await publish(7, "external", time)
    try await until { store.chatPermissions.reported == "external" }
    XCTAssertEqual(store.chatPermissions.configured, "ask")
    XCTAssertEqual(store.chatPermissions.launched, "full-access")
    XCTAssertEqual(store.chatPermissions.running, "auto")
    XCTAssertEqual(store.chatPermissions.effective, "external")
    let accepted = await store.setComposerOption("permissionMode", value: "external", for: store.activeDraft)
    XCTAssertFalse(accepted)
    let unsupported = await store.setComposerOption("permissionMode", value: "own", for: store.activeDraft)
    XCTAssertFalse(unsupported)
    await publish(6, "full-access", time + 1)
    await rig.east.peer.emit(
      method: "runtime.clientEvents.subscribe",
      result: [
        "type": "nativeChatQueueFollowUpsChanged", "queueFollowUps": false
      ])
    try await until { !store.prefersQueue }
    XCTAssertEqual(store.chatPermissions.effective, "external")
    store.currentFence = 8
    store.acceptRuntimeOptions(.init(["reportedPermissionMode": "old"]), scope: scope)
    XCTAssertNil(store.chatPermissions.reported)
    XCTAssertNil(store.chatPermissions.running)
    XCTAssertEqual(store.chatPermissions.effective, "ask")
    store.acceptRuntimeOptions(.init(["reportedPermissionMode": "fresh"]), scope: store.runtimeScope)
    await publish(7, "stale", time + 3)
    await rig.east.peer.emit(
      method: "runtime.clientEvents.subscribe",
      result: [
        "type": "nativeChatQueueFollowUpsChanged", "queueFollowUps": true
      ])
    try await until { store.prefersQueue }
    XCTAssertEqual(store.chatPermissions.reported, "fresh")
    await publish(8, "auto", time + 2)
    try await until { store.chatPermissions.effective == "auto" }
  }

  func testModelRelistNeverReplacesSessionOptions() async throws {
    let client = MockUnixTransport()
    await client.on("status.get") { _ in ["capabilities": ["agent-session.coherent-model-catalog.v1"]] }
    await client.on("agentSession.modelCatalog") { _ in
      ["models": [["id": "new"]], "steering": "queue", "rewind": ["supported": true], "accountUsage": false]
    }
    for supported in [true, false] {
      await client.on("agentSession.options") { _ in
        [
          "steering": "inject", "accountUsage": true, "models": [["id": "old"]],
          "rewind": ["supported": .bool(supported), "reason": "outcome-unknown"]
        ]
      }
      for refresh in [true, false] {
        let (catalog, _) = try await ChatModelService().read(
          client, epoch: UUID(),
          context: .init(session: "s", agent: "pi", worktree: nil), model: nil, refresh: refresh)
        XCTAssertEqual(catalog.models.map(\.id), ["new"])
        XCTAssertEqual(catalog.options.rewindSupported, supported)
        XCTAssertEqual(catalog.options.rewindReason, "outcome-unknown")
        XCTAssertEqual(catalog.options.steering, .inject)
        XCTAssertEqual(catalog.options.accountUsage, true)
      }
    }
  }

  func testTypingCompactInProjectAndBotCommandMenus() async throws {
    for (agent, bot) in [
      ("gemini", false), ("gemini", true), ("antigravity", true), ("codex", false), ("claude", false)
    ] {
      let rig = try await Rig()
      defer { rig.stop() }
      rig.app.primary.drawsPastChats = true
      if bot {
        let trees = pairedAnswers("East", project: "App")["worktree.ps"]?["worktrees"]?.arrayValue ?? []
        let folder: JSONValue = [
          "worktreeId": "folder:home", "hostId": "local", "workspaceKind": "folder-workspace",
          "displayName": "East bot", "path": "/srv/bots/east"
        ]
        await rig.east.peer.on("worktree.ps") { _ in ["worktrees": .array(trees + [folder])] }
      }
      let store = try await open(
        rig, agent: agent, bot: bot,
        options: ["conversationCommands": agent == "gemini" ? [] : ["compact"]],
        commands: [
          ["name": "resume", "description": "Reopen a past chat"],
          ["name": "explain", "description": "How to compact context"],
          ["name": "c-o-m-p-a-c-t"], ["name": "recompact"], ["name": "compress"],
          ["name": "compact-notes", "kind": "skill"]
        ])
      let menu = store.composerCommands
      XCTAssertEqual(store.activeSessionId, bot ? "daily" : "review-chat")
      XCTAssertEqual(menu.first, OrcaComposerCatalog.resume, agent)
      XCTAssertEqual(menu.filter { $0.token == "/compact" }.count, 1, agent)
      for word in ["/c", "/comp", "/compact", "/CoMpAcT", "/res"] {
        let trigger = try XCTUnwrap(OrcaComposerTrigger(word: word, before: ""))
        let rows = OrcaComposerCatalog.rows(menu, for: trigger)
        let pick = try XCTUnwrap(OrcaComposerCatalog.preferred(rows, query: trigger.query))
        let expected = word == "/res" ? "/resume" : "/compact"
        XCTAssertEqual(rows.first?.token, expected, "\(agent) \(word)")
        XCTAssertEqual(rows[pick].token, expected, "\(agent) \(word)")
        if word == "/compact" {
          XCTAssertEqual(
            rows.filter { $0.category == .command }.map(\.token),
            ["/compact", "/recompact", "/c-o-m-p-a-c-t", "/explain"], agent)
        }
      }
    }
  }

  func testGeminiCompactsEvenWhenListingModelsFails() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("agentSession.modelCatalog") { _ in throw OrcaRpcError.timeout }
    let store = try await open(rig, options: ["conversationCommands": ["clear", "compact"]])
    let draft = store.activeDraft
    XCTAssertNotNil(draft.models.error)
    XCTAssertTrue(store.supportsCompact)
    let row = try XCTUnwrap(store.composerCommands.first { $0.token == "/compact" })
    XCTAssertEqual(row.description, "Compact conversation context")
    XCTAssertNil(row.argumentHint)
    draft.text = "/compact keep the files"
    XCTAssertFalse(store.canSubmit(.message))
    await store.submit(draft)
    XCTAssertEqual(draft.text, "/compact keep the files")
    draft.text = "/compact "
    await store.submit(draft)
    XCTAssertEqual(draft.text, "")
    let operations = await calls(rig, "agentSession.conversationCommand")
    XCTAssertEqual(operations.map { $0["command"] }, ["compact"])
    XCTAssertNil(operations.first?["instructions"])
    let messages = await calls(rig, "agentSession.send")
    XCTAssertTrue(messages.isEmpty)
  }

  func testGeminiUsesTheReportedSpellingOnlyWithoutAHostAction() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await open(
      rig, options: ["conversationCommands": ["clear"]],
      commands: [["name": "compress", "description": "Summarize context"]])
    let draft = store.activeDraft
    XCTAssertEqual(store.composerCommands.map(\.token), ["/clear", "/compact", "/compress"])
    draft.text = "/compact keep my notes"
    await store.submit(draft)
    XCTAssertNotNil(draft.actionError)
    XCTAssertEqual(draft.text, "/compact keep my notes")
    draft.text = "/compact "
    await store.submit(draft)
    XCTAssertEqual(draft.text, "")
    let messages = await calls(rig, "agentSession.send")
    XCTAssertEqual(messages.map { $0["body"]?["blocks"] }, [[["type": "text", "text": "/compress"]]])
    let operations = await calls(rig, "agentSession.conversationCommand")
    XCTAssertTrue(operations.isEmpty)
  }

  func testGeminiWithoutEitherCommandNeverSendsProseOrReportsSuccess() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await open(rig, options: ["conversationCommands": ["clear"]])
    let row = try XCTUnwrap(store.composerCommands.first { $0.token == "/compact" })
    XCTAssertFalse(row.isAvailable)
    let draft = store.activeDraft
    draft.text = "/compact"
    await store.submit(draft)
    XCTAssertEqual(draft.actionError, row.unavailableReason)
    XCTAssertEqual(draft.text, "/compact")
    let writes = await rig.east.peer.calls.filter {
      ["agentSession.send", "agentSession.conversationCommand"].contains($0.method)
    }
    XCTAssertTrue(writes.isEmpty)
  }

  func testGeminiWithNoCapabilityMetadataUsesOnlyTheTypedRPC() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await open(rig)
    XCTAssertEqual(store.composerCommands.map(\.token), ["/compact"])
    let draft = store.activeDraft
    draft.text = "/compact"
    await store.submit(draft)
    let operations = await calls(rig, "agentSession.conversationCommand")
    XCTAssertEqual(operations.map { $0["command"] }, ["compact"])
    XCTAssertEqual(draft.text, "")
    let messages = await calls(rig, "agentSession.send")
    XCTAssertTrue(messages.isEmpty)
  }

  func testAntigravityPrefersHostCompactionAndRetainsInstructionsOnRefusal() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await open(
      rig, agent: "antigravity",
      options: ["conversationCommands": ["compact"], "compactInstructions": true],
      commands: [
        ["name": "compact", "description": "Agent description", "builtin": true], ["name": "compress"]
      ])
    XCTAssertEqual(store.composerCommands.map(\.token), ["/compact", "/compress"])
    XCTAssertEqual(store.composerCommands.first?.description, "Agent description")
    XCTAssertEqual(store.composerCommands.first?.argumentHint, "[instructions]")
    XCTAssertTrue(store.composerCommands.first?.isBuiltin == true)
    await rig.east.peer.on("agentSession.conversationCommand") { _ in
      ["ok": true, "value": ["command": "compact", "state": "completed", "error": "Try again later."]]
    }
    let draft = store.activeDraft
    draft.text = "/compact keep this\nand that"
    await store.submit(draft)
    XCTAssertEqual(draft.text, "/compact keep this\nand that")
    XCTAssertEqual(draft.actionError, "Try again later.")
    XCTAssertNil(draft.action)
    XCTAssertTrue(store.canSubmit(.message))
    XCTAssertTrue(draft.submissions.echoes.isEmpty)
    draft.text += "!"
    XCTAssertNil(draft.actionError)
    let operations = await calls(rig, "agentSession.conversationCommand")
    XCTAssertEqual(operations.first?["instructions"], "keep this\nand that")
    let messages = await calls(rig, "agentSession.send")
    XCTAssertTrue(messages.isEmpty)
  }

  func testAgentCapabilitiesFillMissingSessionSupportAndAllowQueueing() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("agentSession.agents") { _ in
      ["agents": [["agent": "new-agent", "capabilities": ["compact": true, "steering": "inject"]]]]
    }
    let store = try await open(rig, agent: "new-agent")
    XCTAssertTrue(store.supportsCompact)
    store.liveTurn.working = true
    let draft = store.activeDraft
    draft.text = "/compact"
    XCTAssertFalse(store.canSubmit(.steer))
    XCTAssertFalse(store.replyActions.steer)
    XCTAssertTrue(store.canSubmit(.queue))
    await store.submit(draft)
    let operations = await calls(rig, "agentSession.conversationCommand")
    XCTAssertEqual(operations.first?["delivery"], "queue-if-active")
    XCTAssertEqual(operations.first?["command"], "compact")
  }

  func testAnUpgradedHostCanAddBothKindsOfCommandsWithoutClientChanges() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await open(
      rig, agent: "future",
      options: ["conversationCommands": ["rotate", "rotate", "bad name"]],
      commands: [["name": "rotate", "description": "Rotate context"]])
    XCTAssertEqual(store.composerCommands.map(\.token), ["/rotate"])
    let draft = store.activeDraft
    draft.text = "/rotate"
    await store.submit(draft)
    XCTAssertEqual(draft.text, "")
    let operations = await calls(rig, "agentSession.conversationCommand")
    XCTAssertEqual(operations.map { $0["command"] }, ["rotate"])
    store.applyCommands(["commands": [["name": "plugin:ship", "argumentHint": "<branch>"]]])
    XCTAssertEqual(store.composerCommands.map(\.token), ["/rotate", "/plugin:ship"])
    XCTAssertEqual(store.composerCommands.last?.argumentHint, "<branch>")
    draft.text = "/plugin:ship Release\nwith notes"
    await store.submit(draft)
    let messages = await calls(rig, "agentSession.send")
    XCTAssertEqual(
      messages.first?["body"]?["blocks"], [["type": "text", "text": "/plugin:ship Release\nwith notes"]])
  }

  func testReportedCompactRunsAsTextWhenTheHostDoesNotOwnIt() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await open(
      rig, options: ["conversationCommands": []],
      commands: [["name": "compact"], ["name": "compress"]])
    let draft = store.activeDraft
    draft.text = "/compact keep goals"
    await store.submit(draft)
    let messages = await calls(rig, "agentSession.send")
    XCTAssertEqual(messages.first?["body"]?["blocks"], [["type": "text", "text": "/compact keep goals"]])
  }

  func testPickedPathlessSkillDoesNotTriggerTheNamesakeHostOperation() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await open(
      rig, agent: "claude", options: ["conversationCommands": ["clear"]],
      commands: [["name": "clear", "kind": "skill"]])
    let draft = store.activeDraft
    draft.text = "/clear "
    draft.selectSkill(try XCTUnwrap(store.composerCommands.first { $0.category == .skill }))
    await store.submit(draft)
    let operations = await calls(rig, "agentSession.conversationCommand")
    XCTAssertTrue(operations.isEmpty)
    let messages = await calls(rig, "agentSession.send")
    XCTAssertEqual(messages.first?["body"]?["blocks"], [["type": "text", "text": "/clear "]])
    XCTAssertNil(messages.first?["body"]?["skills"])
  }

  func testPickedMCPTemplatesBypassConversationControls() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await open(
      rig, agent: "claude", options: ["conversationCommands": ["compact", "clear"]],
      commands: [
        ["name": "compact", "kind": "skill", "mcp": true],
        ["name": "clear", "kind": "command", "mcp": true]
      ])
    for name in ["compact", "clear"] {
      let draft = store.activeDraft
      let prompt = try XCTUnwrap(store.composerCommands.first { $0.isMCP && $0.name == name })
      draft.text = prompt.token + " my request"
      draft.selectSkill(prompt)
      await store.submit(draft)
    }
    let operations = await calls(rig, "agentSession.conversationCommand")
    XCTAssertTrue(operations.isEmpty)
    let messages = await calls(rig, "agentSession.send")
    XCTAssertEqual(
      messages.map { $0["body"]?["blocks"]?.arrayValue?.first?["text"]?.stringValue },
      ["/compact my request", "/clear my request"])
    XCTAssertTrue(messages.allSatisfy { $0["body"]?["skills"] == nil })
  }

  func testUnclaimedProviderCommandsPassThroughAndUnavailableRowsStayBlocked() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await open(
      rig, agent: "custom",
      commands: [
        ["name": "resume"], ["name": "fork"], ["name": "plan"],
        [
          "name": "mcp__open", "mcp": true,
          "unavailableReason": "Needs sign-in."
        ]
      ])
    let draft = store.activeDraft
    for text in ["/fork from HEAD", "/plan next"] {
      XCTAssertEqual(store.commandMenu.action(for: text), .message(text))
    }
    draft.text = "/mcp__open"
    await store.submit(draft)
    XCTAssertEqual(draft.actionError, "Needs sign-in.")
    draft.text = "/resume earlier"
    await store.submit(draft)
    XCTAssertNil(draft.pastChats)
    let messages = await calls(rig, "agentSession.send")
    XCTAssertEqual(messages.map { $0["body"]?["blocks"] }, [[["type": "text", "text": "/resume earlier"]]])
  }

  func testCommonControlsPickModelsEffortsAndInteractionMode() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("agentSession.setOption") { params in
      ["ok": true, "value": ["key": params?["key"] ?? ""]]
    }
    await rig.east.peer.on("agentSession.agents") { _ in
      ["agents": [["agent": "codex", "capabilities": ["fork": "checkpoint"]]]]
    }
    let store = try await open(
      rig, agent: "codex",
      options: [
        "current": ["model": "first", "interactionMode": "default"], "forkSupport": "supported",
        "models": [
          ["id": "first", "efforts": [["value": "low"]]],
          [
            "id": "second", "label": "Model Two", "hidden": true,
            "efforts": [["value": "high", "label": "High"]]
          ]
        ]
      ])
    let draft = store.activeDraft
    XCTAssertEqual(store.composerCommands.map(\.token), ["/model", "/effort", "/plan", "/default", "/fork"])
    XCTAssertTrue(store.composerCommands.allSatisfy { $0.description != nil })
    draft.text = "/model"
    await store.submit(draft)
    XCTAssertNotNil(draft.modelPickerRequest)
    XCTAssertEqual(draft.text, "")
    draft.text = "/model Model Two"
    await store.submit(draft)
    XCTAssertEqual(draft.models.choice?.model, "second")
    draft.text = "/effort HIGH"
    await store.submit(draft)
    XCTAssertEqual(draft.models.choice?.effort, "high")
    draft.text = "/effort unsupported"
    await store.submit(draft)
    XCTAssertEqual(draft.text, "/effort unsupported")
    XCTAssertNotNil(draft.actionError)
    for mode in ["plan", "default"] {
      draft.text = "/\(mode)"
      await store.submit(draft)
      XCTAssertEqual(draft.text, "")
    }
    let changes = await calls(rig, "agentSession.setOption")
    XCTAssertEqual(changes.map { $0["key"] }, ["interactionMode", "interactionMode"])
    XCTAssertEqual(changes.map { $0["value"] }, ["plan", "default"])
    let messages = await calls(rig, "agentSession.send")
    XCTAssertTrue(messages.isEmpty)
  }
}
