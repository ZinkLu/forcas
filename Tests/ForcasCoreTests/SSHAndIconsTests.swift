import CryptoKit
import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class SSHAndIconsTests: XCTestCase {
  func testConfigIncludesAreSortedRelativeToSSHAndCycleBounded() throws {
    let home = URL.temporaryDirectory.appending(
      path: "Forcas-ssh-" + UUID().uuidString, directoryHint: .isDirectory)
    let root = home.appending(path: ".ssh", directoryHint: .isDirectory)
    let files = FileManager.default
    try files.createDirectory(at: root.appending(path: "parts/"), withIntermediateDirectories: true)
    defer { try? files.removeItem(at: home) }
    func store(_ name: String, _ source: String) throws {
      try source.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    try store(
      "config",
      #"""
      Include parts/*.conf "names with spaces" missing/*.cfg
      Host gpu-* !gpu-02
        Port = 2200
      Host *
        User anyone
        Port 22
      """#)
    try store(
      "parts/20.conf",
      #"""
      Host GPU-01 gpu-02
        Hostname %h.cluster
      Host test-?? !test-qa
        User ignored
      Match exec "a command"
        Port 1
      """#)
    try store(
      "parts/10.conf",
      #"""
      include config
      Include ~/.ssh/dev
      Host gpu-01
        User="builder" # inline
      """#)
    try store("dev", "Host dev\n HostName dev.internal\n Port 2222\n")
    try store("names with spaces", "Host scratch\n  User ops\n  HostName scratch.lan\n")
    let hosts = SSHConfig(root: root).read()
    XCTAssertEqual(hosts.map(\.alias), ["dev", "gpu-01", "gpu-02", "scratch"])
    XCTAssertEqual(hosts.first, SSHHost(alias: "dev", hostname: "dev.internal", user: "anyone", port: 2222))
    XCTAssertEqual(
      hosts[1], SSHHost(alias: "gpu-01", hostname: "gpu-01.cluster", user: "builder", port: 2200))
    XCTAssertEqual(hosts[2], SSHHost(alias: "gpu-02", hostname: "gpu-02.cluster", user: "anyone", port: 22))
    XCTAssertEqual(hosts[3], SSHHost(alias: "scratch", hostname: "scratch.lan", user: "ops", port: 22))
    XCTAssertTrue(SSHConfig(root: home).read().isEmpty)
  }

  func testManualHostsAndFuzzySearch() throws {
    for value in ["dev", "dev.ops@box-2", "ops@10.2.1.3", "::1", "u@fe80::10"] {
      XCTAssertTrue(SSHHost.isSafeAlias(value))
    }
    for value in [
      "", "*", "db-*", "!", "-oExample", "user@-option", "a@", "@a", "a@b@c", "foo bar", "a/b", "a\nb", "a;b",
      "a$(b)"
    ] {
      XCTAssertFalse(SSHHost.isSafeAlias(value))
    }
    XCTAssertNil(FuzzySearch.score("nth", in: "node"))
    XCTAssertEqual(FuzzySearch.score(" ", in: ""), 0)
    XCTAssertGreaterThan(
      try XCTUnwrap(FuzzySearch.score("GPU", in: "gpu-01")),
      try XCTUnwrap(FuzzySearch.score("g p u", in: "graphics processing unit")))
    XCTAssertNotNil(FuzzySearch.score("sub", in: "Subscriptions"))
  }

  func testDirectShellDoesNotOverrideSSHSharingOptOutsOrRemoteCommands() throws {
    let root = URL.temporaryDirectory.appending(path: "ssh-options-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let contents = """
      Host host-* !host-safe
        ControlMaster no
      Host disabled
        ControlPath none
      Host gated
        ControlMaster autoask
      Host appliance
        RemoteCommand connect
      Host *
        ProxyJump bastion
        ControlMaster auto
      """
    try Data(contents.utf8).write(to: root.appending(path: "config"))
    let config = SSHConfig(root: root)
    for host in ["user@host-prod", "disabled", "gated", "appliance"] {
      XCTAssertFalse(config.allowsTerminalControl(host))
    }
    XCTAssertTrue(config.allowsTerminalControl("host-safe"))
    XCTAssertTrue(config.allowsTerminalControl("user@lab"))
  }

  func testForegroundIdentityPrecedesAgentAndCommandAliases() throws {
    let samples = [
      "SWIFT test": "swift", "sudo env DEBUG=1 /usr/bin/xcodebuild test": "swift",
      "docker compose ps": "docker", "kubectl get pods": "docker", "vite dev": "vite",
      "pnpm build": "nodedotjs", "node server.js": "nodedotjs", "git worktree list": "branch",
      "gh pr view": "branch",
      "nvidia-smi -l 1": "activity", "htop": "activity", "tail -f out": "file-text", "less": "file-text",
      "python3.12 -m venv .venv": "python", "cargo check": "rust", "codex-cli": "codex",
      "claude-code": "claude", "terminal-custom": "terminal", "cursor-agent": "cursor", "agy": "antigravity"
    ]
    for (command, icon) in samples { XCTAssertEqual(CommandIcons.name(command), icon, command) }
    XCTAssertEqual(CommandIcons.name("node", detectedAgent: "codex-acp"), "codex")
    XCTAssertEqual(CommandIcons.name(nil, detectedAgent: "claude"), "claude")
    XCTAssertEqual(CommandIcons.name(nil), "terminal")
    let terminal = try XCTUnwrap(
      OrcaTerminal([
        "handle": "one", "worktreeId": "main", "title": "swift test"
      ])
    ).withMetadata(title: nil, directory: "/Users/alice/scratch", command: "swift")
    XCTAssertEqual(CommandIcons.title(terminal), "swift")
    XCTAssertEqual(CommandIcons.title(terminal, process: "/bin/zsh"), "scratch")
    XCTAssertEqual(CommandIcons.title(terminal, process: "bash", cwd: "/home/ops/sandbox"), "sandbox")
    XCTAssertEqual(CommandIcons.title(terminal, process: "shell", cwd: "/var/tmp"), "tmp")
    XCTAssertEqual(CommandIcons.title(terminal, process: "docker"), "docker")
  }

  func testTerminalLabelsPreferLiveCommandsAndOnlyTheCurrentFolder() throws {
    let prompt = "dev@lab-1: ~/orca/workspaces/Fireside/tavern-card-design-v2"
    let tty = try XCTUnwrap(
      OrcaTerminal([
        "handle": "t", "worktreeId": "w", "title": .string(prompt), "worktreePath": "/tmp/other"
      ]))
    XCTAssertEqual(CommandIcons.title(tty), "tavern-card-design-v2")
    XCTAssertEqual(tty.title, prompt)
    XCTAssertEqual(tty.workingDirectory, "/tmp/other")
    for (cwd, title) in [
      ("/home/dev/", "~"), ("/Users/dev", "~"), ("~", "~"), ("/", "/"),
      ("~/repos/Forcas/", "Forcas"), ("/Users/dev/scratch", "scratch")
    ] {
      XCTAssertEqual(CommandIcons.title(tty, process: "-zsh", cwd: cwd), title)
    }
    XCTAssertEqual(CommandIcons.title(tty, process: "/usr/bin/ssh user@lab-1"), "ssh")
    XCTAssertEqual(CommandIcons.title(tty, process: "/usr/bin/swift test --filter Foo"), "swift")
    XCTAssertEqual(CommandIcons.title(tty, process: #""/Tool Chain/bin/node" /tmp/run.js"#), "node")
    let local = try XCTUnwrap(
      OrcaTerminal(["handle": "h", "worktreeId": "w", "title": "dev@mac: ~/src/Forcas"]))
    XCTAssertEqual(CommandIcons.title(local), "Forcas")
    let unknown = try XCTUnwrap(
      OrcaTerminal(["handle": "h", "worktreeId": "w", "title": "unverified --argument /private/dir"]))
    XCTAssertEqual(CommandIcons.title(unknown), "Terminal")
    XCTAssertEqual(CommandIcons.title(unknown, worktree: "/src/repo"), "repo")
  }

  func testRegistryOnlyAcceptsOfficialSVGURLs() {
    let base = "https://cdn.agentclientprotocol.com/registry/v1/latest/"
    let registry = AgentIconRegistry.parse([
      "agents": [
        ["id": "claude-acp", "icon": .string(base + "claude.svg")],
        ["id": "gemini", "icon": "https://cdn.agentclientprotocol.com/not-registry/x.svg"],
        ["id": "untrusted", "icon": "https://cdn.agentclientprotocol.com.example.net/registry/x.svg"],
        ["id": "wrong", "icon": .string(base + "logo.png")], ["id": "missing"],
        ["id": "file", "icon": "file:///tmp/x.svg"]
      ]
    ])
    XCTAssertEqual(registry, ["claude-acp": URL(string: base + "claude.svg")!])
    XCTAssertFalse(AgentIconRegistry.isSVG(Data("not svg".utf8)))
    XCTAssertFalse(AgentIconRegistry.isSVG(Data(repeating: 0, count: 262_145)))
  }
}

extension SSHAndIconsTests {
  @MainActor
  func testSSHGroupsRestoreOnlyForTheExactLocallyStartedTerminal() throws {
    let prefs = TestPreferences()
    func terminal(_ instance: String = "first", scope: String = "global-floating-terminal") throws
      -> OrcaTerminal
    {
      try XCTUnwrap(
        OrcaTerminal([
          "worktreeId": .string(scope), "executionHostId": "local", "handle": "term-1", "ptyId": "pty-1",
          "incarnationId": .string(instance), "tabId": "tab-1", "leafId": "leaf-1",
          "title": "ssh different-host", "connected": true
        ]))
    }
    let tty = try terminal()
    let history = SSHSessionLinks(prefs)
    history.record(tty, runtime: nil, alias: "dev")
    history.record(try terminal(scope: "workspace"), runtime: "local", alias: "dev")
    history.record(tty, runtime: "local", alias: "-p2222")
    XCTAssertTrue(prefs.lists.isEmpty)
    let socket = TerminalSSHControl()
    history.record(tty, runtime: "local", alias: "me@gpu-01", control: socket)
    XCTAssertFalse(prefs.lists.values.flatMap { $0 }.joined().contains("pty-1"))
    let restart = SSHSessionLinks(prefs)
    XCTAssertTrue(restart.restore([tty], runtime: nil).isEmpty)
    XCTAssertEqual(restart.restore([tty], runtime: "local"), ["term-1": "me@gpu-01"])
    XCTAssertEqual(restart.control(for: tty, runtime: "local"), socket)
    XCTAssertNil(restart.control(for: tty, runtime: "different"))
    XCTAssertNil(restart.control(for: try terminal("second"), runtime: "local"))
    XCTAssertTrue(restart.restore([try terminal("second")], runtime: "local").isEmpty)
    XCTAssertNil(restart.control(for: tty, runtime: "local"))
    XCTAssertTrue(SSHSessionLinks(prefs).restore([tty], runtime: "local").isEmpty)
    history.record(tty, runtime: "local", alias: "dev")
    XCTAssertTrue(SSHSessionLinks(prefs).restore([tty], runtime: "new-local").isEmpty)
    history.record(tty, runtime: "local", alias: "test")
    history.forget(tty, runtime: "local")
    XCTAssertTrue(SSHSessionLinks(prefs).restore([tty], runtime: "local").isEmpty)
  }

  @MainActor
  func testAnSSHTerminalKeepsItsHostWhenItLosesItsTab() throws {
    let prefs = TestPreferences()
    var raw: [String: JSONValue] = [
      "worktreeId": "global-floating-terminal", "executionHostId": "local", "handle": "term-1",
      "ptyId": "pty-1", "incarnationId": "first", "tabId": "tab-1", "leafId": "leaf-1", "connected": true
    ]
    let tabbed = try XCTUnwrap(OrcaTerminal(.object(raw)))
    raw["orphaned"] = true
    raw["tabId"] = "pty:pty-1"
    raw["leafId"] = "pty:pty-1"
    let orphan = try XCTUnwrap(OrcaTerminal(.object(raw)))
    SSHSessionLinks(prefs).record(tabbed, runtime: "local", alias: "dev")
    for tty in [orphan, tabbed] {
      XCTAssertEqual(SSHSessionLinks(prefs).restore([tty], runtime: "local"), ["term-1": "dev"])
    }

    // Earlier versions put the pane into the name. Such a link is found once more, and saved without it.
    let parts = ["local", "term-1", "pty-1", "first", "tab-1", "leaf-1"]
    let name = Data(SHA256.hash(data: Data(parts.map { "\($0.utf8.count):\($0)" }.joined().utf8)))
    let key = "companion.sshInstances"
    let record = #"{"process":"\#(name.base64EncodedString())","alias":"old"}"#
    prefs.lists[key] = [record]
    XCTAssertEqual(SSHSessionLinks(prefs).restore([tabbed], runtime: "local"), ["term-1": "old"])
    XCTAssertNotEqual(prefs.lists[key], [record])
    XCTAssertEqual(SSHSessionLinks(prefs).restore([orphan], runtime: "local"), ["term-1": "old"])
  }
}

extension SSHAndIconsTests {
  func testOrcaLinkRequiresTheSameLocalOpenSSHConfiguration() throws {
    let registered = try XCTUnwrap(
      OrcaSSHConfigLink([
        "id": "target", "label": "Other", "configHost": "Dev", "host": "dev.example",
        "port": 22, "username": "work"
      ]))
    let host = SSHHost(alias: "dev", hostname: "dev.example")
    XCTAssertTrue(host.matches(registered, defaultUser: "work"))
    XCTAssertFalse(host.matches(registered, defaultUser: "guest"))
    XCTAssertFalse(SSHHost(alias: "Other", hostname: "dev.example", user: "work").matches(registered))
    XCTAssertFalse(SSHHost(alias: "dev", hostname: "test.example", user: "work").matches(registered))
    XCTAssertFalse(
      SSHHost(alias: "dev", hostname: "dev.example", user: "work", port: 2200).matches(registered))
    XCTAssertNil(OrcaSSHConfigLink(["id": "new", "label": "dev"]))
    XCTAssertNil(
      OrcaSSHConfigLink([
        "configHost": "-dev", "host": "dev.example", "port": 22, "username": "work"
      ]))
    XCTAssertFalse(CompanionHost(id: "remote", source: "peer", title: "Local", connected: true).local)
  }
}
