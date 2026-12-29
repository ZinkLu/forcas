import XCTest

@testable import OrcaProtocol

final class RemoteCreationTests: XCTestCase {
  private func host(_ features: OrcaHostCapabilities.Feature..., more: [String] = []) -> OrcaHostCapabilities
  {
    OrcaHostCapabilities(status: [
      "capabilities": .array(features.map { .string($0.rawValue) } + more.map { .string($0) })
    ])
  }

  private func projects(
    _ transport: CompanionRPCFixture, _ capabilities: OrcaHostCapabilities? = nil, paired: Bool = true
  ) -> ProjectClient {
    ProjectClient(transport, capabilities: capabilities ?? host(.cancellableClone), isPaired: paired)
  }

  private let repo: JSONValue = [
    "id": "r1", "path": "/home/me/orca/projects/app", "displayName": "app", "kind": "git"
  ]

  // MARK: - Projects

  func testACloneNamesAFullFolderAndReturnsTheHostsProject() async throws {
    let transport = CompanionRPCFixture([
      "repo.checkCloneTarget": [["target": ["status": "free", "folderName": "app"]]],
      "repo.cloneCancellable": [["repo": repo]]
    ])
    let client = projects(transport)
    let url = "https://github.com/acme/app.git"
    let target = try await client.checkClone(url, into: "/home/me/orca/projects")
    XCTAssertEqual(target?.folderName, "app")
    XCTAssertNil(target?.conflict)
    XCTAssertTrue(client.canCancel(target))
    let operation = UUID()
    let result = try await client.clone(
      url, into: "/home/me/orca/projects", folder: target?.folderName, operation: operation)
    XCTAssertEqual(result, .added(try XCTUnwrap(OrcaRepository(repo))))
    let call = await transport.calls[1]
    XCTAssertEqual(
      call.params,
      [
        "url": .string(url), "destination": "/home/me/orca/projects", "folderName": "app",
        "operationId": .string(operation.uuidString.lowercased())
      ])
  }

  func testOnlyAPairedHostWithTheFeatureAndANewFolderCanCancel() throws {
    let transport = CompanionRPCFixture([:])
    let free = try XCTUnwrap(OrcaCloneTarget(["status": "free", "folderName": "app"]))
    let existing = try XCTUnwrap(
      OrcaCloneTarget(["status": "free", "folderName": "app", "existingDirectory": true]))
    XCTAssertTrue(projects(transport).canCancel(free))
    XCTAssertFalse(projects(transport).canCancel(existing))
    XCTAssertFalse(projects(transport).canCancel(nil), "an older host could not check")
    XCTAssertFalse(projects(transport, paired: false).canCancel(free))
    XCTAssertFalse(projects(transport, host()).canCancel(free))
  }

  func testATakenFolderComesWithASuggestion() throws {
    let taken = try XCTUnwrap(
      OrcaCloneTarget([
        "status": "taken", "folderName": "app", "reason": "other-repository",
        "suggestedFolderName": "app-acme"
      ]))
    XCTAssertEqual(taken.conflict, .otherRepository)
    XCTAssertEqual(taken.suggestion, "app-acme")
    XCTAssertEqual(
      OrcaCloneTarget(["status": "taken", "folderName": "a", "reason": "later"])?.conflict, .notEmpty)
  }

  func testNothingIsSentForAPathTheHostWouldNotExpand() async {
    let transport = CompanionRPCFixture([:])
    for parent in ["~/code", "code", "", "/a\nb"] {
      do {
        _ = try await projects(transport).clone("https://x.test/a.git", into: parent, folder: nil)
        XCTFail(parent)
      } catch { XCTAssertEqual(error as? OrcaProjectProblem, .relativePath, parent) }
      do {
        _ = try await projects(transport).add(parent, isRepository: true)
        XCTFail(parent)
      } catch { XCTAssertEqual(error as? OrcaProjectProblem, .relativePath, parent) }
    }
    for url in ["", "--upload-pack=x", "https://x.test/a b"] {
      do {
        _ = try await projects(transport).clone(url, into: "/a", folder: nil)
        XCTFail(url)
      } catch { XCTAssertEqual(error as? OrcaProjectProblem, .badURL, url) }
    }
    let calls = await transport.calls
    XCTAssertEqual(calls.count, 0)
  }

  func testACancelledCloneIsNoError() async throws {
    let transport = CompanionRPCFixture([
      "repo.cloneCancellable": [["cancelled": true]],
      "repo.cloneCancel": [["cancelled": false, "outcome": "finished"], ["cancelled": false]]
    ])
    let id = UUID()
    let result = try await projects(transport).clone(
      "git@x.test:a.git", into: "/a", folder: nil, operation: id)
    XCTAssertEqual(result, .cancelled)
    let first = try await projects(transport).cancelClone(id)
    XCTAssertEqual(first, .finished)
    let second = try await projects(transport).cancelClone(id)
    XCTAssertEqual(second, .unconfirmed)
  }

  func testAFolderIsAddedAsAFolder() async throws {
    let folder: JSONValue = ["id": "f", "path": "/home/me/notes", "kind": "folder"]
    let transport = CompanionRPCFixture([
      "files.browseServerDir": [
        [
          "resolvedPath": "/home/me/notes", "isGitRepo": false, "pathFlavor": "posix",
          "entries": [
            ["name": "a", "isDirectory": true, "isGitRepo": true], ["name": "b.txt", "isDirectory": false]
          ]
        ]
      ],
      "repo.add": [["repo": folder], ["error": "Not a valid git repository"]]
    ])
    let place = try await projects(transport).browse("~/notes")
    XCTAssertEqual(place.path, "/home/me/notes")
    XCTAssertEqual(place.entries.map(\.isRepository), [true, false])
    let added = try await projects(transport).add(place.path, isRepository: place.isRepository)
    XCTAssertTrue(added.isFolder)
    XCTAssertEqual(added.name, "notes")
    let calls = await transport.calls
    XCTAssertEqual(calls[1].params, ["path": "/home/me/notes", "kind": "folder"])
    do {
      _ = try await projects(transport).add("/x", isRepository: true)
      XCTFail("the host refused inside a success")
    } catch { XCTAssertEqual((error as? OrcaRpcError)?.hostMessage, "Not a valid git repository") }
  }

  func testAnOlderHostStillHasADefaultFolder() async throws {
    let transport = CompanionRPCFixture([
      "files.browseServerDir": [["resolvedPath": "/home/me", "entries": []]]
    ])
    await transport.refuse("repo.defaultCreateParent", code: "method_not_found")
    await transport.refuse("repo.checkCloneTarget", code: "method_not_found")
    let parent = try await projects(transport).defaultParent()
    XCTAssertEqual(parent, "/home/me/orca/projects")
    let target = try await projects(transport).checkClone("https://x.test/a.git", into: parent)
    XCTAssertNil(target)
  }

  // MARK: - Worktrees

  func testAWorktreeStartsFromARepositoryAndReadsItsRealBranch() async throws {
    let transport = CompanionRPCFixture([
      "worktree.create": [
        [
          "worktree": ["id": "w", "path": "/x/feat-login", "branch": "refs/heads/feat/login-2"],
          "setupReceipt": ["state": "running", "startupPolicy": "wait-for-setup", "terminalHandle": "t"],
          "warning": "Setup was skipped."
        ]
      ]
    ])
    let client = WorktreeClient(transport, capabilities: host(.exactBranch, .repeatableWorktree))
    let made = try await client.create(
      NewOrcaWorktree(
        repository: "r", name: "feat-login", branch: "feat/login", base: "origin/main", setup: .skip,
        agent: "codex", mutation: "m"))
    XCTAssertEqual(made.branch?.label, "feat/login-2")
    XCTAssertEqual(made.warning, "Setup was skipped.")
    XCTAssertTrue(made.waitsForSetup)
    let call = await transport.calls[0]
    XCTAssertEqual(
      call.params,
      [
        "repo": "id:r", "name": "feat-login", "branchNameOverride": "feat/login",
        "branchIntent": "create-exact",
        "baseBranch": "origin/main", "setupDecision": "skip", "clientMutationId": "m", "activate": false,
        "createdWithAgent": "codex"
      ])
  }

  func testALostWorktreeIsAskedForWithTheSameRequest() async throws {
    let made: JSONValue = ["worktree": ["id": "w", "path": "/x/a", "branch": "refs/heads/a"]]
    let transport = CompanionRPCFixture(["worktree.create": [made, made]])
    let draft = NewOrcaWorktree(repository: "r", name: "a", mutation: "m")
    let exact = try await WorktreeClient(
      transport, capabilities: host(.repeatableWorktree, .worktreeRepeatOnly)
    ).repeated(draft)
    XCTAssertEqual(exact?.id, "w")
    let same = try await WorktreeClient(transport, capabilities: host(.repeatableWorktree)).repeated(draft)
    XCTAssertEqual(same?.id, "w")
    let never = try await WorktreeClient(transport, capabilities: host()).repeated(draft)
    XCTAssertNil(never, "an older host would make a second worktree")
    let calls = await transport.calls
    XCTAssertEqual(calls.map { $0.params["clientMutationId"] }, ["m", "m"])
    XCTAssertEqual(calls.map { $0.params["clientMutationReplayOnly"] }, [true, nil])
    await transport.refuse("worktree.create", code: "retry_not_replayable")
    let forgotten = try await WorktreeClient(
      transport, capabilities: host(.repeatableWorktree, .worktreeRepeatOnly)
    ).repeated(draft)
    XCTAssertNil(forgotten)
    await transport.refuse("worktree.create", code: "runtime_error")
    do {
      _ = try await WorktreeClient(transport, capabilities: host(.repeatableWorktree)).repeated(draft)
      XCTFail("the first try failed, and the host says so")
    } catch { XCTAssertEqual((error as? OrcaRpcError)?.code, "runtime_error") }
  }

  func testAnExactBranchNeedsTheFeature() throws {
    let draft = NewOrcaWorktree(repository: "r", name: "a", branch: "b")
    XCTAssertEqual(try draft.fields(host())["branchIntent"], "create-new")
    XCTAssertEqual(try draft.fields(host(.exactBranch))["branchIntent"], "create-exact")
    XCTAssertEqual(
      try NewOrcaWorktree(repository: "r", name: "a").fields(host(.exactBranch))["branchIntent"], "create-new"
    )
    XCTAssertThrowsError(try NewOrcaWorktree(repository: "r", name: "a", base: "-x").fields(host()))
  }

  func testARepositoryThatAsksNeedsAChoice() {
    let asks = OrcaSetupPlan(["setupRunPolicy": "ask", "setupConfig": ["source": "yaml", "command": "make"]])
    XCTAssertTrue(asks.needsChoice)
    XCTAssertFalse(
      OrcaSetupPlan(["setupRunPolicy": "ask", "setupConfig": nil]).needsChoice, "nothing to run")
    XCTAssertFalse(
      OrcaSetupPlan(["setupRunPolicy": "run-by-default", "setupConfig": ["command": "make"]]).needsChoice)
    XCTAssertTrue(OrcaSetupPlan(["hooks": ["scripts": ["setup": "make"]]]).needsChoice, "an older host")
  }

  func testAgentsAreReadForTheRepositoryBeforeAnyWorktreeExists() async throws {
    let transport = CompanionRPCFixture([
      "preflight.detectAgents": [["agents": ["claude", "codex"], "workspaceKind": "git"], ["claude"]],
      "agentSession.agents": [["agents": [["agent": "claude", "capabilities": [:]]]]],
      "repo.searchRefs": [["refs": ["origin/main"], "truncated": true]],
      "repo.baseRefDefault": [["defaultBaseRef": "origin/main", "remoteCount": 1], ["defaultBaseRef": nil]]
    ])
    let client = WorktreeClient(transport, capabilities: host(.projectLaunchContext))
    let agents = try await client.agents(for: "r")
    XCTAssertEqual(agents, ["claude", "codex"])
    let old = try await WorktreeClient(transport, capabilities: host()).agents(for: "r")
    XCTAssertEqual(old, ["claude"])
    let chats = try await client.chatAgents()
    XCTAssertEqual(chats, ["claude"])
    let bases = try await client.bases(of: "r", matching: "ma")
    XCTAssertEqual(bases.refs.map(\.ref), ["origin/main"])
    XCTAssertTrue(bases.isTruncated)
    let base = try await client.defaultBase(of: "r")
    XCTAssertEqual(base?.ref, "origin/main")
    let none = try await client.defaultBase(of: "r")
    XCTAssertNil(none)
    let calls = await transport.calls
    XCTAssertEqual(calls[0].params, ["project": ["repo": "id:r"]])
    XCTAssertEqual(calls[1].params, [:])
  }

  func testABranchIsTakenHereOrOnAnyRemote() throws {
    let found = try OrcaBaseBranches([
      "refs": ["develop", "origin/feat/login"],
      "refDetails": [
        ["refName": "develop", "localBranchName": "develop"],
        ["refName": "origin/feat/login", "localBranchName": "feat/login"]
      ]
    ])
    for name in ["develop", "feat/login", "origin/feat/login"] { XCTAssertTrue(found.hasBranch(named: name)) }
    for name in ["login", "Develop", "feat"] { XCTAssertFalse(found.hasBranch(named: name), name) }
    let older = try OrcaBaseBranches(["refs": ["refs/heads/main"]])
    XCTAssertTrue(older.hasBranch(named: "main"))
    XCTAssertThrowsError(try OrcaBaseBranches(["branches": []]))
  }

  func testABranchNameFollowsGitsRules() {
    for name in ["main", "feat/login-2", "v1.2", "修复/登录", "a@b", "x.locked"] {
      XCTAssertTrue(OrcaBranch.isName(name), name)
    }
    for name in [
      "", "@", "HEAD", "-x", "a b", "a..b", "a/", "/a", "a//b", ".a", "a/.b", "a.lock", "a.lock/b", "a.",
      "a~1", "a^", "a:b", "a?", "a*", "a[b", "a\\b", "a@{1}", "a\u{7F}", "a\n"
    ] {
      XCTAssertFalse(OrcaBranch.isName(name), name)
    }
  }

  // MARK: - Which call starts an Agent

  private var modern: OrcaHostCapabilities {
    host(.agentLaunch, .launchSurface, .launchReplay, .launchChatOptions, .hostedTerminalAgents)
  }

  private func draft(
    _ surface: AgentSurface, agent: String = "codex", new: Bool = false, permission: OrcaPermissionMode? = nil
  ) -> AgentLaunchDraft {
    AgentLaunchDraft(
      agent: agent, surface: surface,
      target: new ? .new(NewOrcaWorktree(repository: "r", name: "n")) : .existing(selector: "id:w"),
      model: "m", effort: "high", permission: permission,
      operation: "1766426305000-0123456789abcdef0123456789abcdef")
  }

  func testRoutesByWhatTheHostCanDo() {
    func route(_ draft: AgentLaunchDraft, _ capabilities: OrcaHostCapabilities) -> AgentLaunchRoute {
      AgentLaunchRoute.choose(draft, capabilities: capabilities)
    }
    XCTAssertEqual(route(draft(.terminal), modern), .launch)
    XCTAssertEqual(route(draft(.chat), modern), .chat)
    XCTAssertEqual(route(draft(.chat, new: true), modern), .launch)
    XCTAssertEqual(route(draft(.terminal), host(.agentLaunch, .hostedTerminalAgents)), .hostedTerminal)
    XCTAssertEqual(route(draft(.terminal, new: true), host(.hostedTerminalAgents)), .worktreeFirst)
    XCTAssertEqual(route(draft(.chat, new: true), host()), .worktreeFirst)
    XCTAssertEqual(route(draft(.terminal), host()), .needsUpdate([.agentLaunch, .launchSurface]))
    XCTAssertEqual(route(draft(.terminal, new: true), host()), .needsUpdate([.agentLaunch, .launchSurface]))
  }

  func testABotsPermissionIsNeverLostOnTheWay() {
    let noChatOptions = host(.agentLaunch, .launchSurface)
    XCTAssertEqual(
      AgentLaunchRoute.choose(draft(.terminal, permission: .ask), capabilities: noChatOptions),
      .needsUpdate([.launchChatOptions]))
    XCTAssertEqual(
      AgentLaunchRoute.choose(
        draft(.terminal, permission: .ask),
        capabilities: host(.agentLaunch, .launchSurface, .hostedTerminalAgents)), .hostedTerminal)
  }

  // MARK: - Starting

  func testOpenCode2CombinedChatLaunchRequiresTheHostFeatureAndNeverEnablesTUI() async throws {
    func sent(_ surface: AgentSurface, _ enabled: Bool, model: String? = "m") async throws -> JSONValue? {
      let caps = host(.agentLaunch, .launchSurface, more: enabled ? ["agent.launch.opencode2-model.v1"] : [])
      let transport = CompanionRPCFixture([
        "agent.launch": [["outcome": ["kind": "structured", "sessionId": "s", "handle": "x"]]]
      ])
      var choice = draft(surface, agent: "opencode2", new: true)
      choice.model = model
      _ = try await AgentLaunchClient(transport, capabilities: caps).launch(choice)
      let params = await transport.calls[0].params
      XCTAssertEqual(params["surface"], .string(surface.rawValue))
      XCTAssertNil(params["chatOptions"])
      return params["sessionOptions"]
    }
    let modernChat = try await sent(.chat, true)
    let oldChat = try await sent(.chat, false)
    let variant = try await sent(.chat, true, model: "m#high")
    let noModel = try await sent(.chat, true, model: nil)
    XCTAssertEqual(modernChat, ["model": "m", "effort": "high"])
    XCTAssertNil(oldChat)
    XCTAssertEqual(variant, ["model": "m#high"])
    XCTAssertNil(noModel)
    for enabled in [true, false] {
      let terminal = try await sent(.terminal, enabled)
      XCTAssertNil(terminal)
    }
    XCTAssertEqual(draft(.chat, agent: "opencode2").options(host()), ["model": "m", "effort": "high"])
  }

  func testATerminalAgentStartsWithItsModelInOneField() async throws {
    let transport = CompanionRPCFixture([
      "agent.launch": [
        [
          "outcome": ["kind": "terminal", "handle": "h", "paneKey": "t:l"], "worktreeId": "w",
          "receipt": ["mode": "terminal", "preferred": "terminal", "reason": "requested", "detail": "…"]
        ]
      ]
    ])
    let result = try await AgentLaunchClient(transport, capabilities: modern).launch(draft(.terminal))
    XCTAssertEqual(result, AgentLaunchResult(outcome: .terminal(handle: "h", pane: "t:l"), worktree: "w"))
    let params = await transport.calls[0].params
    XCTAssertEqual(params["sessionOptions"], ["model": "m", "effort": "high"])
    XCTAssertNil(params["chatOptions"])
    XCTAssertEqual(params["surface"], "terminal")
    XCTAssertEqual(params["target"], ["kind": "existing", "worktree": "id:w"])
  }

  func testAPermissionTravelsWithTheModelNeverApart() async throws {
    let transport = CompanionRPCFixture([
      "agent.launch": [
        ["outcome": ["kind": "terminal", "handle": "h"]], ["outcome": ["kind": "terminal", "handle": "h"]]
      ]
    ])
    let client = AgentLaunchClient(transport, capabilities: modern)
    _ = try await client.launch(draft(.terminal, permission: .ask))
    _ = try await client.launch(draft(.terminal, agent: "cursor", permission: .ask))
    let calls = await transport.calls
    XCTAssertEqual(
      calls[0].params["chatOptions"], ["model": "m", "effort": "high", "permissionMode": "ask"])
    XCTAssertNil(calls[0].params["sessionOptions"])
    XCTAssertEqual(calls[1].params["chatOptions"]?["permissionMode"], "own", "never the host's default")
  }

  func testAChatThatFellBackToATerminalSaysWhy() async throws {
    let transport = CompanionRPCFixture([
      "agent.launch": [
        [
          "outcome": ["kind": "terminal", "handle": "h"], "worktreeId": "w", "warning": "Setup skipped.",
          "receipt": ["mode": "terminal", "preferred": "structured", "detail": "Codex is too old for chat."]
        ],
        [
          "outcome": ["kind": "structured", "sessionId": "s", "handle": "x"],
          "receipt": ["mode": "structured"]
        ],
        ["outcome": ["kind": "later", "handle": "x"]]
      ]
    ])
    let client = AgentLaunchClient(transport, capabilities: modern)
    let terminal = try await client.launch(draft(.chat, new: true))
    XCTAssertEqual(terminal.outcome, .terminal(handle: "h", pane: nil))
    XCTAssertEqual(terminal.fallback, "Codex is too old for chat.")
    XCTAssertEqual(terminal.warning, "Setup skipped.")
    let chat = try await client.launch(draft(.chat, new: true))
    XCTAssertEqual(chat.outcome, .chat(session: "s"))
    XCTAssertNil(chat.fallback)
    do {
      _ = try await client.launch(draft(.chat, new: true))
      XCTFail("an unknown outcome is not a success")
    } catch { XCTAssertEqual(error as? OrcaRpcError, .invalidResponse) }
    let params = await transport.calls[0].params
    XCTAssertEqual(params["target"]?["kind"], "create-worktree")
    XCTAssertEqual(params["target"]?["create"]?["createdWithAgent"], "codex")
    XCTAssertNil(params["target"]?["create"]?["startupAgent"])
  }

  func testAReplayRepeatsTheSameOperationOrNothing() async throws {
    let transport = CompanionRPCFixture([
      "agent.launchReplay": [["outcome": ["kind": "terminal", "handle": "h"]]]
    ])
    let first = draft(.terminal)
    let same = try await AgentLaunchClient(transport, capabilities: modern).replay(first)
    XCTAssertEqual(same?.outcome, .terminal(handle: "h", pane: nil))
    let sent = await transport.calls[0]
    XCTAssertEqual(sent.params["operationId"], .string(first.operation))
    let old = try await AgentLaunchClient(transport, capabilities: host(.agentLaunch)).replay(first)
    XCTAssertNil(old)
    let calls = await transport.calls
    XCTAssertEqual(calls.count, 1, "an older host would start a second Agent")
  }

  func testARefusedQuestionSaysNothingAboutTheFirstTry() async throws {
    let transport = CompanionRPCFixture([:])
    let client = AgentLaunchClient(transport, capabilities: modern)
    for code in [
      "agent_session_operation_unknown", "agent_session_operation_expired", "method_not_found", "forbidden",
      "invalid_argument", "agent_launch_pane_already_live", "agent_launch_session_already_exists"
    ] {
      await transport.refuse("agent.launchReplay", code: code)
      let answer = try await client.replay(draft(.terminal))
      XCTAssertNil(answer, code)
    }
    await transport.refuse("agent.launchReplay", code: "agent_not_found")
    do {
      _ = try await client.replay(draft(.terminal))
      XCTFail("the first try failed for this reason")
    } catch { XCTAssertEqual((error as? OrcaRpcError)?.code, "agent_not_found") }
    XCTAssertTrue(AgentLaunchClient.isUnknown(.timeout))
    XCTAssertTrue(
      AgentLaunchClient.isUnknown(.rpcError(code: "agent_session_operation_unknown", message: "")))
    XCTAssertFalse(AgentLaunchClient.isUnknown(.rpcError(code: "agent_not_found", message: "")))
  }

  func testAnOlderHostStartsATerminalAgentWithItsStrictFields() async throws {
    let transport = CompanionRPCFixture([
      "terminal.createAgentSession": [["terminal": ["handle": "h"], "disposition": "created"]]
    ])
    let client = AgentLaunchClient(transport, capabilities: host(.hostedTerminalAgents))
    let result = try await client.openHostedTerminal(draft(.terminal, permission: .fullAccess))
    XCTAssertEqual(result.outcome, .terminal(handle: "h", pane: nil))
    let params = await transport.calls[0].params
    XCTAssertEqual(Set(params.keys), ["clientOperationId", "worktree", "agent", "launchPreferences"])
    XCTAssertEqual(params["launchPreferences"], ["model": "m", "effort": "high", "mode": "full-access"])
  }

  func testAChatInABotsFolderCarriesTheBotsPermission() async throws {
    let transport = CompanionRPCFixture([
      "agentSession.create": [
        ["ok": true, "value": ["sessionId": "s"]],
        ["ok": false, "refusal": ["code": "agent_session_conflict", "message": "Codex is signed out."]]
      ]
    ])
    let client = AgentLaunchClient(transport, capabilities: host(more: ["agent-session.create-options.v1"]))
    var bot = draft(.chat, permission: .ask)
    bot.target = .existing(selector: "folder:f1")
    let result = try await client.openChat(bot, session: "s")
    XCTAssertEqual(result.outcome, .chat(session: "s"))
    let params = await transport.calls[0].params
    XCTAssertEqual(params["worktree"], "folder:f1")
    XCTAssertEqual(params["options"], ["model": "m", "effort": "high", "permissionMode": "ask"])
    do {
      _ = try await client.openChat(bot)
      XCTFail("refused")
    } catch { XCTAssertEqual((error as? OrcaRpcError)?.hostMessage, "Codex is signed out.") }
    do {
      _ = try await AgentLaunchClient(transport, capabilities: host()).openChat(bot)
      XCTFail("an older host would use its own default permission")
    } catch { XCTAssertEqual((error as? OrcaRpcError)?.code, "client_outdated") }
  }

  // MARK: - What terminals accept

  func testTerminalModelTable() {
    let host = modern
    for agent in ["claude", "codex", "cursor", "grok", "antigravity", "copilot", "codebuddy", "omp", "muse"] {
      XCTAssertTrue(TerminalAgentSupport.acceptsModel(agent, capabilities: host), agent)
      XCTAssertTrue(TerminalAgentSupport.acceptsEffort(agent, model: "m", capabilities: host), agent)
    }
    XCTAssertTrue(TerminalAgentSupport.acceptsModel("gemini", capabilities: host))
    XCTAssertFalse(TerminalAgentSupport.acceptsEffort("gemini", model: "m", capabilities: host))
    XCTAssertFalse(TerminalAgentSupport.acceptsModel("pi", capabilities: host))
    XCTAssertTrue(TerminalAgentSupport.acceptsModel("pi", capabilities: self.host(.launchPiModel)))
    XCTAssertTrue(TerminalAgentSupport.acceptsModel("opencode", capabilities: host))
    XCTAssertFalse(TerminalAgentSupport.acceptsModel("opencode", newWorktree: true, capabilities: host))
    for agent in ["dsh", "aider", "droid"] {
      XCTAssertFalse(TerminalAgentSupport.acceptsModel(agent, capabilities: host), agent)
    }
    XCTAssertFalse(
      TerminalAgentSupport.acceptsEffort("antigravity", model: "gemini-3-high", capabilities: host))
  }

  func testAnUnsupportedPermissionNeverWidens() {
    func sent(_ mode: OrcaPermissionMode, _ agent: String) -> OrcaPermissionMode {
      TerminalAgentSupport.permission(mode, for: agent)
    }
    for agent in ["claude", "claude-agent-teams", "codex", "grok"] { XCTAssertEqual(sent(.ask, agent), .ask) }
    for agent in ["cursor", "gemini", "copilot", "droid", "pi", "someone-new"] {
      XCTAssertEqual(sent(.ask, agent), .own, agent)
    }
    XCTAssertEqual(sent(.acceptEdits, "claude"), .acceptEdits)
    XCTAssertEqual(sent(.acceptEdits, "codex"), .own)
    XCTAssertEqual(sent(.auto, "cursor"), .auto)
    XCTAssertEqual(sent(.auto, "grok"), .own)
    XCTAssertEqual(sent(.fullAccess, "gemini"), .fullAccess)
    XCTAssertEqual(sent(.fullAccess, "pi"), .own)
  }

  /// Orca treats a mode that the Agent lacks as "ask", so a form must not offer it.
  func testWhatAnAgentsChatsCanBeLimitedTo() {
    XCTAssertEqual(ChatAgentSupport.permissions(of: "claude"), [.ask, .acceptEdits, .auto, .fullAccess])
    XCTAssertEqual(ChatAgentSupport.permissions(of: "codex"), [.ask, .auto, .fullAccess])
    XCTAssertEqual(ChatAgentSupport.permissions(of: "hermes"), [.ask, .acceptEdits, .fullAccess])
    XCTAssertEqual(ChatAgentSupport.permissions(of: "opencode"), [.ask, .fullAccess])
    XCTAssertEqual(ChatAgentSupport.permissions(of: "pi"), [])
    for agent in ["muse", "minimax-code"] {
      XCTAssertEqual(ChatAgentSupport.permissions(of: agent), [.ask, .auto, .fullAccess])
      XCTAssertEqual(OrcaComposerOptions.permissions(agent), ["ask", "auto", "full-access"])
    }
    XCTAssertEqual(OrcaComposerOptions.permissions("mimo-code"), ["ask", "full-access"])
    XCTAssertEqual(OrcaComposerOptions.permissions("zcode"), ["ask", "accept-edits", "full-access"])
  }

  // MARK: - Bots

  func testABotNamesItsAgentModelAndPermission() async throws {
    let transport = CompanionRPCFixture([
      "bots.create": [
        [
          "bot": [
            "id": "b", "name": "Release Bot 2", "hostId": "local", "folderWorkspaceId": "f", "agent": "codex",
            "launch": ["model": "m", "options": ["effort": "high"]], "permissionMode": "ask"
          ]
        ]
      ]
    ])
    let bot = try await CompanionRPC(transport).createBot(
      NewOrcaBot(
        name: "Release Bot", agent: "codex", launch: OrcaChatSelection(model: "m", effort: "high"),
        permission: .ask))
    XCTAssertEqual(bot.name, "Release Bot 2", "a taken name gets another one")
    XCTAssertEqual(bot.permission, .ask)
    XCTAssertEqual(bot.launch, OrcaChatSelection(model: "m", effort: "high"))
    let call = await transport.calls[0]
    XCTAssertEqual(
      call.params,
      [
        "name": "Release Bot", "agent": "codex", "launch": ["model": "m", "options": ["effort": "high"]],
        "permissionMode": "ask"
      ])
    XCTAssertEqual(NewOrcaBot(name: String(repeating: "a", count: 80)).fields["name"]?.stringValue?.count, 64)
  }

  func testBotsCanBeTurnedOff() {
    XCTAssertFalse(OrcaBotListSnapshot.parse(["bots": [], "botsEnabled": false]).botsEnabled)
    XCTAssertTrue(OrcaBotListSnapshot.parse(["bots": []]).botsEnabled)
  }

  func testAProjectKeepsItsRepositoriesWithoutAnyWorktree() {
    let catalog = WorkspaceCatalog(
      projects: ["projects": [["id": "p", "displayName": "App", "sourceRepoIds": ["r1", "r2"]]]],
      processes: ["worktrees": []])
    XCTAssertEqual(catalog.projects.first?.repositories, ["r1", "r2"])
  }

  func testAProjectLeavesOutRepositoriesThisComputerDoesNotHave() {
    let catalog = WorkspaceCatalog(
      projects: [
        "projects": [["id": "p", "displayName": "App", "sourceRepoIds": ["here", "ssh", "hidden", "both"]]]
      ],
      processes: ["worktrees": []],
      repositories: [
        "repos": [
          ["id": "here", "path": "/a", "executionHostId": "local"],
          ["id": "ssh", "path": "/b", "connectionId": "box"],
          ["id": "hidden", "path": "/c", "hiddenAt": 5],
          ["id": "both", "path": "/d", "executionHostId": "ssh:box"], ["id": "both", "path": "/e"]
        ]
      ])
    XCTAssertEqual(catalog.projects.first?.repositories, ["here", "both"])
  }
}
