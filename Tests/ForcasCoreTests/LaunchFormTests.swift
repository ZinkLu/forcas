import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// What a + offers on each host, what it starts with, and what it remembers.
@MainActor
final class LaunchFormTests: XCTestCase {
  private let preferences = TestPreferences()
  /// A form is held by its window, and its choices end with it.
  private var forms: [LaunchForm] = []

  /// Both servers have the project and answer everything a form asks. Their Agents and models differ, so an
  /// answer from the wrong one shows.
  private func rig() async throws -> Rig {
    let rig = try await Rig(preferences: preferences)
    for server in [rig.east, rig.west] { await serve(server) }
    try await rig.start()
    // A second worktree on East, listed first. Nothing runs there, so the sidebar leaves it out.
    let idle: JSONValue = [
      "worktreeId": "idle", "hostId": "local", "projectId": "github:team/App", "repoId": "r1",
      "displayName": "idle", "path": "/srv/idle"
    ]
    let main = Self.worktree("East")
    await rig.east.peer.on("worktree.ps") { _ in ["worktrees": [idle, main]] }
    await rig.app.source(rig.east.id)?.session.reloadWorkspaces()
    try await until { rig.app.destinations(for: rig.shared).count == 3 }
    return rig
  }

  /// The rig's own worktree, which also says which repository it belongs to.
  private static func worktree(_ name: String) -> JSONValue {
    var tree =
      pairedAnswers(name, project: "App")["worktree.ps"]?["worktrees"]?.arrayValue?.first?.objectValue ?? [:]
    tree["repoId"] = "r1"
    return .object(tree)
  }

  private func serve(_ server: PairedServer) async {
    let isEast = server.name == "East"
    let peer = server.peer
    let status: JSONValue = [
      "runtimeId": .string(server.name),
      "capabilities": [
        "agent.launch.v2", "agent.launch.surface.v1", "agent.launch.chat-options.v1",
        "agent-session.create-options.v1", "worktree.create.exact-name.v1", "bots.create.v1",
        "agent-session.model-catalog.model-efforts.v1"
      ]
    ]
    await peer.on("status.get") { _ in status }
    await peer.on("project.list") { _ in
      [
        "projects": [
          ["id": "github:team/App", "displayName": "App", "sourceRepoIds": ["r1"]],
          ["id": "repo:notes", "displayName": "Notes"]
        ]
      ]
    }
    await peer.on("repo.list") { _ in ["repos": [["id": "r1", "path": "/srv/app", "displayName": "app"]]] }
    let tree = Self.worktree(server.name)
    await peer.on("worktree.ps") { _ in ["worktrees": [tree]] }
    await peer.on("bots.agentChoices") { _ in
      isEast
        ? [
          "defaultAgent": "codex",
          "newChatAgents": [["agent": "opencode"], ["agent": "claude"], ["agent": "codex"], ["agent": "pi"]],
          "unavailable": ["pi": "not-installed"]
        ] : ["defaultAgent": "goose", "newChatAgents": [["agent": "goose"], ["agent": "claude"]]]
    }
    await peer.on("preflight.detectAgents") { _ in
      ["agents": isEast ? ["claude", "codex", "opencode", "gemini"] : ["claude"]]
    }
    await peer.on("agentSession.modelCatalog") { params in
      let low: JSONValue = ["value": "low", "label": "Low"]
      let high: JSONValue = ["value": "high", "label": "High"]
      let asked = params?["selectedModel"] == "mini"
      return [
        "models": [
          [
            "id": "big", "label": "Big", "isDefault": true, "defaultEffort": "high", "efforts": [low, high],
            "chatEfforts": [["value": "max", "label": "Max"]]
          ], ["id": "plain", "label": "Plain", "efforts": []],
          [
            "id": "mini", "label": "Mini", "effortsKnown": .bool(asked), "efforts": asked ? [low] : []
          ]
        ]
      ]
    }
    await peer.on("repo.baseRefDefault") { _ in ["defaultBaseRef": "origin/main"] }
    await peer.on("repo.searchRefs") { params in
      let query = params?["query"]?.stringValue ?? ""
      let all = [("develop", "develop"), ("origin/main", "main"), ("origin/feat/login", "feat/login")]
      let rows = all.filter { query.isEmpty || $0.0.contains(query) }
      return [
        "refs": .array(rows.map { .string($0.0) }),
        "refDetails": .array(
          rows.map { ["refName": .string($0.0), "localBranchName": .string($0.1)] })
      ]
    }
    await peer.on("repo.hooks") { params in
      let base = params?["createSource"]?["baseBranch"]?.stringValue
      return [
        "setupConfig": ["command": "make"], "setupRunPolicy": base == "develop" ? "ask" : "run-by-default"
      ]
    }
  }

  private func calls(_ server: PairedServer, _ method: String) async -> [[String: JSONValue]] {
    await server.peer.calls.filter { $0.method == method }.map { $0.params ?? [:] }
  }

  private func tree(_ server: PairedServer, _ id: String) -> CompanionTarget {
    .worktree(source: server.id, key: .init(host: "local", worktree: id), tab: nil)
  }

  /// The Agent of a panel that stays open.
  private func pick(in worktree: CompanionTarget, of rig: Rig) -> AgentPick {
    let form = LaunchForm(.worktree(worktree), in: rig.app)
    forms.append(form)
    return form.pick
  }

  private func load(_ pick: AgentPick) async {
    await pick.loadAgents()
    await pick.loadModels()
  }

  // MARK: - Agent

  func testAPanelShowsThreeAgentsThatCanStartAndTheOthersBehindThem() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let form = LaunchForm(.worktree(rig.east.tree), in: rig.app)
    let pick = form.pick
    XCTAssertNil(pick.agents)
    XCTAssertEqual(pick.quick.map(\.id), ["claude", "codex", "antigravity"], "a guess until it answers")
    XCTAssertFalse(form.canStart)
    await load(pick)
    XCTAssertEqual(pick.quick.map(\.id), ["claude", "codex", "opencode"])
    XCTAssertEqual(pick.others.map(\.id), ["pi", "gemini"])
    XCTAssertEqual(pick.others.map(\.note), ["Not installed", "TUI"])
    XCTAssertEqual(pick.quick.first?.note, "Chat · TUI")
    XCTAssertEqual(pick.agent, "codex", "the host's own default")
    XCTAssertEqual(pick.surface, .chat)
    XCTAssertTrue(form.canStart)

    pick.choose(agent: "gemini")
    XCTAssertEqual(pick.surface, .terminal, "it has no chat")
    XCTAssertFalse(pick.offers(.chat))
    XCTAssertTrue(pick.takesModel)
    XCTAssertFalse(pick.takesEffort)
    pick.choose(agent: "pi")
    XCTAssertEqual(pick.agent, "codex", "one that can't start is never chosen")
  }

  func testAnAgentKeepsItsPlaceOnlyWhereItCanStart() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let form = LaunchForm(.project(rig.shared), in: rig.app, newWorktree: true)
    let pick = form.pick
    XCTAssertEqual(form.host?.title, "East")
    await load(pick)
    pick.choose(agent: "claude")
    form.choose(host: rig.west.id)
    await load(pick)
    XCTAssertEqual(pick.agent, "claude")
    form.choose(host: rig.east.id)
    pick.choose(agent: "codex")
    form.choose(host: rig.west.id)
    XCTAssertEqual(pick.agent, "goose", "West has no Codex")
    XCTAssertFalse(pick.offers(.terminal))
    form.choose(host: rig.east.id)
    XCTAssertEqual(pick.agent, "codex")
  }

  // MARK: - Model and effort

  func testModelAndEffortFollowTheHostUntilSomeonePicks() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let pick = pick(in: rig.east.tree, of: rig)
    await pick.loadAgents()
    XCTAssertEqual([pick.modelLabel, pick.effortLabel], ["Default", "Default"])
    XCTAssertTrue(pick.models.isEmpty)
    await pick.loadModels()
    XCTAssertEqual([pick.modelLabel, pick.effortLabel], ["Big", "High"])
    XCTAssertNil(pick.selection, "the host decides")
    XCTAssertEqual(pick.efforts.map(\.id), ["low", "high", "max"])
    pick.choose(effort: "max")
    XCTAssertEqual(pick.selection, .init(model: "big", effort: "max"))
    pick.choose(surface: .terminal)
    XCTAssertEqual(pick.efforts.map(\.id), ["low", "high"], "only a chat has the other one")
    XCTAssertNil(pick.selection)
    pick.choose(surface: .chat)
    pick.choose(model: "plain")
    XCTAssertFalse(pick.takesEffort)
    XCTAssertEqual(pick.selection, .init(model: "plain"))
  }

  func testAModelIsAskedForItsEffortsOnce() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let pick = pick(in: rig.east.tree, of: rig)
    await load(pick)
    pick.choose(model: "mini")
    XCTAssertTrue(pick.takesEffort, "nobody knows yet")
    XCTAssertEqual(pick.efforts, [])
    let query = pick.modelsQuery
    await rig.east.peer.setDelay(method: "agentSession.modelCatalog", duration: .milliseconds(300))
    async let answer: Void = pick.loadModels()
    try await until { pick.isLoadingModels }
    pick.choose(agent: "opencode")
    XCTAssertFalse(pick.isLoadingModels, "nobody asked about this one")
    pick.choose(agent: "codex")
    pick.choose(model: "mini")
    XCTAssertTrue(pick.isLoadingModels)
    await answer
    XCTAssertFalse(pick.isLoadingModels)
    XCTAssertEqual(pick.efforts.map(\.id), ["low"])
    XCTAssertEqual(pick.modelsQuery, query, "the answer is not a reason to ask again")
    await pick.loadModels()
    let sent = await calls(rig.east, "agentSession.modelCatalog").map { $0["selectedModel"] }
    XCTAssertEqual(sent, [nil, "mini"])
  }

  func testAPanelThatOpensAgainKnowsTheAgentsAndDoesNotAskEveryTime() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await load(pick(in: rig.east.tree, of: rig))
    let again = pick(in: tree(rig.east, "idle"), of: rig)
    XCTAssertEqual(again.agents?.count, 5)
    XCTAssertEqual(again.modelLabel, "Big")
    await load(again)
    let sent =
      await calls(rig.east, "bots.agentChoices").count + calls(rig.east, "agentSession.modelCatalog").count
    XCTAssertEqual(sent, 2)
    XCTAssertNil(pick(in: rig.west.tree, of: rig).agents, "West was never asked")
  }

  // MARK: - Memory

  func testTheNextPanelBeginsWithTheLastStart() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("agent.launch") { _ in
      ["outcome": ["kind": "terminal", "handle": "tty"], "worktreeId": "main"]
    }
    var form = LaunchForm(.worktree(rig.east.tree), in: rig.app)
    await load(form.pick)
    form.pick.choose(agent: "claude")
    await form.pick.loadModels()
    form.pick.choose(surface: .terminal)
    form.pick.choose(model: "big")
    form.pick.choose(effort: "low")
    let report = await form.start()
    XCTAssertNotNil(report)
    let sent = await calls(rig.east, "agent.launch")
    XCTAssertEqual(sent.map { $0["sessionOptions"] }, [["model": "big", "effort": "low"]])

    // Another run of the app, before the host has answered anything.
    let store = CompanionStore(primary: rig.app.primary, preferences: preferences)
    XCTAssertEqual(store.launches.last(on: rig.east.id)?.label, "Big")
    XCTAssertNil(store.launches.last(on: rig.west.id))
    form = LaunchForm(.worktree(rig.east.tree), in: rig.app)
    XCTAssertEqual(form.pick.agent, "claude")
    XCTAssertEqual(form.pick.surface, .terminal)
    XCTAssertEqual(form.pick.lastModel, "big")
    XCTAssertEqual([form.pick.modelLabel, form.pick.effortLabel], ["Big", "Low"])
    form.pick.choose(agent: "codex")
    XCTAssertEqual(form.pick.surface, .chat, "every Agent has its own")
    XCTAssertNil(form.pick.selection)

    // The host dropped the model since.
    form.pick.choose(agent: "claude")
    await rig.east.peer.on("agentSession.modelCatalog") { _ in
      ["models": [["id": "new", "label": "New", "isDefault": true, "efforts": []]]]
    }
    rig.app.launchCache.models = [:]
    await form.pick.loadModels()
    XCTAssertEqual(form.pick.modelLabel, "New")
    XCTAssertNil(form.pick.selection)
  }

  func testAFailedStartIsNotRemembered() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("agent.launch") { _ in
      throw OrcaRpcError.rpcError(code: "runtime_error", message: "Claude is signed out.")
    }
    let form = LaunchForm(.worktree(rig.east.tree), in: rig.app)
    await load(form.pick)
    form.pick.choose(agent: "claude")
    form.pick.choose(surface: .terminal)
    let report = await form.start()
    XCTAssertNil(report)
    XCTAssertEqual(form.problem, "Claude is signed out.")
    XCTAssertEqual(form.pick.agent, "claude")
    XCTAssertFalse(form.isStarting)
    XCTAssertTrue(form.canStart)
    XCTAssertTrue(form.isUnfinished)
    XCTAssertNil(rig.app.launches.last(on: rig.east.id))
  }

  // MARK: - Worktree

  func testAProjectStartsInTheOpenWorktreeThenInTheLatest() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let form = LaunchForm(.project(rig.shared), in: rig.app)
    XCTAssertEqual(Set(form.trees.map(\.host)), ["East", "West"])
    XCTAssertEqual(form.tree?.title, "main", "nothing runs in the first one")
    XCTAssertFalse(form.isNew)
    await rig.app.select(tree(rig.east, "idle"))
    XCTAssertEqual(form.tree?.title, "idle")
    form.choose(tree: rig.west.tree)
    XCTAssertEqual(form.tree?.id, rig.west.tree)
    try await rig.drop(rig.west)
    XCTAssertEqual(form.tree?.title, "idle", "nothing starts on a host that is away")

    let rail = LaunchForm(.anyProject, in: rig.app)
    XCTAssertEqual(rail.project?.id, rig.shared)
    XCTAssertEqual(rail.projects.map(\.id), rig.app.snapshot.projects.map(\.id))
  }

  func testAProjectWithoutAWorktreeOnlyMakesANewOne() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    for server in [rig.east, rig.west] {
      await server.peer.on("worktree.ps") { _ in ["worktrees": []] }
      await rig.app.source(server.id)?.session.reloadWorkspaces()
    }
    try await until { rig.app.snapshot.parent(rig.shared)?.branches.isEmpty == true }
    let form = LaunchForm(.project(rig.shared), in: rig.app)
    XCTAssertTrue(form.isNew)
    XCTAssertEqual(form.hosts.map(\.title), ["East", "West"])
    XCTAssertEqual(form.hosts.map(\.note), ["Orca", "Orca"])
  }

  func testABranchHasToBeFreeAndNamedAsGitWantsIt() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let form = LaunchForm(.project(rig.shared), in: rig.app, newWorktree: true)
    await load(form.pick)
    XCTAssertFalse(form.canStart, "it needs a name")
    for (name, issue) in [
      ("feat/login", "Branch already exists"), ("main", "Branch already exists"), ("login", nil),
      ("feat login", "Invalid branch name"), ("feat/", "Invalid branch name")
    ] {
      form.branch = name
      XCTAssertNil(form.issue)
      await form.checkBranch()
      XCTAssertEqual(form.issue, issue, name)
      XCTAssertEqual(form.canStart, issue == nil, name)
    }
    form.branch = "login"
    XCTAssertTrue(form.canStart, "nothing is wrong until a host says so")

    form.branch = "feat/login"
    await form.checkBranch()
    XCTAssertNotNil(form.issue)
    await rig.west.peer.on("repo.searchRefs") { _ in ["refs": []] }
    form.choose(host: rig.west.id)
    XCTAssertNil(form.issue, "West can still have it free")
    await form.checkBranch()
    XCTAssertNil(form.issue)
    form.choose(host: rig.east.id)
    await form.checkBranch()
    XCTAssertEqual(form.issue, "Branch already exists")
  }

  func testABranchGoesOutAsItWasTyped() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("agent.launch") { _ in
      throw OrcaRpcError.rpcError(
        code: "runtime_error", message: "“feat/new” is already taken on this host. Nothing was created.")
    }
    let form = LaunchForm(.project(rig.shared), in: rig.app, newWorktree: true)
    await load(form.pick)
    await form.loadBases()
    await form.loadSetup()
    XCTAssertEqual(form.bases.map(\.label), ["origin/main", "develop", "origin/feat/login"])
    XCTAssertEqual(form.setup, .run)
    form.branch = " feat/new "
    let report = await form.start()
    XCTAssertNil(report)
    XCTAssertEqual(form.problem?.hasSuffix("Nothing was created."), true)
    XCTAssertEqual(form.branch, " feat/new ")
    let sent = await calls(rig.east, "agent.launch").first?["target"]?["create"]
    XCTAssertEqual(sent?["repo"], "id:r1")
    XCTAssertEqual(sent?["branchNameOverride"], "feat/new")
    XCTAssertEqual(sent?["branchIntent"], "create-exact")
    XCTAssertEqual(sent?["baseBranch"], "origin/main")
    XCTAssertEqual(sent?["setupDecision"], "inherit", "nobody touched it")
  }

  func testABaseIsPickedOrTyped() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let form = LaunchForm(.project(rig.shared), in: rig.app, newWorktree: true)
    await form.loadBases()
    await form.loadSetup()
    XCTAssertEqual(form.baseBranch?.label, "origin/main")
    form.branch = "next"
    form.pick.choose(agent: "claude")
    form.choose(base: .branch(.init("develop")))
    await form.loadSetup()
    XCTAssertNil(form.setup, "this branch wants to be asked")
    XCTAssertFalse(form.canStart)
    form.choose(setup: .skip)
    XCTAssertTrue(form.canStart)
    form.choose(host: rig.west.id)
    XCTAssertEqual(form.base, .standard, "West may not have it")
    XCTAssertNil(form.baseBranch, "and was not asked yet")

    form.choose(base: .revision("mai"))
    XCTAssertNil(form.baseBranch)
    await form.findRevisions()
    XCTAssertEqual(form.revisions.map(\.label), ["origin/main"])
    form.choose(base: .revision("-x"))
    XCTAssertFalse(form.canStart, "Git would read an option")
    form.choose(host: rig.east.id)
    XCTAssertEqual(form.base, .revision("-x"), "what was typed stays")
  }

  func testOnlyATerminalNeedsNoAgent() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("bots.agentChoices") { _ in ["newChatAgents": []] }
    await rig.east.peer.on("preflight.detectAgents") { _ in ["agents": []] }
    let form = LaunchForm(.worktree(rig.east.tree), in: rig.app)
    await load(form.pick)
    XCTAssertNil(form.pick.agent)
    XCTAssertFalse(form.canStart)
    form.tool = .terminal
    XCTAssertTrue(form.canStart)
  }

  // MARK: - Bots

  func testABotsFolderStartsAChatWhereOrcaHasOne() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("agent.launch") { _ in
      ["outcome": ["kind": "terminal", "handle": "tty"], "worktreeId": "home"]
    }
    let menu = BotLaunch(rig.east.bot, in: rig.app)
    await menu.pick.loadAgents()
    let agents = try XCTUnwrap(menu.pick.agents)
    XCTAssertNil(menu.issue)
    XCTAssertEqual(agents.map(\.id), ["opencode", "claude", "codex", "pi", "gemini"])
    XCTAssertEqual(agents.map(menu.canStart), [true, true, true, false, true])
    XCTAssertEqual(agents.map(menu.note), [nil, nil, nil, "Not installed", "TUI"])
    let report = await menu.start(agents.last)
    XCTAssertNotNil(report)
    let sent = await calls(rig.east, "agent.launch").last
    XCTAssertEqual(sent?["agent"], "gemini")
    XCTAssertNil(sent?["sessionOptions"], "the menu shows no model")

    await rig.east.peer.on("bots.list") { _ in
      [
        "bots": [
          [
            "id": "bot", "name": "East bot", "agent": "claude", "folderWorkspaceId": "home", "paused": true
          ]
        ]
      ]
    }
    await rig.app.source(rig.east.id)?.session.refreshBots()
    XCTAssertEqual(menu.issue, "This Bot is paused")
    XCTAssertEqual(agents.map(menu.canStart), Array(repeating: false, count: 5))
    XCTAssertFalse(menu.canStart(nil), "a terminal needs the folder too")
    XCTAssertTrue(menu.canChat, "one can still talk to it")
    try await rig.drop(rig.east)
    XCTAssertEqual(menu.issue, "Host unavailable")
    XCTAssertFalse(menu.canChat)
  }

  func testABotLeavesItsAgentToTheHostUntilSomeonePicksOne() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.east.chat)
    for server in [rig.east, rig.west] {
      await server.peer.on("bots.create") { params in
        [
          "bot": [
            "id": "bot", "name": params?["name"] ?? "", "agent": params?["agent"] ?? "claude",
            "folderWorkspaceId": "home", "permissionMode": params?["permissionMode"] ?? .null
          ]
        ]
      }
    }
    let form = BotForm(in: rig.app)
    XCTAssertEqual(form.hosts.map(\.title), ["Local", "East", "West"])
    XCTAssertEqual(form.host?.title, "East", "the host in use")
    form.choose(host: "primary")
    form.name = "Release"
    XCTAssertTrue(form.canCreate, "nothing is known to be missing")
    await load(form.pick)
    XCTAssertEqual(form.hosts.map(\.note), ["Update Orca", "Orca", "Orca"])
    XCTAssertFalse(form.canCreate)
    form.choose(host: rig.east.id)
    form.name = ""
    await load(form.pick)
    XCTAssertNil(form.pick.agent)
    XCTAssertEqual(form.permissions, [])
    XCTAssertEqual(form.pick.agents?.map(\.id), ["opencode", "claude", "codex", "pi"], "a Bot is a chat")
    XCTAssertFalse(form.canCreate)
    form.name = String(repeating: "x", count: 80)
    XCTAssertEqual(form.name.count, 64)
    form.name = " Release "

    form.pick.choose(agent: "codex")
    form.choose(permission: .ask)
    XCTAssertEqual(form.permissions, [.ask, .auto, .fullAccess])
    await form.pick.loadModels()
    form.pick.choose(model: "big")
    form.pick.choose(effort: "max")
    let bot = await form.create()
    XCTAssertEqual(bot?.permission, .ask)
    var sent = await calls(rig.east, "bots.create")
    XCTAssertEqual(
      sent,
      [
        [
          "name": "Release", "agent": "codex", "permissionMode": "ask",
          "launch": ["model": "big", "options": ["effort": "max"]]
        ]
      ])
    XCTAssertNil(rig.app.launches.last(on: rig.east.id), "it says nothing about the next task")

    // Codex and what goes with it stay on East.
    form.choose(host: rig.west.id)
    await load(form.pick)
    XCTAssertNil(form.pick.agent)
    XCTAssertNil(form.permission)
    _ = await form.create()
    sent = await calls(rig.west, "bots.create")
    XCTAssertEqual(sent, [["name": "Release", "agent": "goose"]])
  }

  func testUnavailableBotChoicesCannotFallThroughToTheHostDefault() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("bots.agentChoices") { _ in
      [
        "defaultAgent": "muse",
        "newChatAgents": [
          ["agent": "muse", "unavailable": "too-old"], ["agent": "codex"], ["agent": "zcode"]
        ],
        "unavailable": ["codex": "off"]
      ]
    }
    let form = BotForm(in: rig.app)
    form.choose(host: rig.east.id)
    await load(form.pick)
    form.name = "Test"
    XCTAssertFalse(form.canCreate)
    for agent in ["muse", "codex"] {
      form.pick.choose(agent: agent)
      XCTAssertFalse(form.canCreate)
      let bot = await form.create()
      XCTAssertNil(bot)
    }
    form.pick.choose(agent: "zcode")
    XCTAssertTrue(form.canCreate)
    XCTAssertEqual(form.permissions, [.ask, .acceptEdits, .fullAccess])
    let sent = await calls(rig.east, "bots.create")
    XCTAssertTrue(sent.isEmpty)
    XCTAssertFalse(rig.app.takesModel("opencode2", in: .chat, newWorktree: true, on: rig.east.id))
    XCTAssertTrue(rig.app.takesModel("opencode2", in: .chat, newWorktree: false, on: rig.east.id))
    XCTAssertFalse(rig.app.takesModel("opencode2", in: .terminal, newWorktree: false, on: rig.east.id))
  }

  func testAPermissionThatTheAgentLacksIsNotSent() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let form = BotForm(in: rig.app)
    form.choose(host: rig.east.id)
    await load(form.pick)
    form.pick.choose(agent: "claude")
    form.choose(permission: .acceptEdits)
    XCTAssertEqual(form.permission, .acceptEdits)
    form.pick.choose(agent: "opencode")
    XCTAssertNil(form.permission)
    XCTAssertEqual(form.permissions, [.ask, .fullAccess])
    form.name = "Release"
    await rig.east.peer.on("bots.create") { _ in
      throw OrcaRpcError.rpcError(code: "runtime_error", message: "OpenCode is not signed in.")
    }
    let bot = await form.create()
    XCTAssertNil(bot)
    XCTAssertEqual(form.problem, "OpenCode is not signed in.")
    XCTAssertEqual(form.name, "Release")
  }
}
