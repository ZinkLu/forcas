import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// A terminal stands where it runs: in its worktree, below its Bot, or in a folder among the projects. The
/// page of terminals has those that belong to none of them.
@MainActor
final class TerminalPlacesTests: XCTestCase {
  private func terminal(
    _ handle: String, in worktree: String, _ more: [String: JSONValue] = [:]
  ) -> JSONValue {
    let fields: [String: JSONValue] = [
      "handle": .string(handle), "ptyId": .string("pty-" + handle), "incarnationId": "i",
      "worktreeId": .string(worktree), "executionHostId": "local", "connected": true, "writable": true
    ]
    return .object(fields.merging(more) { $1 })
  }

  /// East runs these as well as the two of the rig.
  private func list(_ terminals: JSONValue..., on rig: Rig) async throws {
    let known = pairedAnswers("East", project: "App")["terminal.list"]?["terminals"]?.arrayValue ?? []
    await rig.east.peer.on("terminal.list") { _ in ["terminals": .array(known + terminals)] }
    await rig.app.refreshTerminals(on: try XCTUnwrap(rig.app.source(rig.east.id)))
  }

  func testEveryPageListsItsOwnTerminals() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    try await list(terminal("luna", in: "folder:home"), on: rig)
    let shown = rig.app.snapshot
    func terminals(_ groups: [CompanionGroup]) -> [CompanionTarget] {
      groups.flatMap(\.leaves).map(\.id).filter { $0.isTerminal && $0.owner == rig.east.id }
    }
    XCTAssertEqual(terminals(shown.terminals), [rig.east.terminal])
    XCTAssertEqual(terminals(shown.projects), [rig.east.target(.handle("tty"))])
    XCTAssertEqual(terminals(shown.bots), [rig.east.botTerminal("luna")])
  }

  func testProjectTerminalRenameWinsOverCommandsAndLiveTabResetRestoresThem() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let peer = rig.east.peer
    let row = rig.east.target(.pane("t:leaf"))
    let tty = terminal("edit", in: "main", ["tabId": "t", "leafId": "leaf"])
    let fields: [String: JSONValue] = [
      "id": "t::leaf", "type": "terminal", "parentTabId": "t", "leafId": "leaf",
      "terminal": "edit", "title": "vim", "customTitle": "Original"
    ]
    await peer.on("session.tabs.list") { _ in ["worktree": "main", "tabs": [.object(fields)]] }
    await peer.on("terminal.inspectProcess") { _ in
      ["process": ["foregroundProcess": "vim", "runningWork": "running"]]
    }
    await peer.on("terminal.rename") { params in
      ["rename": ["handle": "edit", "tabId": "t", "title": params?["title"] ?? false]]
    }
    try await list(tty, on: rig)
    await app.loadChildren(rig.east.tree)
    await app.select(row)
    XCTAssertEqual(app.selected?.title, "Original")
    XCTAssertEqual(app.selected?.icon, .asset("pencil"))
    let item = try XCTUnwrap(app.renameItem(for: row))
    let problem = await app.rename(item, to: "Build logs")
    XCTAssertNil(problem)
    XCTAssertEqual(app.session.navigation.terminalTab?.title, "Build logs")
    XCTAssertEqual(app.selected?.title, "Build logs")
    XCTAssertEqual(app.selected?.icon, .asset("pencil"))
    let method = "session.tabs.subscribe"
    try await until { await peer.subscribedMethods.contains(method) }
    await peer.emit(
      method: method,
      result: [
        "type": "updated", "worktree": "main",
        "tabs": [.object(fields.merging(["customTitle": .null]) { $1 })]
      ])
    try await until { app.selected?.title == "vim" }
    XCTAssertEqual(app.selected?.icon, .asset("pencil"))
    XCTAssertEqual(app.selection, row)
    await peer.on("session.tabs.list") { _ in ["worktree": "main", "tabs": []] }
    await app.loadChildren(rig.east.tree)
    XCTAssertEqual(app.selected?.title, "vim")
  }

  func testHandleOnlyTerminalKeepsConfirmedTitleOnReloadAndReselection() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let row = rig.east.target(.handle("tty"))
    await rig.east.peer.on("terminal.rename") { params in
      ["rename": ["handle": "tty", "tabId": nil, "title": params?["title"] ?? false]]
    }
    let item = try XCTUnwrap(app.renameItem(for: row))
    let saved = await app.rename(item, to: "Runner")
    XCTAssertNil(saved)
    XCTAssertEqual(app.snapshot.row(row)?.title, "Runner")
    await app.loadChildren(rig.east.tree)
    await app.select(row)
    XCTAssertEqual(app.selected?.title, "Runner")
    await app.select(rig.west.session)
    await app.select(row)
    XCTAssertEqual(app.selected?.title, "Runner")
    let reset = await app.rename(item, to: "")
    XCTAssertNil(reset)
    XCTAssertEqual(app.selected?.title, "app")
  }

  func testBotTerminalTitleSurvivesInventoryAndClearsBackToDirectory() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let row = rig.east.botTerminal("shell-bot")
    let tty = terminal(
      "shell-bot", in: "folder:home",
      [
        "tabId": "t", "leafId": "l", "title": "Pinned", "worktreePath": "/srv/tools"
      ])
    await rig.east.peer.on("session.tabs.list") { _ in
      [
        "worktree": "folder:home",
        "tabs": [
          [
            "type": "terminal", "terminal": "shell-bot", "parentTabId": "t", "leafId": "l",
            "title": "Pinned", "customTitle": "Pinned"
          ]
        ]
      ]
    }
    await rig.east.peer.on("terminal.rename") { params in
      ["rename": ["handle": "shell-bot", "tabId": "t", "title": params?["title"] ?? false]]
    }
    try await list(tty, on: rig)
    await app.select(row)
    let item = try XCTUnwrap(app.renameItem(for: row))
    XCTAssertEqual(item.title, "Pinned")
    XCTAssertTrue(item.accepts("   "))
    let problem = await app.rename(item, to: "Dev shell")
    XCTAssertNil(problem)
    try await list(tty, on: rig)
    XCTAssertEqual(app.selected?.title, "Dev shell")
    let reset = await app.rename(item, to: " \n")
    XCTAssertNil(reset)
    XCTAssertEqual(app.selected?.title, "tools")
    XCTAssertEqual(app.selected?.icon, .asset("terminal"))
    XCTAssertEqual(app.group?.header.title, "East bot")
    await rig.east.peer.on("terminal.rename") { _ in throw OrcaRpcError.timeout }
    let failed = await app.rename(item, to: "Not saved")
    XCTAssertNotNil(failed)
    XCTAssertEqual(app.selected?.title, "tools")
  }

  func testManualTerminalTitleDoesNotChangeOSCActivityOrIcon() throws {
    var tty = try XCTUnwrap(OrcaTerminal(terminal("edit", in: "main")))
    let target = CompanionTarget.terminal(host: "test", handle: tty.id)
    var live = TerminalLiveState()
    live.setTitle("vim", source: .osc)
    live.startCommand("vim main.swift")
    func row() -> CompanionRow {
      live.row(target, terminal: tty, inspection: nil, agent: nil, worktree: "/srv/project")
    }
    tty.customTitle = "Notes"
    XCTAssertEqual(row().title, "Notes")
    XCTAssertEqual(row().icon, .asset("pencil"))
    live.setTitle("git", source: .osc)
    live.startCommand("git status")
    XCTAssertEqual(row().title, "Notes")
    XCTAssertEqual(row().icon, .asset("branch"))
    tty.customTitle = nil
    XCTAssertEqual(row().title, "git")
    live.prompt()
    XCTAssertEqual(row().title, "project")

    let ssh = try XCTUnwrap(OrcaTerminal(terminal("ssh", in: "main", ["title": "vim", "customTitle": "vim"])))
    let remote = TerminalLiveState().row(
      target, terminal: ssh, inspection: nil, agent: nil, worktree: nil, sshAlias: "server")
    XCTAssertEqual(remote.title, "vim")
    XCTAssertEqual(remote.icon, .asset("terminal"))
    XCTAssertEqual(remote.activity, .idle)
  }

  func testDeletingABotClosesItsSelectedTerminalWithoutClosingOtherWorkspaces() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let row = rig.east.botTerminal("luna")
    try await list(terminal("luna", in: "folder:home"), on: rig)
    await app.select(row)
    XCTAssertEqual(app.terminalSelection?.id, "luna")
    let item = try XCTUnwrap(app.managedBot(rig.east.bot))
    await rig.east.peer.on("bots.delete") { _ in ["deleted": true] }
    let deleted = await app.deleteBot(item)
    XCTAssertTrue(deleted)
    XCTAssertNil(app.terminalSelection)
    XCTAssertNil(app.snapshot.row(row))
    XCTAssertFalse(app.quickJump("").contains { $0.id == .show(row) })
    XCTAssertNotNil(app.snapshot.row(rig.east.terminal))
    XCTAssertNotNil(app.selection?.botHeader)
    XCTAssertNotEqual(app.selection?.botHeader, rig.east.bot)
    let closes = await rig.east.peer.calls.filter { $0.method == "terminal.close" }
    XCTAssertTrue(closes.isEmpty, "Only bots.delete owns cleanup on the host")
  }

  func testATerminalOfABotOpensAndClosesBelowItsBot() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    await rig.east.peer.on("terminal.close") { _ in ["close": ["closed": true]] }
    let first = terminal("luna", in: "folder:home")
    try await list(first, on: rig)
    let row = rig.east.botTerminal("luna")
    XCTAssertTrue(app.quickJump("").contains { $0.id == .show(row) && $0.detail == "East bot" })
    await app.select(rig.east.session)
    XCTAssertEqual(app.mode, .projects)
    await app.select(row)
    XCTAssertEqual(app.selection, row)
    XCTAssertEqual(app.mode, .bots)
    XCTAssertEqual(app.group?.id, rig.east.bot)
    XCTAssertEqual(app.terminalSelection?.id, "luna")

    // Another one from there opens in the same folder.
    let second = terminal("next", in: "folder:home")
    await rig.east.peer.on("terminal.create") { _ in ["terminal": second] }
    try await list(first, second, on: rig)
    await app.createTerminal(in: row)
    XCTAssertEqual(app.selection, rig.east.botTerminal("next"))
    let made = await rig.east.peer.calls.filter { $0.method == "terminal.create" }
    XCTAssertEqual(made.map { $0.params?["worktree"] }, ["folder:home"])

    let closed = await app.close(rig.east.botTerminal("next"))
    XCTAssertTrue(closed)
    XCTAssertEqual(app.selection, rig.east.chat, "the Bot's Main Chat")
    XCTAssertNotNil(app.snapshot.row(row))
  }

  func testAFolderWithoutGitStandsAmongTheProjectsWhileATerminalRunsThere() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    let trees = pairedAnswers("East", project: "App")["worktree.ps"]?["worktrees"]?.arrayValue ?? []
    let folder: JSONValue = [
      "worktreeId": "folder:notes", "hostId": "local", "workspaceKind": "folder-workspace",
      "displayName": "Scratch", "path": "/srv/notes"
    ]
    await rig.east.peer.on("worktree.ps") { _ in ["worktrees": .array(trees + [folder])] }
    await rig.east.peer.on("terminal.close") { _ in ["close": ["closed": true]] }
    try await rig.start()
    let app = rig.app
    let place = rig.east.id + "|folder:notes"
    let group = CompanionTarget.host(place)
    let row = CompanionTarget.terminal(host: place, handle: "notes")
    XCTAssertNil(app.snapshot.parent(group))
    try await list(terminal("notes", in: "folder:notes"), on: rig)
    XCTAssertEqual(app.snapshot.parent(row)?.id, group)
    XCTAssertEqual(app.snapshot.parent(row)?.header.title, "Scratch")
    let form = LaunchForm(.anyProject, in: app)
    XCTAssertFalse(form.projects.contains { $0.id == group }, "it has no worktree to start in")

    app.reorder(group, onto: try XCTUnwrap(app.snapshot.projects.first?.id))
    XCTAssertEqual(app.snapshot.projects.first?.id, group)
    await app.select(row)
    XCTAssertEqual(app.selection, row)
    XCTAssertEqual(app.mode, .projects)
    let closed = await app.close(row)
    XCTAssertTrue(closed)
    XCTAssertNil(app.selection)
    XCTAssertNil(app.snapshot.parent(group), "nothing runs there any more")
  }

  func testATerminalThatLosesItsTabKeepsItsRowAndStaysOpen() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    try await list(terminal("kept", in: "main", ["tabId": "t", "leafId": "l"]), on: rig)
    let row = rig.east.target(.pane("t:l"))
    await app.select(row)
    XCTAssertEqual(app.terminalSelection?.id, "kept")

    let lost: [String: JSONValue] = [
      "orphaned": true, "tabId": "pty:pty-kept", "leafId": "pty:pty-kept", "recordedPaneKey": "t:l"
    ]
    try await list(terminal("kept", in: "main", lost), on: rig)
    XCTAssertEqual(app.selection, row)
    await app.loadChildren(rig.east.tree)
    XCTAssertNotNil(app.snapshot.row(row))
    XCTAssertEqual(app.selection, row)

    // Now its process ends too.
    try await list(on: rig)
    XCTAssertNil(app.selection)
    XCTAssertNil(app.snapshot.row(row))
  }

  func testProjectsTerminalsResolveRunningCommandIconsAndIdleFallbackDespiteStaleLaunchAgent()
    async throws
  {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let peer = rig.east.peer
    await peer.on("session.tabs.list") { _ in
      [
        "worktree": "main", "hostId": "local",
        "tabs": [
          [
            "id": "t-idle", "type": "terminal", "parentTabId": "p", "leafId": "idle",
            "terminal": "idle-term", "launchAgent": "codex", "title": "dev@east: ~/app"
          ],
          [
            "id": "t-pnpm", "type": "terminal", "parentTabId": "p", "leafId": "pnpm",
            "terminal": "pnpm-term", "launchAgent": "codex", "title": "pnpm"
          ],
          [
            "id": "t-py", "type": "terminal", "parentTabId": "p", "leafId": "py",
            "terminal": "py-term", "launchAgent": "codex", "title": "python3"
          ],
          [
            "id": "t-vim", "type": "terminal", "parentTabId": "p", "leafId": "vim",
            "terminal": "vim-term", "launchAgent": "codex", "title": "vim"
          ],
          [
            "id": "t-claude", "type": "terminal", "parentTabId": "p", "leafId": "claude",
            "terminal": "claude-term", "launchAgent": "claude", "launchAttested": true, "title": "Claude"
          ],
          [
            "id": "t-codex", "type": "terminal", "parentTabId": "p", "leafId": "codex",
            "terminal": "codex-term", "launchAgent": "codex", "launchAttested": true, "title": "Codex"
          ]
        ]
      ]
    }
    await peer.on("terminal.inspectProcess") { params in
      switch params?["terminal"]?.stringValue {
      case "idle-term":
        return ["process": ["idleShellProven": true]]
      case "pnpm-term":
        return ["process": ["foregroundProcess": "pnpm", "runningWork": "running"]]
      case "py-term":
        return ["process": ["foregroundProcess": "python3", "runningWork": "running"]]
      case "vim-term":
        return ["process": ["foregroundProcess": "vim", "runningWork": "running"]]
      case "claude-term":
        return ["process": ["foregroundProcess": "claude", "runningWork": "running"]]
      case "codex-term":
        return ["process": ["foregroundProcess": "node", "runningWork": "running"]]
      default:
        return ["process": ["idleShellProven": true]]
      }
    }
    try await list(
      terminal("idle-term", in: "main", ["tabId": "p", "leafId": "idle", "title": "dev@east: ~/app"]),
      terminal("pnpm-term", in: "main", ["tabId": "p", "leafId": "pnpm", "title": "pnpm"]),
      terminal("py-term", in: "main", ["tabId": "p", "leafId": "py", "title": "python3"]),
      terminal("vim-term", in: "main", ["tabId": "p", "leafId": "vim", "title": "vim"]),
      terminal(
        "claude-term", in: "main",
        ["tabId": "p", "leafId": "claude", "agentIdentity": "claude", "title": "Claude"]),
      terminal(
        "codex-term", in: "main",
        ["tabId": "p", "leafId": "codex", "agentIdentity": "codex", "title": "Codex"]),
      on: rig)
    await app.loadChildren(rig.east.tree)
    await app.changeMode(.projects)

    func icon(for leaf: String) -> CompanionIcon? {
      app.snapshot.row(rig.east.target(.pane("p:" + leaf)))?.icon
    }
    XCTAssertEqual(icon(for: "idle"), .asset("terminal"))
    XCTAssertEqual(icon(for: "pnpm"), .asset("nodedotjs"))
    XCTAssertEqual(icon(for: "py"), .asset("python"))
    XCTAssertEqual(icon(for: "vim"), .asset("pencil"))
    XCTAssertEqual(icon(for: "claude"), .asset("claude"))
    XCTAssertEqual(icon(for: "codex"), .asset("codex"))

    // Once Codex exits (terminal.list clears agentIdentity and inspectProcess reports an idle shell),
    // the cached Projects tab must fall back to the idle terminal glyph rather than sticking on Codex.
    await peer.on("terminal.inspectProcess") { params in
      if params?["terminal"]?.stringValue == "codex-term" {
        return ["process": ["foregroundProcess": "zsh"]]
      }
      return ["process": ["idleShellProven": true]]
    }
    try await list(
      terminal("codex-term", in: "main", ["tabId": "p", "leafId": "codex", "title": "dev@east: ~/app"]),
      on: rig)
    XCTAssertEqual(icon(for: "codex"), .asset("terminal"))
    XCTAssertEqual(app.snapshot.row(rig.east.target(.pane("p:codex")))?.title, "app")
  }

  func testDirectSSHWildTerminalSkipsLocalSSHInspectionAndTracksRemoteTitles() async throws {
    let rig = try await Rig()
    defer { rig.stop() }
    try await rig.start()
    let app = rig.app
    let local = try XCTUnwrap(app.directory.sources.first(where: \.isLocal))
    let sshTerminal: @Sendable (String) -> JSONValue = { paneTitle in
      [
        "handle": "ssh-1", "ptyId": "pty-ssh-1", "incarnationId": "i-ssh",
        "worktreeId": "global-floating-terminal", "executionHostId": "local",
        "connected": true, "writable": true, "paneTitle": .string(paneTitle),
        "worktreePath": "/Users/mac/local-only"
      ]
    }
    await rig.unix.on("terminal.inspectProcess") { _ in
      ["process": ["foregroundProcess": "ssh", "runningWork": "running"]]
    }
    await rig.unix.on("terminal.list") { _ in ["terminals": [sshTerminal("ssh gpu-01")]] }
    app.aliases = [SSHHost(alias: "gpu-01", hostname: "gpu-01.internal")]
    let created = try XCTUnwrap(OrcaTerminal(sshTerminal("ssh gpu-01")))
    app.sshSessions[app.terminalKey(created, source: local.id)] = "gpu-01"
    await app.changeMode(.term)
    await app.refreshTerminals(on: local)

    let target = CompanionTarget.terminal(host: "alias:gpu-01", handle: "ssh-1")
    XCTAssertEqual(app.snapshot.row(target)?.icon, .asset("terminal"))
    XCTAssertEqual(app.snapshot.row(target)?.title, "gpu-01")
    XCTAssertEqual(app.snapshot.row(target)?.activity, .idle)
    let inspectedSSH = await rig.unix.calls.filter {
      $0.method == "terminal.inspectProcess" && $0.params?["terminal"] == "ssh-1"
    }
    XCTAssertTrue(inspectedSSH.isEmpty)

    for (paneTitle, expectedIcon, expectedTitle, expectedActivity, expectedAgent) in [
      ("dev@gpu-01: ~/train", "terminal", "train", CompanionActivity.idle, nil as String?),
      ("✳ Claude Code", "claude", "claude", .working, "claude"),
      ("main.py (~/train) - VIM", "pencil", "vim", .working, nil),
      ("python3 train.py", "python", "python3", .working, nil),
      ("Codex", "codex", "codex", .working, "codex"),
      ("dev@gpu-01: ~/train", "terminal", "train", .idle, nil)
    ] {
      await rig.unix.on("terminal.list") { _ in ["terminals": [sshTerminal(paneTitle)]] }
      await app.refreshTerminals(on: local)
      let row = try XCTUnwrap(app.snapshot.row(target), paneTitle)
      XCTAssertEqual(row.icon, .asset(expectedIcon), paneTitle)
      XCTAssertEqual(row.title, expectedTitle, paneTitle)
      XCTAssertEqual(row.activity, expectedActivity, paneTitle)
      XCTAssertEqual(row.agent, expectedAgent, paneTitle)
    }
  }
}
