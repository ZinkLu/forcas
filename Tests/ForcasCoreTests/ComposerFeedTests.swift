import Foundation
import Observation
import XCTest
import os

@testable import ForcasCore
@testable import OrcaProtocol

/// What the `/` menu lists and how it stays fresh, and the past chats that `/resume` opens.
@MainActor
final class ComposerFeedTests: XCTestCase {
  private nonisolated static let capabilities: JSONValue = [
    "skills.discover-compact.v1", "aiVault.v1", "agent-session.structured.resume-history.v1"
  ]

  /// East's project chat, whose Agent is Codex.
  private func opened(_ rig: Rig, draws: Bool = true, capabilities: JSONValue = capabilities) async throws
    -> ForcasStore
  {
    await rig.east.peer.on("status.get") { _ in ["runtimeId": "East", "capabilities": capabilities] }
    await rig.east.peer.on("agentSession.history") { params in
      ["page": ["sessionId": params?["sessionId"] ?? "", "items": [], "working": false, "fence": 1]]
    }
    rig.app.primary.drawsPastChats = draws
    try await rig.start()
    await rig.app.select(rig.east.session)
    let store = try rig.store(rig.east)
    try await until { store.chatReady && store.activeSessionId == "review-chat" }
    return store
  }

  private func calls(_ rig: Rig, _ method: String) async -> [[String: JSONValue]] {
    await rig.east.peer.calls.filter { $0.method == method }.map { $0.params ?? [:] }
  }

  private func tokens(_ store: ForcasStore) -> [String] { store.activeDraft.commands.map(\.token) }

  private func push(_ rig: Rig, _ fields: [String: JSONValue]) async {
    let base: [String: JSONValue] = ["type": "status", "sessionId": "review-chat"]
    await rig.east.peer.emit(method: "agentSession.subscribe", result: .object(base.merging(fields) { $1 }))
  }

  // MARK: - Commands

  func testOpenMenuObservesCodexCompactionWhenAgentCapabilitiesArriveLast() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("agentSession.agents") { _ in
      ["agents": [["agent": "codex", "capabilities": ["compact": true]]]]
    }
    let store = try await opened(
      rig, capabilities: ["aiVault.v1", "agent-session.structured.registered-agents.v1"])
    let draft = store.activeDraft
    await store.loadCommands(for: draft)
    let changed = OSAllocatedUnfairLock(initialState: false)
    let before = withObservationTracking {
      store.composerCommands
    } onChange: {
      changed.withLock { $0 = true }
    }
    XCTAssertEqual(before, [OrcaComposerCatalog.resume])
    await store.loadFollowUps(for: draft)
    XCTAssertTrue(changed.withLock { $0 }, "A visible menu must update without another keystroke")
    XCTAssertEqual(store.composerCommands.map(\.token), ["/resume", "/compact"])
  }

  func testSkillsComeFromTheDiskUntilTheChatReportsItsOwn() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("agentSession.commands") { _ in
      ["commands": [["name": "compact", "kind": "command", "builtin": true]], "commandsPending": true]
    }
    await rig.east.peer.on("skills.discover") { params in
      if params?["afterSnapshotId"] == "s1" { return ["compact": true, "unchanged": true] }
      return [
        "compact": true, "snapshotId": "s1", "roots": ["/skills"],
        "skills": [
          [
            "name": "release-notes", "description": "Writes them", "sourceKind": "repo", "rootIndex": 0,
            "skillFilePath": "/release-notes/SKILL.md"
          ]
        ]
      ]
    }
    let store = try await opened(rig, draws: false)
    let draft = store.activeDraft
    await store.loadCommands(for: draft)
    XCTAssertEqual(tokens(store), ["/compact", "$release-notes"])
    XCTAssertTrue(draft.commandState.isPending)
    XCTAssertTrue(draft.commandsLoading, "The menu says that more may come")
    var scans = await calls(rig, "skills.discover")
    XCTAssertEqual(scans.first?["worktreeId"], "main")
    XCTAssertEqual(scans.first?["agent"], "codex")
    XCTAssertEqual(scans.first?["compact"], true)

    await store.loadCommands(for: draft)
    scans = await calls(rig, "skills.discover")
    XCTAssertEqual(scans.last?["afterSnapshotId"], "s1")
    XCTAssertEqual(tokens(store), ["/compact", "$release-notes"])

    // The chat knows better now. The scan only described what it left bare.
    await rig.east.peer.on("agentSession.commands") { _ in
      ["commands": [["name": "deploy", "kind": "skill", "path": "/skills/deploy/SKILL.md"]]]
    }
    await store.loadCommands(for: draft)
    XCTAssertEqual(tokens(store), ["$deploy"])
    XCTAssertFalse(draft.commandState.isPending)
    XCTAssertFalse(draft.commandsLoading)
    let after = await calls(rig, "skills.discover")
    XCTAssertEqual(after.count, scans.count)
  }

  func testStreamFramesReplaceClearOrRefreshTheList() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("agentSession.commands") { _ in
      ["commands": [["name": "review", "kind": "command"]]]
    }
    let store = try await opened(rig, draws: false)
    try await until { await rig.east.peer.subscribedMethods.contains("agentSession.subscribe") }
    await store.loadCommands(for: store.activeDraft)
    let before = await calls(rig, "agentSession.commands").count
    await push(rig, ["commands": [["name": "plan", "kind": "command"], ["name": "ship", "kind": "skill"]]])
    try await until { tokens(store) == ["/plan", "$ship"] }
    await push(rig, ["activity": .null])
    await push(rig, ["commands": .null])
    try await until { tokens(store).isEmpty }
    var reads = await calls(rig, "agentSession.commands").count
    XCTAssertEqual(reads, before)
    await push(rig, ["commandsChanged": true])
    try await until { tokens(store) == ["/review"] }
    reads = await calls(rig, "agentSession.commands").count
    XCTAssertEqual(reads, before + 1)
  }

  func testAFailedReadKeepsTheListAndAnOldHostIsAskedOnce() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("agentSession.commands") { _ in
      ["commands": [["name": "review", "kind": "command"]]]
    }
    let store = try await opened(rig, draws: false, capabilities: [])
    await store.loadCommands(for: store.activeDraft)
    await rig.east.peer.on("agentSession.commands") { _ in
      throw OrcaRpcError.rpcError(
        code: "runtime_error", message: "Command discovery unavailable", refusal: nil)
    }
    await store.loadCommands(for: store.activeDraft)
    XCTAssertEqual(tokens(store), ["/review"])
    await rig.east.peer.on("agentSession.commands") { _ in
      throw OrcaRpcError.rpcError(code: "method_not_found", message: "", refusal: nil)
    }
    await store.loadCommands(for: store.activeDraft)
    let asked = await calls(rig, "agentSession.commands").count
    await store.loadCommands(for: store.activeDraft)
    let again = await calls(rig, "agentSession.commands").count
    XCTAssertEqual(asked, again)
    XCTAssertEqual(tokens(store), ["/review"])
    let scans = await calls(rig, "skills.discover")
    XCTAssertTrue(scans.isEmpty)
  }

  func testAnOpenMenuReadsAgainOnlyWhileTheAgentLoads() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let pending = OSAllocatedUnfairLock(initialState: true)
    await rig.east.peer.on("agentSession.commands") { _ in
      ["commands": [["name": "review"]], "commandsPending": .bool(pending.withLock { $0 })]
    }
    let store = try await opened(rig, draws: false, capabilities: [])
    let menu = Task { await store.followCommands(for: store.activeDraft, every: .milliseconds(10)) }
    try await until { await calls(rig, "agentSession.commands").count >= 4 }
    pending.withLock { $0 = false }
    try await until { !store.activeDraft.commandState.isPending }
    let settled = await calls(rig, "agentSession.commands").count
    try await Task.sleep(for: .milliseconds(60))
    let later = await calls(rig, "agentSession.commands").count
    XCTAssertEqual(settled, later)
    menu.cancel()
    await menu.value
  }

  func testAnOpenMenuRecoversFromATransientDiscoveryFailure() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let reads = OSAllocatedUnfairLock(initialState: 0)
    await rig.east.peer.on("agentSession.commands") { _ in
      let first = reads.withLock { count in
        count += 1
        return count == 1
      }
      if first { throw OrcaRpcError.timeout }
      return ["commands": [["name": "future"]]]
    }
    let store = try await opened(rig, draws: false, capabilities: [])
    let menu = Task { await store.followCommands(for: store.activeDraft, every: .milliseconds(10)) }
    defer { menu.cancel() }
    try await until { tokens(store) == ["/future"] }
    XCTAssertEqual(reads.withLock { $0 }, 2)
    await rig.east.peer.on("agentSession.commands") { _ in ["commandsPending": true] }
    await store.loadCommands(for: store.activeDraft)
    XCTAssertEqual(tokens(store), ["/future"])
    await rig.east.peer.on("agentSession.commands") { _ in ["commandsPending": false] }
    await store.loadCommands(for: store.activeDraft)
    XCTAssertTrue(tokens(store).isEmpty)
  }

  func testAPushBeatsAnOlderPendingRead() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig, draws: false, capabilities: [])
    await rig.east.peer.on("agentSession.commands") { _ in
      ["commands": [["name": "old"]], "commandsPending": true]
    }
    await rig.east.peer.setDelay(method: "agentSession.commands", duration: .milliseconds(100))
    let read = Task { await store.loadCommands(for: store.activeDraft) }
    try await until { await !calls(rig, "agentSession.commands").isEmpty }
    store.applyCommands(["commands": [["name": "current"]]])
    await read.value
    XCTAssertEqual(tokens(store), ["/current"])
    XCTAssertFalse(store.activeDraft.commandsLoading)
  }

  // MARK: - Past chats

  private nonisolated static func past(
    _ id: String, _ title: String, day: Int, agent: String = "codex", session: String? = nil
  ) -> JSONValue {
    [
      "agent": .string(agent), "sessionId": .string(id), "title": .string(title), "messageCount": 4,
      "updatedAt": .string("2026-12-\(day)T10:00:00Z"), "cwd": "/srv/app", "filePath": "/logs/a.jsonl",
      "structuredSession": session.map { ["sessionId": .string($0), "workspaceId": "main"] } ?? .null
    ]
  }

  private nonisolated static let scan: JSONValue = [
    "sessions": [
      past("p1", "Fix the scroll jump", day: 10), past("p2", "Ship it", day: 12, session: "shipped-chat"),
      past("p3", "Not this Agent", day: 13, agent: "claude"),
      past("p4", "The open one", day: 14, session: "review-chat")
    ],
    "fingerprint": .string(String(repeating: "a", count: 64))
  ]

  func testPastChatsOpenInPlaceOfAMessageEvenWhileTheChatRuns() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("aiVault.listSessions") { params in
      params?["afterFingerprint"] == .null ? Self.scan : ["unchanged": true]
    }
    let store = try await opened(rig)
    await store.loadCommands(for: store.activeDraft)
    XCTAssertEqual(tokens(store), ["/resume"])
    await rig.east.peer.on("agentSession.history") { _ in
      ["page": ["sessionId": "review-chat", "items": [], "working": true, "fence": 1]]
    }
    await store.reloadActiveChatHistory(sessionId: "review-chat")

    let draft = store.activeDraft
    XCTAssertTrue(draft.attachments.begin(count: 1))
    draft.attachments.finish([.init(name: "a.png", data: Data([1]))])
    draft.text = " /Resume scroll\n"
    await store.submit(draft)
    let panel = try XCTUnwrap(draft.pastChats)
    XCTAssertEqual(draft.text, "")
    XCTAssertEqual(draft.attachments.items.count, 1)
    XCTAssertEqual(panel.query, "scroll")
    try await until { panel.phase == .ready }
    XCTAssertEqual(panel.rows.map(\.title), ["Fix the scroll jump"])
    panel.query = ""
    XCTAssertEqual(panel.rows.map(\.title), ["Ship it", "Fix the scroll jump"])
    panel.query = "zzz"
    XCTAssertEqual(panel.note, "No matches")

    store.closePastChats(of: draft)
    draft.text = "/sessions"
    await store.submit(draft)
    let second = try XCTUnwrap(draft.pastChats)
    try await until { second.phase == .ready }
    XCTAssertEqual(second.rows.count, 2)
    let lists = await calls(rig, "aiVault.listSessions")
    XCTAssertEqual(lists.count, 2)
    XCTAssertEqual(lists[0]["scopePaths"], ["/srv/app"])
    XCTAssertEqual(lists[1]["afterFingerprint"]?.stringValue?.count, 64)
    let sent = await calls(rig, "agentSession.send")
    XCTAssertTrue(sent.isEmpty)
  }

  /// While the panel is open, what follows the command in the composer searches it.
  func testTheComposerSearchesPastChatsAndAnyOtherTextClosesThem() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("aiVault.listSessions") { _ in Self.scan }
    let store = try await opened(rig)
    let draft = store.activeDraft
    draft.composerText = "/resume"
    XCTAssertEqual(draft.text, "/resume")
    store.openPastChats(from: draft)
    let panel = try XCTUnwrap(draft.pastChats)
    try await until { panel.phase == .ready }
    XCTAssertEqual(draft.composerText, "/resume ")
    draft.composerText = "/resume scroll "
    XCTAssertEqual(draft.composerText, "/resume scroll ", "A space at the end is still being typed")
    XCTAssertEqual(panel.rows.map(\.title), ["Fix the scroll jump"])
    XCTAssertEqual(draft.text, "")

    draft.composerText = "/resum"
    XCTAssertNil(draft.pastChats)
    XCTAssertEqual(draft.text, "/resum")

    draft.text = "/resume"
    store.openPastChats(from: draft)
    store.closePastChats(of: draft)
    XCTAssertEqual(draft.composerText, "")
  }

  func testPastChatsSayWhenTheyWereUsed() throws {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = .gmt
    let calendar = utc
    let now = try Date.ISO8601FormatStyle().parse("2026-12-22T09:30:00Z")
    func age(_ date: String) -> String? {
      OrcaPastChat(
        [
          "agent": "codex", "sessionId": "p", "updatedAt": .string(date),
          "structuredSession": ["sessionId": "s"]
        ], workspace: "/srv/app", capabilities: OrcaHostCapabilities(status: [:])
      )?.age(at: now, in: calendar)
    }
    XCTAssertEqual(age("2026-12-22T09:29:40Z"), "now")
    XCTAssertEqual(age("2026-12-22T09:18:00Z"), "12m")
    XCTAssertEqual(age("2026-12-22T07:10:00Z"), "2h")
    XCTAssertEqual(age("2026-12-21T23:50:00Z"), "Yesterday")
    XCTAssertEqual(age("2026-12-18T12:00:00Z"), "Dec 18")
    XCTAssertEqual(age("2025-12-31T12:00:00Z"), "Dec 2025")
    XCTAssertEqual(age("2026-12-22T09:31:00Z"), "now", "A host's clock can be ahead")
  }

  func testAChatOrcaStillHasIsRevealedWithoutMovingItsWindow() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("aiVault.listSessions") { _ in Self.scan }
    await rig.east.peer.on("agentSession.reveal") { _ in ["ok": true] }
    let store = try await opened(rig)
    let draft = store.activeDraft
    draft.text = "/resume"
    XCTAssertTrue(store.openPastChats(from: draft))
    let panel = try XCTUnwrap(draft.pastChats)
    try await until { panel.phase == .ready }
    await store.openPastChat(panel.rows[0], from: draft)
    XCTAssertNil(draft.pastChats)
    XCTAssertEqual(store.activeSessionId, "shipped-chat")
    XCTAssertEqual(rig.app.selection, rig.east.target(.chat("shipped-chat")))
    let reveals = await calls(rig, "agentSession.reveal")
    XCTAssertEqual(reveals, [["sessionId": "shipped-chat", "navigation": "caller"]])
    let made = await calls(rig, "agentSession.create")
    XCTAssertTrue(made.isEmpty)
  }

  /// Return can come twice before the panel shows that a chat is opening.
  func testTwoReturnsOpenAPastChatOnce() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("aiVault.listSessions") { _ in Self.scan }
    await rig.east.peer.on("agentSession.reveal") { _ in ["ok": true] }
    let store = try await opened(rig)
    let draft = store.activeDraft
    draft.text = "/resume"
    XCTAssertTrue(store.openPastChats(from: draft))
    let panel = try XCTUnwrap(draft.pastChats)
    try await until { panel.phase == .ready }
    let past = panel.rows[0]
    let first = Task { await store.openPastChat(past, from: draft) }
    let second = Task { await store.openPastChat(past, from: draft) }
    await first.value
    await second.value
    let reveals = await calls(rig, "agentSession.reveal")
    XCTAssertEqual(reveals.count, 1)
    XCTAssertEqual(store.activeSessionId, "shipped-chat")
  }

  func testATerminalChatGoesOnInOneNewChatEvenIfTheAnswerIsLost() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("aiVault.listSessions") { _ in Self.scan }
    await rig.east.peer.on("agentSession.create") { _ in throw OrcaRpcError.timeout }
    let store = try await opened(rig)
    let draft = store.activeDraft
    draft.text = "/resume"
    store.openPastChats(from: draft)
    let panel = try XCTUnwrap(draft.pastChats)
    try await until { panel.phase == .ready }
    let past = try XCTUnwrap(panel.rows.last)
    await store.openPastChat(past, from: draft)
    XCTAssertEqual(panel.problem, "Couldn’t open this chat. Try again.")
    XCTAssertTrue(draft.pastChats === panel)

    await rig.east.peer.on("agentSession.create") { params in
      ["ok": true, "value": ["sessionId": params?["envelope"]?["sessionId"] ?? .null]]
    }
    await store.openPastChat(past, from: draft)
    let made = await calls(rig, "agentSession.create")
    XCTAssertEqual(made.count, 2)
    XCTAssertEqual(made[0]["envelope"]?["sessionId"], made[1]["envelope"]?["sessionId"])
    XCTAssertEqual(made[0]["envelope"]?["clientOperationId"], made[1]["envelope"]?["clientOperationId"])
    XCTAssertEqual(made[1]["resumeFrom"], ["providerSessionId": "p1"])
    XCTAssertEqual(made[1]["worktree"], "id:main")
    XCTAssertNil(made[1]["forkFrom"])
    let session = try XCTUnwrap(made[1]["envelope"]?["sessionId"]?.stringValue)
    XCTAssertEqual(store.activeSessionId, session)
    XCTAssertEqual(store.navigation.currentTabs.last?.title, "Fix the scroll jump")
  }

  func testABotsPastChatGoesOnWithTheBotsOwnPermission() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let trees = pairedAnswers("East", project: "App")["worktree.ps"]?["worktrees"]?.arrayValue ?? []
    let folder: JSONValue = [
      "worktreeId": "folder:home", "hostId": "local", "workspaceKind": "folder-workspace",
      "displayName": "East bot", "path": "/srv/bots/east"
    ]
    let bot: JSONValue = [
      "id": "bot", "name": "East bot", "agent": "claude", "folderWorkspaceId": "home",
      "permissionMode": "ask"
    ]
    await rig.east.peer.on("worktree.ps") { _ in ["worktrees": .array(trees + [folder])] }
    await rig.east.peer.on("bots.list") { _ in ["bots": [bot], "needsYou": ["bot": 1]] }
    var past = Self.past("p3", "Plan the week", day: 13, agent: "claude").objectValue ?? [:]
    past["cwd"] = "/srv/bots/east"
    let scan: JSONValue = ["sessions": [.object(past)]]
    await rig.east.peer.on("aiVault.listSessions") { _ in scan }
    await rig.east.peer.on("agentSession.create") { params in
      ["ok": true, "value": ["sessionId": params?["envelope"]?["sessionId"] ?? .null]]
    }
    let flags = Self.capabilities.stringArrayValue ?? []
    let store = try await opened(
      rig, capabilities: .array((flags + ["agent-session.create-options.v1"]).map(JSONValue.string)))
    await rig.app.select(rig.east.chat)
    try await until { store.chatReady && store.activeSessionId == "daily" }
    let draft = store.activeDraft
    draft.text = "/resume"
    store.openPastChats(from: draft)
    let panel = try XCTUnwrap(draft.pastChats)
    try await until { panel.phase == .ready }
    await store.openPastChat(try XCTUnwrap(panel.rows.first), from: draft)
    let made = await calls(rig, "agentSession.create")
    XCTAssertEqual(made.map { $0["worktree"] }, ["folder:home"])
    XCTAssertEqual(made.map { $0["options"] }, [["permissionMode": "ask"]])
    XCTAssertNil(store.permission(in: .init(host: "local", worktree: "main")))
  }

  func testAConversationThatAnotherChatOwnsOpensThere() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("aiVault.listSessions") { _ in Self.scan }
    let held = OSAllocatedUnfairLock(initialState: true)
    await rig.east.peer.on("agentSession.create") { _ in
      let details: JSONValue =
        held.withLock { $0 }
        ? ["reason": "conversationHeldElsewhere"]
        : ["owner": ["sessionId": "owner-chat", "workspaceId": "main"]]
      return [
        "ok": false,
        "refusal": ["code": "agent_session_conflict", "message": "internal", "details": details]
      ]
    }
    let store = try await opened(rig)
    let draft = store.activeDraft
    draft.text = "/resume"
    store.openPastChats(from: draft)
    let panel = try XCTUnwrap(draft.pastChats)
    try await until { panel.phase == .ready }
    let past = try XCTUnwrap(panel.rows.last)
    await store.openPastChat(past, from: draft)
    XCTAssertEqual(
      panel.problem, "Codex is running this chat in a terminal. Quit it there, then try again.")
    held.withLock { $0 = false }
    await store.openPastChat(past, from: draft)
    XCTAssertEqual(store.activeSessionId, "owner-chat")
    XCTAssertNil(store.activeDraft.actionError)
  }

  func testAFailedScanKeepsTheRowsOfTheLastOne() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("aiVault.listSessions") { _ in throw OrcaRpcError.timeout }
    let store = try await opened(rig)
    let draft = store.activeDraft
    draft.text = "/resume"
    store.openPastChats(from: draft)
    let panel = try XCTUnwrap(draft.pastChats)
    XCTAssertEqual(panel.note, "Loading…")
    try await until { panel.phase == .failed }
    XCTAssertEqual(panel.note, "Couldn’t load past chats")
    await rig.east.peer.on("aiVault.listSessions") { _ in Self.scan }
    await store.loadPastChats(for: draft)
    XCTAssertEqual(panel.rows.count, 2)
    await rig.east.peer.on("aiVault.listSessions") { _ in throw OrcaRpcError.timeout }
    await store.loadPastChats(for: draft)
    XCTAssertEqual(panel.phase, .ready)
    XCTAssertEqual(panel.rows.count, 2)
    await rig.east.peer.on("aiVault.listSessions") { _ in ["sessions": []] }
    await store.loadPastChats(for: draft)
    XCTAssertEqual(panel.note, "No past chats in this workspace")
  }

  func testTheAgentNeverGetsTheCommandButASkillWithItsNameGoesOut() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    await rig.east.peer.on("agentSession.commands") { _ in
      ["commands": [["name": "resume", "kind": "skill", "path": "/skills/resume/SKILL.md"]]]
    }
    // No panel, no `/resume`. The text is still not a message.
    let store = try await opened(rig, draws: false)
    let draft = store.activeDraft
    draft.text = "/resume"
    await store.submit(draft)
    XCTAssertNotNil(draft.actionError)
    XCTAssertNil(draft.pastChats)
    XCTAssertEqual(draft.text, "/resume")
    var sent = await calls(rig, "agentSession.send")
    XCTAssertTrue(sent.isEmpty)

    draft.dismissActionNotice()
    // An Agent that runs its skills with a slash.
    draft.text = ""
    await store.loadCommands(for: draft)
    let skill = OrcaComposerCommand(
      .skill, name: "resume", path: "/skills/resume/SKILL.md", token: "/resume")
    draft.commandState.reported = [skill]
    draft.installCommands()
    draft.text = "/resume now"
    draft.selectSkill(try XCTUnwrap(draft.commands.last))
    XCTAssertFalse(store.openPastChats(from: draft))
    await store.submit(draft)
    sent = await calls(rig, "agentSession.send")
    XCTAssertEqual(sent.count, 1)
    XCTAssertEqual(
      sent.first?["body"]?["skills"], [["name": "resume", "path": "/skills/resume/SKILL.md"]])
  }

  func testAnOlderHostOffersNoPastChats() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let store = try await opened(rig, capabilities: [])
    await store.loadCommands(for: store.activeDraft)
    XCTAssertTrue(tokens(store).isEmpty)
    let draft = store.activeDraft
    draft.text = "/resume"
    XCTAssertTrue(store.openPastChats(from: draft))
    try await until { draft.pastChats == nil }
    XCTAssertEqual(draft.actionError, "Update Orca on this host to open past chats.")
  }
}
