import Foundation
import OrcaProtocol
import XCTest

final class CompanionRPCTests: XCTestCase {
  func testWorktreeLabelsRemoveOneLeadingNamespaceAndKeepWireRefs() throws {
    for (raw, label) in [
      ("refs/heads/main", "main"),
      ("refs/heads/ZinkLu/fix-pi-and-frontend", "ZinkLu/fix-pi-and-frontend"),
      ("refs/remotes/origin/feature/x", "origin/feature/x"),
      ("topic/refs/heads/main", "topic/refs/heads/main"),
      ("refs/heads/refs/heads/topic", "refs/heads/topic")
    ] {
      let tree = try XCTUnwrap(OrcaWorkspace(["worktreeId": "w", "branch": .string(raw)]))
      XCTAssertEqual(tree.name, label)
      XCTAssertEqual(tree.branch, raw)
    }
    let custom = OrcaWorkspace(["worktreeId": "w", "branch": "refs/heads/main", "displayName": "Release"])
    XCTAssertEqual(custom?.name, "Release")
    let path = OrcaWorkspace(["worktreeId": "w", "displayName": "  ", "path": "/tmp/Forcas"])
    XCTAssertEqual(path?.name, "Forcas")
  }

  func testCreateWorktreePreservesSelectedRemoteRef() async throws {
    let transport = CompanionRPCFixture(["worktree.create": [["worktree": ["id": "new"]]]])
    let branch = OrcaBranch("refs/remotes/origin/feature/x")
    _ = try await worktrees(transport).create(
      NewOrcaWorktree(repository: "r", name: "next", base: branch.ref))
    let calls = await transport.calls
    XCTAssertEqual(calls.first?.params["baseBranch"], "refs/remotes/origin/feature/x")
  }

  private func worktrees(_ transport: CompanionRPCFixture) -> WorktreeClient {
    WorktreeClient(transport, capabilities: OrcaHostCapabilities(status: [:]))
  }

  private func terminal(_ incarnation: String = "first") -> JSONValue {
    [
      "handle": "task", "tabId": "t", "leafId": "leaf", "executionHostId": "local",
      "worktreeId": "global-floating-terminal",
      "incarnationId": .string(incarnation), "ptyId": "p", "connected": true, "writable": true,
      "agentIdentity": "claude", "worktreePath": "/Users/dev/src"
    ]
  }

  func testStandaloneTerminalRequiresFreshConnectedProcessAndValidatesBeforeClose() async throws {
    let transport = CompanionRPCFixture([
      "terminal.create": [["terminal": terminal()]],
      "terminal.list": [["terminals": [terminal()]], ["terminals": [terminal()]]],
      "terminal.close": [["close": ["closed": true]]]
    ])
    let rpc = CompanionRPC(transport)
    let value = try await rpc.createTerminal(sshAlias: "alice@gpu-01", mutationID: "event")
    XCTAssertTrue(value.writable)
    XCTAssertEqual(value.agentIdentity, "claude")
    XCTAssertNil(value.command)
    XCTAssertNil(value.currentDirectory)
    XCTAssertEqual(value.workingDirectory, "/Users/dev/src")
    try await rpc.close(value)
    let requests = await transport.calls
    XCTAssertEqual(
      requests.map(\.method), ["terminal.create", "terminal.list", "terminal.list", "terminal.close"])
    let launch = try XCTUnwrap(requests.first?.params)
    XCTAssertEqual(launch["command"], "exec /usr/bin/ssh -- alice@gpu-01")
    XCTAssertNil(launch["title"])
    XCTAssertEqual(launch["startupCommandDelivery"], "shell-ready")
    XCTAssertEqual(launch["worktree"], "id:global-floating-terminal")
    XCTAssertEqual(launch["keepOpen"], true)
    XCTAssertEqual(launch["terminalKittyKeyboardProtocol"], true)
    XCTAssertEqual(launch["terminalColorQueryReplies"]?["background"], "#07080b")
    XCTAssertEqual(launch["presentation"], "background")
    XCTAssertEqual(launch["clientMutationId"], "event")
    XCTAssertEqual(launch["focus"], false)
    XCTAssertEqual(requests[1].params["requireFreshPtyLiveness"], true)
    XCTAssertEqual(requests[1].params["handles"], ["task"])
    XCTAssertEqual(requests.last?.params, ["terminal": "task", "expectedIncarnationId": "first"])
  }

  func testSSHMasterIsPrivateToTheInteractiveLoginAndDoesNotPinThePaneTitle() async throws {
    let transport = CompanionRPCFixture([
      "terminal.create": [["terminal": terminal()]], "terminal.list": [["terminals": [terminal()]]]
    ])
    let control = TerminalSSHControl()
    XCTAssertNotEqual(control.path, TerminalSSHControl().path)
    XCTAssertLessThan(control.path.utf8.count + 17, 104)
    _ = try await CompanionRPC(transport).createTerminal(sshAlias: "user@box", sshControl: control)
    let requests = await transport.calls
    let launch = try XCTUnwrap(requests.first?.params)
    XCTAssertEqual(
      launch["command"]?.stringValue,
      "exec /usr/bin/ssh -o ControlMaster=yes -o ControlPersist=no -S \(control.path) -- user@box")
    XCTAssertNil(launch["title"])
    XCTAssertEqual(launch["startupCommandDelivery"], "shell-ready")
  }

  func testReusedHandleOrUntrustedAliasCannotMutate() async throws {
    let transport = CompanionRPCFixture(["terminal.list": [["terminals": [terminal("second")]]]])
    let rpc = CompanionRPC(transport)
    do {
      _ = try await rpc.createTerminal(sshAlias: "bad host")
      XCTFail("Invalid host accepted")
    } catch OrcaRpcError.invalidResponse {}
    do {
      try await rpc.close(XCTUnwrap(OrcaTerminal(terminal())))
      XCTFail("Reused process was targeted")
    } catch OrcaRpcError.invalidResponse {}
    let calls = await transport.calls
    XCTAssertEqual(calls.map(\.method), ["terminal.list"])
  }

  func testClearBufferRevalidatesTheHandleBeforeMutatingHostHistory() async throws {
    let transport = CompanionRPCFixture([
      "terminal.list": [["terminals": [terminal()]], ["terminals": [terminal("replacement")]]],
      "terminal.clearBuffer": [["clear": ["handle": "task", "cleared": true]]]
    ])
    let rpc = CompanionRPC(transport)
    let value = try XCTUnwrap(OrcaTerminal(terminal()))
    try await rpc.clearBuffer(value)
    do {
      try await rpc.clearBuffer(value)
      XCTFail("Reused terminal must keep its history")
    } catch OrcaRpcError.invalidResponse {}
    let calls = await transport.calls
    XCTAssertEqual(calls.map(\.method), ["terminal.list", "terminal.clearBuffer", "terminal.list"])
    XCTAssertEqual(calls[1].params, ["terminal": "task"])
  }

  func testInspectionChecksIncarnationAndOnlyProvenIdle() throws {
    let current = try XCTUnwrap(OrcaTerminal(terminal()))
    XCTAssertNil(TerminalForeground(["process": ["ptyIncarnationId": "different"]], terminal: current))
    XCTAssertNil(TerminalForeground(["process": ["verdict": "unverifiable"]], terminal: current))
    let foreground = TerminalForeground(
      [
        "process": [
          "foregroundProcess": "swift", "cwd": "/src",
          "ptyIncarnationId": "first", "ptyId": "p", "runningWork": "running"
        ]
      ], terminal: current)
    XCTAssertEqual(foreground?.command, "swift")
    XCTAssertEqual(foreground?.work, .running)
    XCTAssertEqual(foreground?.idle, false)
    XCTAssertEqual(TerminalForeground(["process": ["idleShellProven": true]], terminal: current)?.idle, true)
  }

  func testServeForegroundCompatibilityPairUsesPositiveChildrenOnly() throws {
    let current = try XCTUnwrap(OrcaTerminal(terminal()))
    var process: [String: JSONValue] = [
      "foregroundProcess": "vim", "hasChildProcesses": true,
      "foregroundProcessEvidence": [
        "verdict": "live", "processName": "vim", "ptyId": "task", "ptyIncarnationId": "first"
      ]
    ]
    func reading() -> TerminalForeground? {
      TerminalForeground(["process": .object(process)], terminal: current)
    }
    XCTAssertEqual(reading()?.command, "vim")
    XCTAssertEqual(reading()?.work, .running)
    process["hasChildProcesses"] = false
    XCTAssertEqual(reading()?.work, .unverifiable)
    process["hasChildProcesses"] = true
    process["childProcessEvidence"] = "unverifiable"
    XCTAssertEqual(reading()?.work, .unverifiable)
    process["runningWork"] = "idle"
    XCTAssertEqual(reading()?.work, .idle)
  }

  func testTerminalMetadataBelongsToStreamAndFencedProcessInspection() throws {
    var raw = try XCTUnwrap(terminal().objectValue)
    raw["cwd"] = "/stale"
    raw["foregroundCommand"] = "stale"
    raw["foregroundProcess"] = "stale"
    let tty = try XCTUnwrap(OrcaTerminal(.object(raw)))
    XCTAssertNil(tty.currentDirectory)
    XCTAssertNil(tty.command)
    let display = tty.withMetadata(title: "build", directory: "/tmp", command: "swift")
    XCTAssertTrue(tty.isSameProcess(as: display))
    XCTAssertEqual(display.workingDirectory, "/tmp")
    let evidence: JSONValue = [
      "ptyId": "task", "ptyIncarnationId": "first", "verdict": "live", "processName": "python3"
    ]
    let result = TerminalForeground(["process": ["foregroundProcessEvidence": evidence]], terminal: tty)
    XCTAssertEqual(result?.command, "python3")
    XCTAssertEqual(result?.work, .unverifiable)
    let wrong: JSONValue = ["ptyId": "task", "ptyIncarnationId": "second", "verdict": "observed"]
    XCTAssertNil(TerminalForeground(["process": ["foregroundObservation": wrong]], terminal: tty))
    raw["verdict"] = "unverifiable"
    XCTAssertFalse(try XCTUnwrap(OrcaTerminal(.object(raw))).writable)
    raw["verdict"] = "exited"
    XCTAssertFalse(try XCTUnwrap(OrcaTerminal(.object(raw))).connected)
  }

  func testProjectIconsKeepCanonicalMetadataAndFallbacks() {
    let result = WorkspaceCatalog(
      projects: [
        "projects": [
          [
            "id": "one", "displayName": "My project", "sourceRepoIds": ["r"],
            "repoIcon": ["type": "lucide", "name": "Code2"], "badgeColor": "#585F6E"
          ],
          ["id": "two", "avatar": ["type": "emoji", "emoji": "🧑‍💻"]],
          ["id": "three", "icon": ["type": "letters", "text": "Foobar"], "color": "#ffffff"],
          ["id": "four", "repoIcon": ["type": "image", "src": "data:image/png;base64,cw=="]],
          ["id": "five"]
        ]
      ],
      processes: ["worktrees": [["worktreeId": "main", "hostId": "local", "repoId": "r"]]])
    XCTAssertEqual(
      result.projects.map(\.icon),
      [
        .lucide("Code2"), .emoji("🧑‍💻"), .letters("Fo"), .image("data:image/png;base64,cw=="), nil
      ])
    XCTAssertEqual(result.projects.first?.badgeColor, "#585F6E")
    XCTAssertEqual(result.projects.first?.workspaces.first?.id, .init(host: "local", worktree: "main"))
    XCTAssertEqual(result.projects[2].badgeColor, "#ffffff")
    XCTAssertNil(OrcaProjectIcon(["type": "image", "src": "file:///tmp/local.png"]))
    XCTAssertNil(OrcaProjectIcon(["type": "lucide", "name": "../invalid"]))
  }

  func testChatCloseNeedsOneVerifiedTabEvenForBotFolders() async throws {
    let tree = try XCTUnwrap(OrcaWorkspace(["worktreeId": "w", "hostId": "local"]))
    let tab: JSONValue = ["type": "agent-session", "sessionId": "s", "id": "t"]
    let incomplete: JSONValue = ["worktree": "w", "tabs": .array([tab]), "agentSessionsUnverifiable": true]
    XCTAssertFalse(tree.acceptsTabSnapshot(incomplete))
    XCTAssertTrue(tree.tabs(snapshot: incomplete, agents: nil, terminals: []).isEmpty)
    let cases: [JSONValue] = [
      incomplete, ["worktree": "w", "tabs": [], "agentSessionsUnverifiable": true],
      ["worktree": "w", "tabs": .array([tab]), "agentSessionsUnverifiable": "false"],
      ["worktree": "w", "tabs": []], ["worktree": "other", "tabs": .array([tab])],
      ["worktree": "w", "hostId": "wrong", "tabs": .array([tab])],
      ["worktree": "w", "tabs": .array([tab, tab])],
      ["worktree": "w", "tabs": .array([tab, ["type": "agent-session", "id": "t2", "sessionId": "s"]])],
      ["worktree": "w", "tabs": [["type": "agent-session", "sessionId": "s", "id": "t", "closed": true]]],
      ["worktree": "w", "tabs": [["type": "agent-session", "sessionId": "s", "id": "t", "hostId": "other"]]]
    ]
    for bot in [true, false] {
      let client = CompanionRPCFixture(["session.tabs.list": cases])
      let rpc = CompanionRPC(client)
      // The final read throws after all the malformed and ambiguous answers.
      for _ in 0...cases.count {
        do {
          if bot {
            _ = try await rpc.closeBotChat("s", in: tree.id)
          } else {
            try await rpc.closeChat("s", in: tree)
          }
          XCTFail("Unverified close succeeded")
        } catch CompanionRPC.TabError.unverified {}
      }
      do {
        if bot { _ = try await rpc.closeBotChat("s", in: nil) } else { try await rpc.closeChat("s") }
        XCTFail("Missing workspace")
      } catch CompanionRPC.TabError.unverified {}
      let calls = await client.calls
      XCTAssertEqual(calls.map(\.method), Array(repeating: "session.tabs.list", count: cases.count + 1))
    }
  }

  func testBotProjectBranchAndChatOperationsKeepHostScope() async throws {
    let origin = try XCTUnwrap(OrcaWorkspace(["worktreeId": "w", "repoId": "r", "hostId": "ssh:box"]))
    let transport = CompanionRPCFixture([
      "bots.create": [["bot": ["id": "bot1"]]],
      "repo.add": [["repo": ["id": "r", "path": "/tmp/example"]]],
      "worktree.create": [["worktree": ["id": "tree"]]],
      "session.tabs.list": [
        [
          "worktree": "w", "hostId": "ssh:box",
          "tabs": [
            ["type": "agent-session", "sessionId": "chat", "id": "surface"]
          ]
        ]
      ],
      "session.tabs.close": [["closed": true]]
    ])
    let rpc = CompanionRPC(transport)
    let bot = try await rpc.createBot(name: "Test", agent: "codex")
    let projects = ProjectClient(transport, capabilities: OrcaHostCapabilities(status: [:]), isPaired: true)
    let project = try await projects.add("/tmp/example", isRepository: true).id
    let tree = try await worktrees(transport).create(
      NewOrcaWorktree(
        repository: "r", repositoryHost: "ssh:box", name: "feature", base: "main", mutation: "w1")
    ).id
    try await rpc.closeChat("chat", in: origin)
    XCTAssertEqual(bot, "bot1")
    XCTAssertEqual(project, "r")
    XCTAssertEqual(tree, "tree")
    let calls = await transport.calls
    XCTAssertEqual(calls.count, 5)
    XCTAssertEqual(calls[2].params["repoHostId"], "ssh:box")
    XCTAssertEqual(calls[2].params["baseBranch"], "main")
    XCTAssertEqual(calls[2].params["repo"], "id:r")
    XCTAssertNil(calls[2].params["createdWithAgent"])
    XCTAssertEqual(calls[4].params, ["worktree": "w", "tabId": "surface", "reason": "user"])
    XCTAssertFalse(calls.contains { $0.method == "agentSession.close" })
  }

  func testBackgroundStructuredChatWorktreeLeavesInitialSurfaceToCaller() async throws {
    let transport = CompanionRPCFixture(["worktree.create": [["worktree": ["id": "new"]]]])
    _ = try await worktrees(transport).create(
      NewOrcaWorktree(repository: "r", name: "branch", base: "main", agent: "codex"))
    let calls = await transport.calls
    let request = try XCTUnwrap(calls.first?.params)
    XCTAssertEqual(request["createdWithAgent"], "codex")
    XCTAssertEqual(request["activate"], false)
    XCTAssertNil(request["startupAgent"])
    XCTAssertNil(request["startupCommand"])
    XCTAssertEqual(calls.count, 1)
  }
}

extension CompanionRPCTests {
  func testSSHConfigLinkIsExplicitAndUnique() async throws {
    let target: JSONValue = [
      "id": "box", "label": "Team", "configHost": "studio", "host": "studio.example",
      "port": 22, "username": "worker"
    ]
    let transport = CompanionRPCFixture([
      "ssh.listEditableTargets": [
        ["targets": [target]], ["targets": [target, target]], ["targets": [target]]
      ]
    ])
    let client = CompanionRPC(transport)
    let found = try await client.sshConfiguration(for: "box")
    let duplicate = try await client.sshConfiguration(for: "box")
    let byLabel = try await client.sshConfiguration(for: "Team")
    XCTAssertEqual(found?.alias, "studio")
    XCTAssertNil(duplicate)
    XCTAssertNil(byLabel)
  }
}
