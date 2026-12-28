import Foundation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

@MainActor
final class SSHForegroundTests: XCTestCase {
  func testLocalExecAndPromptCannotLatchEitherSidebarField() throws {
    let tty = try XCTUnwrap(
      OrcaTerminal([
        "handle": "tty", "worktreeId": "global-floating-terminal", "executionHostId": "local",
        "connected": true, "ptyId": "pty", "incarnationId": "i", "paneTitle": "ssh gpu",
        "worktreePath": "/Users/mac/secret"
      ]))
    let grid = try TerminalGrid(.init(columns: 80, rows: 24))
    func feed(_ text: String) { grid.write(Data(text.utf8)) }
    func expect(_ icon: String, _ title: String, _ observed: String? = nil) {
      let remote = observed.flatMap { SSHForeground(Data("forcas-tty\t\($0)\t/srv/remote\n".utf8)) }
      let row = grid.state.row(
        .terminal(host: "alias:gpu", handle: tty.id), terminal: tty, inspection: nil,
        agent: nil, worktree: nil, sshAlias: "gpu", remote: remote)
      XCTAssertEqual(row.title, title)
      XCTAssertEqual(row.icon, .asset(icon))
      XCTAssertEqual(row.activity, icon == "terminal" ? .idle : .working)
    }

    feed("\u{1b}]7;file://localhost/Users/mac/secret\u{7}\u{1b}]133;A\u{7}\u{1b}]133;B\u{7}")
    feed("\u{1b}]2;exec /usr/bin/ssh -o ControlMaster=yes -S /tmp/socket -- gpu\u{7}")
    feed("\u{1b}]133;C;cmdline_url=exec%20/usr/bin/ssh%20--%20gpu\u{7}")
    XCTAssertEqual(grid.state.command, "exec /usr/bin/ssh -- gpu")
    expect("terminal", "gpu")
    feed("\u{1b}]0;me@gpu: ~/project\u{7}")
    expect("terminal", "project")
    expect("activity", "htop", "htop")
    expect("python", "python3", "python3")
    expect("code-2", "sleep", "sleep")
    expect("terminal", "remote", "-bash")
    feed("\u{1b}[?1049h\u{1b}]2;Codex\u{7}")
    expect("codex", "codex")
    expect("codex", "codex", "node")
    expect("code-2", "sleep", "sleep")
    feed("\u{1b}[?1049l")
    expect("terminal", "gpu")
    feed("\u{1b}]7;file://gpu/srv/Build%20Root\u{7}\u{1b}]133;A\u{7}")
    expect("terminal", "Build Root")
    feed("\u{1b}]2;vim main.swift\u{7}")
    expect("pencil", "vim")
    feed("\u{1b}]133;D;0\u{7}\u{1b}]133;A\u{7}")
    expect("terminal", "Build Root")
    feed("\u{1b}]133;C;cmdline_url=swift%20test\u{7}")
    expect("swift", "swift")
  }

  func testProbeSelectsOnlyTheSiblingTTYAndItsForegroundGroup() async throws {
    // Run the actual sh/awk program with Linux and BSD ps layouts. Another login for
    // the same account owns a different PTY and must never supply the result.
    func run(_ rows: String, linux: Bool = true) async throws -> SSHForeground? {
      let fixture = """
        ps() {
          printf '%s\\n' "  $$ 42 42 -1 ? /bin/sh" '42 41 42 -1 ? fish' '41 1 41 -1 ? sshd-session'
          printf '%s\\n' '61 1 61 -1 ? sshd' '62 61 62 63 pts/4 bash' '63 62 63 63 pts/4 htop'
          printf '%s\\n' '\(rows)'
        }
        readlink() { \(linux ? "echo '/srv/with spaces'" : "return 1"); }
        lsof() { printf '%s\\n' 'p52' 'fcwd' 'n/Users/me/src'; }

        """
      let data = try await LocalCommand.run(
        executable: "/bin/sh", arguments: ["-c", fixture + SSHForegroundProbe.program], input: Data(),
        limit: 4096, timeout: .seconds(2))
      return SSHForeground(data)
    }
    let result = try await run("52 41 52 53 pts/1 bash\n53 52 53 53 pts/1 python3\n54 52 54 53 pts/1 git")
    XCTAssertEqual(result?.command, "python3")
    XCTAssertEqual(result?.directory, "/srv/with spaces")
    let idle = try await run("52 41 52 52 ttys001 /bin/zsh", linux: false)
    XCTAssertNil(idle?.command)
    XCTAssertEqual(idle?.directory, "/Users/me/src")
    for rows in [
      "52 41 52 63 pts/1 bash",
      "52 41 52 52 pts/1 bash\n53 41 53 53 pts/2 sh",
      "52 41 52 -1 ? bash"
    ] {
      do {
        _ = try await run(rows)
        XCTFail("Accepted a missing, cross-TTY or ambiguous foreground process")
      } catch is LocalCommand.Exit {}
    }
  }

  func testMissingMasterCannotFallBackToAnIndependentLoginOrUntrustedOutput() async throws {
    let socket = TerminalSSHControl()
    XCTAssertFalse(SSHForegroundProbe.available(socket))
    let reading = try await SSHForegroundProbe.read(socket)
    XCTAssertNil(reading)
    let arguments = SSHForegroundProbe.arguments(socket)
    XCTAssertEqual(Array(arguments.prefix(5)), ["-F", "/dev/null", "-nT", "-S", socket.path])
    for flag in [
      "BatchMode=yes", "ProxyCommand=/usr/bin/false", "ControlMaster=no", "ClearAllForwardings=yes"
    ] {
      XCTAssertTrue(arguments.contains(flag))
    }
    for data in [
      "banner\nforcas-tty\tvim\t/home\n", "forcas-tty\tsh;echo\t/home\n",
      "forcas-tty\tvim file\t/home\n", "forcas-tty\tvim\t/home/\u{1b}x\n",
      "forcas-tty\tvim\t../unknown\n", "forcas-tty\tvim\t/home\nextra\n"
    ] {
      XCTAssertNil(SSHForeground(Data(data.utf8)))
    }
  }

  func testTransientFailureKeepsTheLastRowButRefusalStopsRequests() async throws {
    let count = OSAllocatedUnfairLock(initialState: 0)
    var updates = 0
    let monitor = SSHForegroundMonitor(
      TerminalSSHControl(),
      read: { _ in
        let index = count.withLock {
          $0 += 1
          return $0
        }
        if index == 1 { return SSHForeground(Data("forcas-tty\tvim\t/repo\n".utf8)) }
        if index == 2 { throw OrcaRpcError.timeout }
        throw LocalCommand.Exit(status: 255)
      },
      changed: { updates += 1 })
    monitor.refresh()
    try await until { updates == 1 }
    monitor.refresh()
    try await until { count.withLock { $0 } == 2 }
    XCTAssertEqual(monitor.observation?.command, "vim")
    XCTAssertEqual(updates, 1)
    try await until {
      monitor.refresh()
      return updates == 2
    }
    XCTAssertNil(monitor.observation)
    monitor.refresh()
    await Task.yield()
    XCTAssertEqual(count.withLock { $0 }, 3)
  }

  func testLateProbeCannotOverwriteANewerPrompt() async throws {
    let pending = OSAllocatedUnfairLock<CheckedContinuation<SSHForeground?, Never>?>(initialState: nil)
    let monitor = SSHForegroundMonitor(
      TerminalSSHControl(),
      read: { _ in
        await withCheckedContinuation { callback in pending.withLock { $0 = callback } }
      },
      changed: { XCTFail("Retired reply published a row") })
    monitor.refresh()
    try await until { pending.withLock { $0 != nil } }
    var live = TerminalLiveState()
    live.setTitle("dev@box: ~/repo", source: .osc)
    live.prompt()
    monitor.observe(live, after: TerminalLiveState(), alias: "box")
    let waiting = try XCTUnwrap(pending.withLock { $0 })
    waiting.resume(returning: SSHForeground(Data("forcas-tty\tvim\t/old\n".utf8)))
    await Task.yield()
    XCTAssertNil(monitor.observation)
    XCTAssertEqual(monitor.lastDirectory, "~/repo")
  }
}
