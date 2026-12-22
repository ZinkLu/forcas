import Foundation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

/// Terminals and Agents started on a chosen host, in a worktree that may not exist yet or in a Bot's folder.
@MainActor
final class NewTaskTests: XCTestCase {
  private nonisolated static let modern = [
    "agent.launch.v2", "agent.launch.surface.v1", "agent.launch.chat-options.v1",
    "agent.launch.replay-required.v1", "agent-session.create-options.v1", "worktree.create.exact-name.v1"
  ]
  private let next = OrcaWorkspace.Key(host: "local", worktree: "w2")

  /// East has a repository, and a Bot that has to ask first.
  private func rig(_ features: [String] = modern, retryAfter delay: TimeInterval = 60) async throws -> Rig {
    let rig = try await Rig(retryAfter: delay)
    await serve(features, on: rig)
    try await rig.start()
    return rig
  }

  private func serve(_ features: [String], on rig: Rig, runtime: String = "East") async {
    let peer = rig.east.peer
    let status: JSONValue = [
      "runtimeId": .string(runtime), "capabilities": .array(features.map(JSONValue.string))
    ]
    await peer.on("status.get") { _ in status }
    await peer.on("bots.list") { _ in
      [
        "bots": [
          [
            "id": "bot", "name": "East bot", "agent": "claude", "folderWorkspaceId": "home",
            "permissionMode": "ask"
          ]
        ], "needsYou": ["bot": 1]
      ]
    }
    let projects: JSONValue = [
      ["id": "github:team/App", "displayName": "App", "sourceRepoIds": ["r1"]],
      ["id": "repo:notes", "displayName": "East notes", "sourceRepoIds": ["far"]]
    ]
    await peer.on("project.list") { _ in ["projects": projects] }
    await peer.on("repo.list") { _ in
      [
        "repos": [
          ["id": "r1", "path": "/srv/app", "displayName": "app"],
          ["id": "far", "path": "/x", "displayName": "far", "connectionId": "ssh-1"]
        ]
      ]
    }
  }

  /// What East lists once the worktree is there, with one chat and one terminal in it.
  private func listWorktree(on rig: Rig) async {
    let trees =
      pairedAnswers("East", project: "App")["worktree.ps"]?["worktrees"]?.arrayValue ?? []
    let tree: JSONValue = [
      "worktreeId": "w2", "hostId": "local", "projectId": "github:team/App", "repoId": "r1",
      "displayName": "feat-login", "path": "/srv/feat-login", "branch": "refs/heads/feat/login-2"
    ]
    await rig.east.peer.on("worktree.ps") { _ in ["worktrees": .array(trees + [tree])] }
    await rig.east.peer.on("session.tabs.list") { params in
      params?["worktree"] == "w2"
        ? [
          "worktree": "w2", "hostId": "local",
          "tabs": [
            ["id": "c", "type": "agent-session", "sessionId": "new-chat", "title": "New", "agent": "codex"],
            ["id": "t", "type": "terminal", "terminal": "tty2", "title": "Codex"]
          ]
        ] : pairedAnswers("East", project: "App")["session.tabs.list"] ?? [:]
    }
    await listTerminal("tty2", in: "w2", on: rig)
  }

  private func listTerminal(_ handle: String, in worktree: String, on rig: Rig) async {
    let known = pairedAnswers("East", project: "App")["terminal.list"]?["terminals"]?.arrayValue ?? []
    let terminal: JSONValue = [
      "handle": .string(handle), "ptyId": .string("pty-" + handle), "worktreeId": .string(worktree),
      "executionHostId": "local", "connected": true, "writable": true, "incarnationId": "i",
      "worktreePath": "/srv/feat-login"
    ]
    await rig.east.peer.on("terminal.list") { _ in ["terminals": .array(known + [terminal])] }
    await rig.east.peer.on("terminal.create") { _ in ["terminal": terminal] }
  }

  private func calls(_ rig: Rig, _ method: String) async -> [[String: JSONValue]] {
    await rig.east.peer.calls.filter { $0.method == method }.map { $0.params ?? [:] }
  }

  private nonisolated static func opened(_ params: [String: JSONValue]?) -> JSONValue {
    ["ok": true, "value": ["sessionId": params?["envelope"]?["sessionId"] ?? .null]]
  }

  private var draft: NewOrcaWorktree {
    NewOrcaWorktree(
      repository: "r1", repositoryHost: "local", name: "feat-login", branch: "feat/login",
      base: "origin/main", setup: .skip)
  }

  private func place(_ rig: Rig) -> NewTask.Place { .newWorktree(source: rig.east.id, draft) }
  private func row(_ rig: Rig, _ tab: OrcaWorkspaceTab.Key? = nil) -> CompanionTarget {
    .worktree(source: rig.east.id, key: next, tab: tab)
  }

  // MARK: - Form

  func testAProjectOffersItsHostsEvenWithoutAWorktree() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("worktree.ps") { _ in ["worktrees": []] }
    await rig.app.source(rig.east.id)?.session.reloadWorkspaces()
    let project = CompanionTarget.project(source: rig.east.id, id: "github:team/App")
    var hosts = rig.app.projectHosts(for: project)
    XCTAssertEqual(hosts.map(\.label), ["East"], "West never said which repository it has")
    XCTAssertEqual(hosts.first?.repositories, ["r1"])
    XCTAssertEqual(hosts.first?.availability, .online)
    let far = CompanionTarget.project(source: rig.east.id, id: "repo:notes")
    XCTAssertTrue(rig.app.projectHosts(for: far).isEmpty, "it is only on an SSH host")

    try await rig.drop(rig.east)
    hosts = rig.app.projectHosts(for: project)
    XCTAssertEqual(hosts.map(\.availability), [.offline])
  }

  func testAFormReadsItsRowsFromTheChosenHost() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let peer = rig.east.peer
    await peer.on("bots.agentChoices") { _ in
      [
        "defaultAgent": "codex", "newChatAgents": [["agent": "claude"], ["agent": "dsh"]],
        "unavailable": ["claude": "not-installed"]
      ]
    }
    await peer.on("preflight.detectAgents") { _ in ["agents": ["dsh", "gemini"]] }
    await peer.on("repo.baseRefDefault") { _ in ["defaultBaseRef": "origin/main"] }
    await peer.on("repo.searchRefs") { _ in ["refs": ["develop", "origin/main"], "truncated": true] }
    await peer.on("repo.hooks") { _ in ["setupConfig": ["command": "make"], "setupRunPolicy": "ask"] }
    await peer.on("agentSession.modelCatalog") { _ in
      [
        "origin": "probe",
        "models": [
          [
            "id": "m", "efforts": [["value": "low", "label": "Low"]],
            "chatEfforts": [["value": "max", "label": "Max"]]
          ]
        ]
      ]
    }
    let app = rig.app
    let agents = await app.launchAgents(on: rig.east.id, repository: "r1")
    XCTAssertEqual(agents?.defaultAgent, "codex")
    XCTAssertEqual(agents?.rows.map(\.id), ["claude", "dsh", "gemini"])
    XCTAssertEqual(agents?.rows.map { $0.canStart(in: .chat) }, [false, true, false])
    XCTAssertEqual(agents?.rows.map { $0.canStart(in: .terminal) }, [false, true, true])
    XCTAssertEqual(agents?.rows.first?.chat?.note, "Not installed")

    let base = await app.defaultBase(of: "r1", on: rig.east.id)
    XCTAssertEqual(base?.ref, "origin/main")
    let bases = await app.bases(of: "r1", on: rig.east.id, matching: "ma")
    XCTAssertEqual(bases?.isTruncated, true)
    let plan = await app.setupPlan(of: "r1", on: rig.east.id, base: "origin/main")
    XCTAssertEqual(plan?.needsChoice, true)
    let models = await app.launchModels(of: "dsh", on: rig.east.id)
    XCTAssertEqual(models?.models.first?.efforts.map(\.id), ["low", "max"])
    XCTAssertEqual(models?.models.first?.terminalEfforts.map(\.id), ["low"])
    let query = await calls(rig, "agentSession.modelCatalog").last
    XCTAssertEqual(query, ["agent": "dsh"])

    XCTAssertTrue(app.takesModel("dsh", in: .chat, newWorktree: true, on: rig.east.id))
    XCTAssertFalse(app.takesModel("dsh", in: .terminal, newWorktree: true, on: rig.east.id))
    XCTAssertFalse(app.takesModel("opencode", in: .terminal, newWorktree: true, on: rig.east.id))
    XCTAssertTrue(app.takesModel("opencode", in: .terminal, newWorktree: false, on: rig.east.id))
    XCTAssertFalse(app.takesEffort("gemini", model: "g", in: .terminal, newWorktree: false, on: rig.east.id))
    let known = await rig.west.peer.calls.filter { $0.method.hasPrefix("repo.") && $0.method != "repo.list" }
    XCTAssertTrue(known.isEmpty)
  }

  // MARK: - Start

  func testAWorktreeAndItsAgentStartInOneCall() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await listWorktree(on: rig)
    await rig.east.peer.on("agent.launch") { _ in
      [
        "outcome": ["kind": "terminal", "handle": "tty2", "paneKey": "t:l"], "worktreeId": "w2",
        "warning": "Setup was skipped.", "receipt": ["mode": "terminal", "preferred": "terminal"]
      ]
    }
    let started = await rig.app.start(
      NewTask(.agent("codex", .terminal, .init(model: "m", effort: "high")), in: place(rig)))
    let report = try XCTUnwrap(started)
    XCTAssertEqual(rig.app.selection, report.target)
    XCTAssertTrue(report.target.isTerminal)
    XCTAssertEqual(report.target.mode, .projects)
    XCTAssertEqual(report.branch?.label, "feat/login-2", "the name was taken")
    XCTAssertEqual(report.notes, ["Setup was skipped."])
    let sent = await calls(rig, "agent.launch")
    XCTAssertEqual(sent.count, 1)
    XCTAssertEqual(sent.first?["surface"], "terminal")
    XCTAssertEqual(sent.first?["sessionOptions"], ["model": "m", "effort": "high"])
    let create = sent.first?["target"]?["create"]
    XCTAssertEqual(create?["repo"], "id:r1")
    XCTAssertEqual(create?["repoHostId"], "local")
    XCTAssertEqual(create?["setupDecision"], "skip")
    XCTAssertEqual(create?["branchIntent"], "create-exact")
    let apart = await calls(rig, "worktree.create")
    XCTAssertTrue(apart.isEmpty)
  }

  func testALostLaunchIsAskedForAndNeverStartedTwice() async throws {
    let rig = try await rig(retryAfter: 0.05)
    defer { rig.stop() }
    await listWorktree(on: rig)
    let peer = rig.east.peer
    await peer.setDelay(method: "agent.launch", duration: .milliseconds(150))
    await peer.on("agent.launch") { _ in throw OrcaRpcError.closed }
    await peer.on("agent.launchReplay") { _ in
      ["outcome": ["kind": "structured", "sessionId": "new-chat", "handle": "h"], "worktreeId": "w2"]
    }
    let task = NewTask(.agent("codex", .chat, nil), in: place(rig))
    let running = Task { await rig.app.start(task) }
    try await until { rig.app.isStarting }
    try await rig.drop(rig.east)
    await rig.restore(rig.east)
    let report = await running.value
    XCTAssertEqual(report?.target, row(rig, .chat("new-chat")))
    XCTAssertEqual(rig.app.selection, report?.target)
    XCTAssertFalse(rig.app.isStarting)
    let first = await calls(rig, "agent.launch")
    let second = await calls(rig, "agent.launchReplay")
    XCTAssertEqual(first.count, 1)
    XCTAssertEqual(second, first)
  }

  func testAHostThatCannotTellLeavesItToThePerson() async throws {
    let rig = try await rig(["agent.launch.v2", "agent.launch.surface.v1"])
    defer { rig.stop() }
    await rig.east.peer.on("agent.launch") { _ in throw OrcaRpcError.timeout }
    let started = await rig.app.start(
      NewTask(.agent("codex", .terminal, nil), in: .existing(rig.east.tree)))
    XCTAssertNil(started)
    XCTAssertEqual(
      rig.app.error, "The host may have started it. Look in the sidebar before you try again.")
    let sent = await calls(rig, "agent.launch")
    XCTAssertEqual(sent.count, 1)
  }

  func testATerminalAgentIsNotRepeatedAfterItsHostRestarted() async throws {
    let old = ["agent-session.host-authority.v1"]
    let rig = try await rig(old, retryAfter: 0.05)
    defer { rig.stop() }
    await listTerminal("tty2", in: "main", on: rig)
    let peer = rig.east.peer
    let lost = OSAllocatedUnfairLock(initialState: true)
    await peer.on("terminal.createAgentSession") { _ in
      if lost.withLock({ $0 }) {
        lost.withLock { $0 = false }
        throw OrcaRpcError.timeout
      }
      return ["terminal": ["handle": "tty2"], "disposition": "replayed"]
    }
    let task = NewTask(.agent("codex", .terminal, nil), in: .existing(rig.east.tree))
    let report = await rig.app.start(task)
    XCTAssertEqual(report?.target.isTerminal, true)
    var sent = await calls(rig, "terminal.createAgentSession")
    XCTAssertEqual(sent.count, 2)
    XCTAssertEqual(sent.first, sent.last)

    lost.withLock { $0 = true }
    await peer.setDelay(method: "terminal.createAgentSession", duration: .milliseconds(150))
    let running = Task { await rig.app.start(task) }
    try await until { rig.app.isStarting }
    try await rig.drop(rig.east)
    await serve(old, on: rig, runtime: "East after a restart")
    await rig.restore(rig.east)
    let second = await running.value
    XCTAssertNil(second)
    sent = await calls(rig, "terminal.createAgentSession")
    XCTAssertEqual(sent.count, 3)
  }

  func testAnAgentInABotsFolderIsAsCarefulAsTheBot() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await listTerminal("tty2", in: "folder:home", on: rig)
    await rig.east.peer.on("agent.launch") { _ in
      ["outcome": ["kind": "terminal", "handle": "tty2"], "worktreeId": "folder:home"]
    }
    await rig.east.peer.on("agentSession.create") { Self.opened($0) }
    let bot = NewTask.Place.existing(rig.east.bot)
    for agent in ["codex", "cursor"] {
      let report = await rig.app.start(NewTask(.agent(agent, .terminal, .init(model: "m")), in: bot))
      XCTAssertEqual(report?.target, .terminal(host: rig.east.id, handle: "tty2"))
    }
    let sent = await calls(rig, "agent.launch")
    XCTAssertEqual(sent.map { $0["target"]?["worktree"] }, ["folder:home", "folder:home"])
    // Cursor's terminal can't ask first. Left out, Orca would start it with full access.
    XCTAssertEqual(
      sent.map { $0["chatOptions"] },
      [["model": "m", "permissionMode": "ask"], ["model": "m", "permissionMode": "own"]])
    XCTAssertTrue(sent.allSatisfy { $0["sessionOptions"] == nil })
    XCTAssertEqual(rig.app.permission(of: "cursor", in: .terminal, at: rig.east.bot), .own)
    XCTAssertEqual(rig.app.permission(of: "cursor", in: .chat, at: rig.east.bot), .ask)
    XCTAssertNil(rig.app.permission(of: "cursor", in: .terminal, at: rig.east.tree))

    await rig.east.peer.on("bots.chatTree") { _ in
      ["botId": "bot", "chats": [["chatId": "daily", "origin": "home", "title": "Daily"]]]
    }
    _ = await rig.app.start(NewTask(.agent("codex", .chat, nil), in: bot))
    let chats = await calls(rig, "agentSession.create")
    XCTAssertEqual(chats.map { $0["options"] }, [["permissionMode": "ask"]])
    XCTAssertEqual(chats.map { $0["worktree"] }, ["folder:home"])
  }

  func testAHostThatCannotCarryTheBotsPermissionStartsNothing() async throws {
    let rig = try await rig(["agent.launch.v2", "agent.launch.surface.v1"])
    defer { rig.stop() }
    for surface in [AgentSurface.terminal, .chat] {
      let report = await rig.app.start(NewTask(.agent("codex", surface, nil), in: .existing(rig.east.bot)))
      XCTAssertNil(report)
      XCTAssertEqual(rig.app.error?.hasPrefix("Update Orca on this host"), true)
    }
    let sent = await calls(rig, "agent.launch") + calls(rig, "agentSession.create")
    XCTAssertTrue(sent.isEmpty)
  }

  func testAnOlderHostMakesTheWorktreeFirstAndItsSetupComesBeforeTheAgent() async throws {
    let rig = try await rig(["worktree.create-idempotency.v1", "worktree.create-replay-only.v1"])
    defer { rig.stop() }
    rig.app.setupPause = .milliseconds(20)
    await listWorktree(on: rig)
    let peer = rig.east.peer
    let lost = OSAllocatedUnfairLock(initialState: true)
    await peer.on("worktree.create") { _ in
      if lost.withLock({ $0 }) {
        lost.withLock { $0 = false }
        throw OrcaRpcError.timeout
      }
      return [
        "worktree": ["id": "w2", "path": "/srv/feat-login", "branch": "refs/heads/feat/login-2"],
        "setupReceipt": ["state": "running", "startupPolicy": "wait-for-setup", "terminalHandle": "tty2"],
        "warning": "Low on disk space."
      ]
    }
    let looks = OSAllocatedUnfairLock(initialState: 0)
    await peer.on("terminal.inspectProcess") { _ in
      let count = looks.withLock { value -> Int in
        value += 1
        return value
      }
      return ["process": ["runningWork": count < 4 ? "running" : "idle"]]
    }
    await peer.on("agentSession.create") { params in
      XCTAssertGreaterThanOrEqual(looks.withLock { $0 }, 5, "the setup was still running")
      return Self.opened(params)
    }
    let pick = OrcaChatSelection(model: "m", effort: "high")
    let report = await rig.app.start(NewTask(.agent("codex", .chat, pick), in: place(rig)))
    XCTAssertEqual(report?.branch?.label, "feat/login-2")
    XCTAssertEqual(report?.notes, ["Low on disk space."])
    let made = await calls(rig, "worktree.create")
    XCTAssertEqual(made.count, 2)
    XCTAssertEqual(made.first?["clientMutationId"], made.last?["clientMutationId"])
    XCTAssertNil(made.first?["clientMutationReplayOnly"])
    XCTAssertEqual(made.last?["clientMutationReplayOnly"], true)
    let chats = await calls(rig, "agentSession.create")
    XCTAssertEqual(chats.map { $0["worktree"] }, ["id:w2"])
    XCTAssertNil(chats.first?["options"], "this host takes a model only with a message")
  }

  func testAWorktreeStaysWhenItsAgentDoesNotStart() async throws {
    let rig = try await rig([])
    defer { rig.stop() }
    await listWorktree(on: rig)
    await rig.east.peer.on("worktree.create") { _ in ["worktree": ["id": "w2", "branch": "feat/login"]] }
    await rig.east.peer.on("agentSession.create") { _ in
      ["ok": false, "refusal": ["code": "agent_unavailable", "message": "Codex is not signed in."]]
    }
    let report = await rig.app.start(NewTask(.agent("codex", .chat, nil), in: place(rig)))
    XCTAssertEqual(report?.target, row(rig))
    XCTAssertEqual(
      report?.notes, ["The worktree is ready, but the Agent didn’t start. Codex is not signed in."])
    XCTAssertEqual(rig.app.selection, row(rig))
  }

  func testNothingTakesTheWindowFromSomeoneWhoWentElsewhere() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await listWorktree(on: rig)
    await rig.app.select(rig.east.session)
    await rig.east.peer.setDelay(method: "agent.launch", duration: .milliseconds(150))
    await rig.east.peer.on("agent.launch") { _ in
      ["outcome": ["kind": "structured", "sessionId": "new-chat", "handle": "h"], "worktreeId": "w2"]
    }
    let task = NewTask(.agent("codex", .chat, nil), in: place(rig))
    let running = Task { await rig.app.start(task) }
    try await until { rig.app.isStarting }
    await rig.app.select(rig.west.session)
    let report = await running.value
    XCTAssertEqual(report?.target, row(rig, .chat("new-chat")))
    XCTAssertEqual(rig.app.selection, rig.west.session)
    XCTAssertNotNil(rig.app.snapshot.row(report?.target))
  }

  func testTerminalsOpenInANewWorktreeAndInABotsFolder() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await listWorktree(on: rig)
    await rig.east.peer.on("worktree.create") { _ in
      ["worktree": ["id": "w2", "branch": "feat/login-2"], "warning": "Setup was skipped."]
    }
    var report = await rig.app.start(NewTask(.terminal, in: place(rig)))
    XCTAssertEqual(report?.target.isTerminal, true)
    XCTAssertEqual(report?.notes, ["Setup was skipped."])
    XCTAssertEqual(rig.app.selection, report?.target)
    var made = await calls(rig, "terminal.create")
    XCTAssertTrue(made.isEmpty, "Orca opened a shell with the worktree already")

    await listTerminal("tty3", in: "folder:home", on: rig)
    report = await rig.app.start(NewTask(.terminal, in: .existing(rig.east.bot)))
    XCTAssertEqual(report?.target, .terminal(host: rig.east.id, handle: "tty3"))
    made = await calls(rig, "terminal.create")
    XCTAssertEqual(made.map { $0["worktree"] }, ["folder:home"])
  }

  func testThisMacsNewConnectionIsAnotherCaller() async throws {
    let rig = try await Rig(retryAfter: 0.05)
    defer { rig.stop() }
    let offer = OrcaPairingOffer(
      endpoint: PairedServer.address(rig.movedPort), deviceToken: "fixture",
      publicKeyB64: Data(repeating: 9, count: 32).base64EncodedString())
    let code = try JSONEncoder().encode(offer).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    await rig.unix.on("pairing.createOffer") { _ in
      ["available": true, "pairingUrl": .string("orca://pair?code=" + code)]
    }
    let mac = pairedAnswers("Mac", project: "Site")
    for (method, answer) in mac { await rig.moved.on(method) { _ in answer } }
    let status: JSONValue = [
      "runtimeId": "mac", "capabilities": .array(Self.modern.map(JSONValue.string))
    ]
    await rig.moved.on("status.get") { _ in status }
    await rig.moved.setDelay(method: "agent.launch", duration: .milliseconds(100))
    await rig.moved.on("agent.launch") { _ in throw OrcaRpcError.closed }
    try await rig.start()
    let tree = CompanionTarget.worktree(
      source: "primary", key: .init(host: "local", worktree: "main"), tab: nil)
    let running = Task { await rig.app.start(NewTask(.agent("codex", .terminal, nil), in: .existing(tree))) }
    try await until { await rig.moved.calls.contains { $0.method == "agent.launch" } }
    await rig.moved.disconnect(failureReason: "gone")
    let report = await running.value
    XCTAssertNil(report)
    let repeats = await rig.moved.calls.filter { $0.method == "agent.launchReplay" }
    XCTAssertTrue(repeats.isEmpty, "Orca would not know the first one, and start a second Agent")
  }

  // MARK: - Bots

  func testANewBotNamesTheHostsDefaultAgent() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("bots.agentChoices") { _ in
      ["defaultAgent": "codex", "newChatAgents": [["agent": "claude"], ["agent": "codex"]]]
    }
    await rig.east.peer.on("bots.create") { _ in
      ["bot": ["id": "bot", "name": "Release 2", "agent": "codex", "folderWorkspaceId": "home"]]
    }
    var wanted = NewOrcaBot(name: " Release ", permission: .ask)
    var bot = await rig.app.createBot(wanted, sourceID: rig.east.id)
    XCTAssertEqual(bot?.name, "Release 2")
    XCTAssertEqual(rig.app.error?.hasPrefix("This host can’t limit Bots yet"), true)
    let sent = await calls(rig, "bots.create")
    XCTAssertEqual(sent, [["name": "Release", "agent": "codex", "permissionMode": "ask"]])
    let messages = await calls(rig, "agentSession.send")
    XCTAssertTrue(messages.isEmpty)

    wanted.permission = nil
    await rig.east.peer.on("bots.create") { _ in throw OrcaRpcError.timeout }
    bot = await rig.app.createBot(wanted, sourceID: rig.east.id)
    XCTAssertNil(bot)
    XCTAssertEqual(
      rig.app.error, "The host may have made this Bot. Look in the sidebar before you try again.")

    await rig.east.peer.on("bots.list") { _ in ["bots": [], "botsEnabled": false] }
    await rig.app.source(rig.east.id)?.session.refreshBots()
    bot = await rig.app.createBot(wanted, sourceID: rig.east.id)
    XCTAssertEqual(rig.app.error, "Bots are turned off on this host")
    let later = await calls(rig, "bots.create")
    XCTAssertEqual(later.count, 2)
  }

  func testTheHostSaysWhyAWorktreeWasNotMade() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await listWorktree(on: rig)
    await rig.app.source(rig.east.id)?.session.reloadWorkspaces()
    await rig.east.peer.on("worktree.create") { _ in
      throw OrcaRpcError.rpcError(
        code: "runtime_error", message: "Setup decision required for this repository")
    }
    let made = await rig.app.newWorktree(from: row(rig), name: "next", base: "main")
    XCTAssertNil(made)
    XCTAssertEqual(rig.app.error, "Setup decision required for this repository")
  }
}
