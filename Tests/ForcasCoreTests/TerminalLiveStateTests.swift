import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class TerminalLiveStateTests: XCTestCase {
  func testSparseRecoveryAndSplitMetadataPreserveOnlySameProcessDisplayContext() async throws {
    let old = try TerminalGrid(.init(columns: 80, rows: 24))
    old.write(Data("\u{1b}]2;before\u{7}\u{1b}]7;/prior\u{7}\u{1b}]133;C;cmdline_url=vim\u{7}".utf8))
    let decoder = TerminalDecoder(stream: 6, previousState: old.state)
    func packet(_ opcode: TerminalFrame.Opcode, _ value: JSONValue? = nil) async throws -> TerminalLiveState?
    {
      try await decoder.consume(.init(opcode: opcode, streamID: 6, payload: value?.encodeToData() ?? Data()))
        .state
    }
    let size: JSONValue = ["cols": 88, "rows": 24]
    _ = try await packet(.snapshotStart, size)
    let first = try await packet(.snapshotEnd)
    XCTAssertEqual(first?.workingDirectory, "/prior")
    XCTAssertEqual(first?.title, "before")
    XCTAssertEqual(first?.phase, .unknown)
    XCTAssertNil(first?.command)
    _ = try await packet(.snapshotStart, size)
    _ = try await packet(.metadata, ["cwd": "/new"])
    _ = try await packet(.metadata, ["lastTitle": "new title"])
    let updated = try await packet(.snapshotEnd)
    XCTAssertEqual(updated?.workingDirectory, "/new")
    XCTAssertEqual(updated?.title, "new title")
    _ = try await packet(.snapshotStart, ["cols": 64, "rows": 20, "cwd": nil])
    let cleared = try await packet(.snapshotEnd)
    XCTAssertNil(cleared?.workingDirectory)
    XCTAssertEqual(cleared?.title, "new title")
  }

  func testSnapshotMetadataIsCommittedAtomicallyAndLiveEventsSupersedeIt() async throws {
    let decoder = TerminalDecoder(stream: 9)
    func send(_ opcode: TerminalFrame.Opcode, _ text: String = "") async throws -> TerminalDecoder.Output {
      try await decoder.consume(.init(opcode: opcode, streamID: 9, payload: Data(text.utf8)))
    }
    let meta: JSONValue = ["cols": 80, "rows": 24, "cwd": "/first", "lastTitle": "saved"]
    _ = try await send(.snapshotStart, meta.encodeToString())
    _ = try await send(.snapshotChunk, "\u{1b}]2;history\u{7}\u{1b}]7;/older\u{7}")
    let before = try await decoder.screen()
    XCTAssertNil(before)
    let initial = try await send(.snapshotEnd)
    XCTAssertEqual(initial.state?.title, "saved")
    XCTAssertEqual(initial.state?.workingDirectory, "/first")
    XCTAssertEqual(initial.state?.directorySource, .snapshot)
    let fresh = try await send(.metadata, #"{"cwd":"/metadata"}"#)
    XCTAssertTrue(fresh.changed)
    XCTAssertEqual(fresh.state?.workingDirectory, "/metadata")
    XCTAssertEqual(fresh.state?.directorySource, .metadata)
    XCTAssertEqual(fresh.state?.title, "saved")
    _ = try await send(.output, "\u{1b}]0;build\u{1b}\\\u{1b}]7;file://example/home/dev/")
    let osc = try await send(.output, "New%20Folder\u{7}")
    XCTAssertEqual(osc.state?.directoryPath, "/home/dev/New Folder")
    XCTAssertEqual(osc.state?.title, "build")
    XCTAssertEqual(osc.state?.titleSource, .osc)
    let painted = try await decoder.screen()
    XCTAssertEqual(painted?.state, osc.state)
    _ = try await send(.snapshotStart, meta.encodeToString())
    _ = try await send(.metadata, #"{"cwd":"/newer"}"#)
    let prior = try await decoder.screen()
    XCTAssertEqual(prior, painted)
    let committed = try await send(.snapshotEnd)
    XCTAssertEqual(committed.state?.workingDirectory, "/newer")
    let cleared = try await send(.metadata, #"{"cwd":null}"#)
    XCTAssertNil(cleared.state?.workingDirectory)
  }

  func testSemanticCommandsExitAndIdleOverrideStaleInspectionOnEveryHost() throws {
    let grid = try TerminalGrid(.init(columns: 80, rows: 24))
    func feed(_ text: String) { grid.write(Data(text.utf8)) }
    feed("\u{1b}]7;file://remote/var/tmp/Build%20Root\u{7}\u{1b}]133;A\u{7}")
    let prompt = grid.state
    XCTAssertEqual(prompt.phase, .prompt)
    feed("\u{1b}]133;C;cmdline_url=swift%20test\u{7}")
    let running = grid.state
    XCTAssertEqual(running.phase, .running)
    XCTAssertEqual(running.command, "swift test")
    feed("\u{1b}]133;D;42\u{7}")
    XCTAssertEqual(grid.state.phase, .finished)
    XCTAssertEqual(grid.state.exitCode, 42)
    feed("\u{1b}]133;A\u{7}")
    XCTAssertNil(grid.state.command)
    XCTAssertEqual(grid.state.exitCode, 42)
    feed("\u{1b}]133;C\u{7}")
    XCTAssertNil(grid.state.command)
    XCTAssertNil(grid.state.exitCode)
    for host in ["local", "ssh:relay", "paired"] {
      let terminal = try XCTUnwrap(
        OrcaTerminal([
          "handle": "t", "worktreeId": "w", "executionHostId": .string(host), "ptyId": "shell",
          "incarnationId": "i", "connected": true, "worktreePath": "/stale", "agentIdentity": "codex"
        ]))
      let process = TerminalForeground(
        ["process": ["foregroundProcess": "node", "runningWork": "running"]], terminal: terminal)
      func row(_ state: TerminalLiveState) -> CompanionRow {
        state.row(
          .terminal(host: host, handle: "t"), terminal: terminal, inspection: process,
          agent: nil, worktree: nil)
      }
      XCTAssertEqual(row(prompt).title, "Build Root")
      XCTAssertEqual(row(prompt).icon, .asset("terminal"))
      XCTAssertEqual(row(prompt).activity, .idle)
      XCTAssertEqual(row(running).title, "swift")
      XCTAssertEqual(row(running).icon, .asset("swift"))
      XCTAssertNil(row(running).agent)
      XCTAssertEqual(row(running).activity, .working)
      XCTAssertEqual(row(grid.state).icon, .asset("codex"))
      XCTAssertEqual(row(grid.state).agent, "codex")
      XCTAssertEqual(row(grid.state).activity, .working)
    }
    feed("\u{1b}c")
    XCTAssertEqual(grid.state, TerminalLiveState())
  }

  func testRunningBeforeInspectionDoesNotTreatTheFolderNameAsACommand() throws {
    let terminal = try XCTUnwrap(
      OrcaTerminal([
        "handle": "live", "worktreeId": "w", "executionHostId": "local", "ptyId": "pty",
        "connected": true, "worktreePath": "/home/dev/vim"
      ]))
    var state = TerminalLiveState()
    func current() -> CompanionRow {
      state.row(
        .terminal(host: "local", handle: "live"), terminal: terminal, inspection: nil,
        agent: nil, worktree: nil)
    }
    state.startCommand(nil)
    XCTAssertEqual(current().activity, .working)
    XCTAssertEqual(current().icon, .asset("code-2"))
    state.finishCommand(0)
    XCTAssertEqual(current().icon, .asset("terminal"))
    XCTAssertEqual(current().title, "vim")
  }

  func testExplicitForegroundCommandsAndIdleShellsOverrideStaleAgentIdentity() throws {
    let terminal = try XCTUnwrap(
      OrcaTerminal([
        "handle": "t", "worktreeId": "w", "executionHostId": "local", "ptyId": "pty",
        "incarnationId": "i", "connected": true, "worktreePath": "/home/dev/vim", "agentIdentity": "codex"
      ]))
    let state = TerminalLiveState()
    func project(_ process: [String: JSONValue]) -> CompanionRow {
      let reading = TerminalForeground(["process": .object(process)], terminal: terminal)
      return state.row(
        .worktree(source: "local", key: terminal.workspace, tab: .handle("t")),
        terminal: terminal, inspection: reading, agent: "codex", worktree: "/home/dev/vim")
    }
    let commands: [(String, String, String?)] = [
      ("swift", "swift", nil),
      ("pnpm", "nodedotjs", nil),
      ("vite", "vite", nil),
      ("docker", "docker", nil),
      ("git", "branch", nil),
      ("htop", "activity", nil),
      ("vim", "pencil", nil),
      ("make", "wrench", nil),
      ("ssh", "server", nil),
      ("psql", "database", nil),
      ("claude", "claude", "claude"),
      ("node", "codex", "codex")
    ]
    for (command, expectedIcon, expectedAgent) in commands {
      let row = project(["foregroundProcess": .string(command), "runningWork": "running"])
      XCTAssertEqual(row.icon, .asset(expectedIcon), command)
      XCTAssertEqual(row.agent, expectedAgent, command)
    }
    // Linux/SSH shells without proven-idle still report the shell process with unverifiable work.
    for shell in ["zsh", "-zsh", "/bin/bash", "fish"] {
      let idle = project(["foregroundProcess": .string(shell)])
      XCTAssertEqual(idle.icon, .asset("terminal"), shell)
      XCTAssertNil(idle.agent, shell)
      XCTAssertEqual(idle.activity, .idle, shell)
      XCTAssertEqual(idle.title, "vim", shell)
    }
    // A running shell without an explicit command must not treat the worktree folder name ("vim") as a command.
    let shellRunning = project(["foregroundProcess": "zsh", "runningWork": "running"])
    XCTAssertEqual(shellRunning.icon, .asset("code-2"))
    XCTAssertEqual(shellRunning.title, "vim")
  }

  func testDirectSSHWildTerminalDetectsRemoteCommandsAgentsTmuxAltScreenAndIdleShell() throws {
    let terminal = try XCTUnwrap(
      OrcaTerminal([
        "handle": "ssh-tty", "worktreeId": "global-floating-terminal", "executionHostId": "local",
        "ptyId": "pty-ssh", "incarnationId": "inc-1", "connected": true, "title": "ssh gpu-01",
        "worktreePath": "/Users/localmac/should-not-leak"
      ]))
    // Local PTY inspection on macOS always sees the `/usr/bin/ssh` transport wrapper.
    let localSSH = TerminalForeground(
      ["process": ["foregroundProcess": "ssh", "runningWork": "running"]], terminal: terminal)

    func row(
      _ state: TerminalLiveState = TerminalLiveState(),
      tty: OrcaTerminal = terminal,
      inspection: TerminalForeground? = localSSH,
      sshAlias: String? = "gpu-01"
    ) -> CompanionRow {
      state.row(
        .terminal(host: "alias:gpu-01", handle: tty.id), terminal: tty, inspection: inspection,
        agent: nil, worktree: "/Users/localmac/should-not-leak", sshAlias: sshAlias)
    }

    // Initial wrapper title ("ssh gpu-01") falls back cleanly to idle `>_`, never local `ssh` or local worktreePath.
    let initial = row()
    XCTAssertEqual(initial.icon, .asset("terminal"))
    XCTAssertEqual(initial.activity, .idle)
    XCTAssertEqual(initial.title, "Terminal")
    XCTAssertNil(initial.agent)

    // Remote CLI commands and utilities via OSC 0/2 titles.
    let cliCases: [(String, String, String)] = [
      ("vim main.py", "pencil", "vim"),
      ("main.py (~/project) - VIM", "pencil", "vim"),
      ("init.lua + (~/dotfiles) - NVIM", "pencil", "nvim"),
      ("vim ~/project", "pencil", "vim"),
      ("Forcas — vim main.swift — 120×34", "pencil", "vim"),
      ("python3 train.py", "python", "python3"),
      ("/usr/bin/python3 train.py", "python", "python3"),
      ("docker compose up", "docker", "docker"),
      ("pnpm dev", "nodedotjs", "pnpm"),
      ("htop", "activity", "htop"),
      ("btop++", "activity", "btop"),
      ("nvidia-smi -l 1", "activity", "nvidia-smi"),
      ("swift test --filter Foo", "swift", "swift"),
      ("cargo check", "rust", "cargo"),
      ("git log --oneline", "branch", "git"),
      ("make build", "wrench", "make"),
      ("tail -f /var/log/app.log", "file-text", "tail"),
      ("psql -U postgres", "database", "psql"),
      ("ssh bastion-2", "server", "ssh")
    ]
    for (oscTitle, expectedIcon, expectedTitle) in cliCases {
      let grid = try TerminalGrid(.init(columns: 80, rows: 24))
      grid.write(Data("\u{1b}]2;\(oscTitle)\u{7}".utf8))
      let projected = row(grid.state)
      XCTAssertEqual(projected.icon, .asset(expectedIcon), oscTitle)
      XCTAssertEqual(projected.title, expectedTitle, oscTitle)
      XCTAssertEqual(projected.activity, .working, oscTitle)
      XCTAssertNil(projected.agent, oscTitle)
    }

    // Remote TUI coding agents via OSC 0/2 titles.
    let agentCases: [(String, String)] = [
      ("✳ Claude Code", "claude"),
      ("⠐ Fixing icons | Claude Code", "claude"),
      ("Codex", "codex"),
      ("⠋ Codex", "codex"),
      ("OpenCode", "opencode"),
      ("OC | fix terminal icons", "opencode"),
      ("Done | fix icons | MCode", "minimax-code"),
      ("Gemini - Forcas", "gemini"),
      ("✦ Gemini CLI", "gemini"),
      ("π - Forcas", "pi"),
      ("aider: Forcas", "aider"),
      ("Cursor", "cursor")
    ]
    for (oscTitle, expectedAgent) in agentCases {
      let grid = try TerminalGrid(.init(columns: 80, rows: 24))
      grid.write(Data("\u{1b}]0;\(oscTitle)\u{7}".utf8))
      let projected = row(grid.state)
      XCTAssertEqual(projected.icon, .asset(expectedAgent), oscTitle)
      XCTAssertEqual(projected.agent, expectedAgent, oscTitle)
      XCTAssertEqual(projected.activity, .working, oscTitle)
    }

    // tmux titles (quoted pane title takes precedence; window name catches tools when pane title is shell prompt).
    let tmuxGrid = try TerminalGrid(.init(columns: 80, rows: 24))
    tmuxGrid.write(Data("\u{1b}[?1049h\u{1b}]2;0:vim*\u{7}".utf8))
    XCTAssertEqual(row(tmuxGrid.state).icon, .asset("pencil"))
    XCTAssertEqual(row(tmuxGrid.state).title, "vim")
    tmuxGrid.write(Data("\u{1b}]2;dev:2:node - \"✳ Claude Code\"\u{7}".utf8))
    XCTAssertEqual(row(tmuxGrid.state).icon, .asset("claude"))
    XCTAssertEqual(row(tmuxGrid.state).agent, "claude")
    tmuxGrid.write(Data("\u{1b}]2;dev:1:htop - \"dev@gpu-01: ~/app\"\u{7}".utf8))
    XCTAssertEqual(row(tmuxGrid.state).icon, .asset("activity"))
    XCTAssertEqual(row(tmuxGrid.state).title, "htop")
    tmuxGrid.write(Data("\u{1b}]2;dev:0:zsh* - \"dev@gpu-01: ~/app\"\u{7}".utf8))
    XCTAssertEqual(row(tmuxGrid.state).icon, .asset("terminal"))
    XCTAssertEqual(row(tmuxGrid.state).activity, .idle)
    XCTAssertEqual(row(tmuxGrid.state).title, "app")

    // Idle remote shell prompt titles (including folders named after tools/agents) fall back to `>_`.
    let idleCases: [(String, String)] = [
      ("dev@gpu-01: ~/project", "project"),
      ("dev@gpu-01:~/codex", "codex"),
      ("~/repos/Forcas", "Forcas"),
      ("..rces/Forcas", "Forcas"),
      ("fish ~/project", "project"),
      ("Forcas — -zsh — 120×34", "Forcas"),
      ("/home/dev/go project", "go project"),
      ("-zsh", "Terminal"),
      ("Go Home", "Terminal"),
      ("Make sure", "Terminal")
    ]
    for (oscTitle, expectedTitle) in idleCases {
      let grid = try TerminalGrid(.init(columns: 80, rows: 24))
      grid.write(Data("\u{1b}]2;\(oscTitle)\u{7}".utf8))
      let projected = row(grid.state)
      XCTAssertEqual(projected.icon, .asset("terminal"), oscTitle)
      XCTAssertEqual(projected.activity, .idle, oscTitle)
      XCTAssertEqual(projected.title, expectedTitle, oscTitle)
      XCTAssertNil(projected.agent, oscTitle)
    }

    // Silent remote shell entering/leaving DEC alternate screen (e.g. htop/less on default Ubuntu bash).
    let altGrid = try TerminalGrid(.init(columns: 80, rows: 24))
    altGrid.write(Data("\u{1b}]0;ubuntu@gpu-01: ~/repo\u{7}".utf8))
    XCTAssertEqual(row(altGrid.state).icon, .asset("terminal"))
    XCTAssertEqual(row(altGrid.state).activity, .idle)
    altGrid.write(Data("\u{1b}[?1049h".utf8))
    XCTAssertTrue(altGrid.state.alternate)
    XCTAssertEqual(row(altGrid.state).icon, .asset("code-2"))
    XCTAssertEqual(row(altGrid.state).activity, .working)
    XCTAssertEqual(row(altGrid.state).title, "repo")
    altGrid.write(Data("\u{1b}[?1049l".utf8))
    XCTAssertFalse(altGrid.state.alternate)
    XCTAssertEqual(row(altGrid.state).icon, .asset("terminal"))
    XCTAssertEqual(row(altGrid.state).activity, .idle)

    // OSC 133 C without cmdline_url still resolves the OSC 2 title instead of local `ssh`, and 133 D/A returns to idle.
    let osc133 = try TerminalGrid(.init(columns: 80, rows: 24))
    osc133.write(Data("\u{1b}]7;file://gpu-01/srv/app\u{7}\u{1b}]133;C\u{7}\u{1b}]2;✳ Claude Code\u{7}".utf8))
    XCTAssertEqual(row(osc133.state).icon, .asset("claude"))
    XCTAssertEqual(row(osc133.state).activity, .working)
    osc133.write(Data("\u{1b}]133;D;0\u{7}\u{1b}]133;A\u{7}".utf8))
    XCTAssertEqual(row(osc133.state).icon, .asset("terminal"))
    XCTAssertEqual(row(osc133.state).activity, .idle)
    XCTAssertEqual(row(osc133.state).title, "app")

    // Orca-managed `ssh:<target>` terminal falls back to OSC title when inspection is unverifiable or reports relay `ssh`.
    let managedSSH = try XCTUnwrap(
      OrcaTerminal([
        "handle": "m-tty", "worktreeId": "global-floating-terminal", "executionHostId": "ssh:box",
        "ptyId": "pty-m", "incarnationId": "inc-m", "connected": true, "title": "OC | remote fix",
        "worktreePath": "/srv/remote-repo"
      ]))
    let relayReading = TerminalForeground(
      ["process": ["foregroundProcess": "ssh", "runningWork": "running"]], terminal: managedSSH)
    for reading in [nil, relayReading] {
      let projected = TerminalLiveState().row(
        .terminal(host: "local|ssh:box", handle: "m-tty"), terminal: managedSSH, inspection: reading,
        agent: nil, worktree: nil)
      XCTAssertEqual(projected.icon, .asset("opencode"))
      XCTAssertEqual(projected.agent, "opencode")
      XCTAssertEqual(projected.activity, .working)
    }
    let realReading = TerminalForeground(
      ["process": ["foregroundProcess": "docker", "runningWork": "running"]], terminal: managedSSH)
    let realProjected = TerminalLiveState().row(
      .terminal(host: "local|ssh:box", handle: "m-tty"), terminal: managedSSH, inspection: realReading,
      agent: nil, worktree: nil)
    XCTAssertEqual(realProjected.icon, .asset("docker"))
    XCTAssertEqual(realProjected.title, "docker")
  }
}
