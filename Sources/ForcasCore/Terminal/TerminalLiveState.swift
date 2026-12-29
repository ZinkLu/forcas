import Foundation
import OrcaProtocol

private extension OrcaTerminal {
  /// Without paneTitle, terminal.list can report the user's label in place of a command.
  var shellTitle: String? { title == customTitle ? nil : title }
}

/// In-band shell facts belong to one PTY incarnation. Host observations supplement shells
/// without markers and OSC 133 C events which omit the command (including Orca's wrapper).
public struct TerminalLiveState: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    case unknown
    case prompt
    case running
    case finished
  }

  public enum Source: Equatable, Sendable { case snapshot, metadata, osc }

  public internal(set) var title: String?
  public internal(set) var titleSource: Source?
  public internal(set) var workingDirectory: String?
  public internal(set) var directorySource: Source?
  public internal(set) var phase: Phase = .unknown
  public internal(set) var command: String?
  public internal(set) var exitCode: Int?
  public internal(set) var alternate = false
  /// An OSC title can outlive its command. Only a later title can start another one.
  private var completedTitle = false

  /// Preserve the raw OSC 7 URI on the screen. Use its decoded path for display on all hosts.
  public var directoryPath: String? {
    guard let workingDirectory else { return nil }
    guard workingDirectory.hasPrefix("file:") else { return workingDirectory }
    guard let parts = URLComponents(string: workingDirectory), !parts.path.isEmpty,
      parts.path.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    return parts.path
  }

  mutating func startCommand(_ text: String?) {
    phase = .running
    command = text
    exitCode = nil
  }

  mutating func finishCommand(_ code: Int?) {
    phase = .finished
    command = nil
    exitCode = code
    completedTitle = true
  }

  mutating func prompt() {
    phase = .prompt
    command = nil
    completedTitle = true
  }

  mutating func setTitle(_ value: String?, source: Source?) {
    if source == nil || source == .osc || value != title { completedTitle = false }
    title = value
    titleSource = source
  }

  mutating func inheritTitle(from prior: TerminalLiveState) {
    title = prior.title
    titleSource = prior.titleSource
    completedTitle = prior.completedTitle
  }

  mutating func setAlternate(_ value: Bool, previousTitle: String?) {
    if alternate && !value && previousTitle == title { completedTitle = true }
    alternate = value
  }

  func row(
    _ id: CompanionTarget, terminal: OrcaTerminal, inspection: TerminalForeground?,
    agent: String?, worktree: String?, sshAlias: String? = nil, remote: SSHForeground? = nil,
    lastDirectory: String? = nil
  ) -> CompanionRow {
    if let sshAlias {
      return sshRow(
        id, terminal: terminal, alias: sshAlias, observation: remote, lastDirectory: lastDirectory)
    }
    let isRemoteSSH = terminal.workspace.host.hasPrefix("ssh:")
    let effectiveInspection: TerminalForeground?
    if isRemoteSSH, CommandIcons.isSSHTransportCommand(inspection?.command) {
      effectiveInspection = nil
    } else {
      effectiveInspection = inspection
    }
    let remoteSignal =
      isRemoteSSH && effectiveInspection == nil
      ? CommandIcons.remoteTitleSignal(title ?? terminal.shellTitle) : nil
    let titleCommand: String?
    let titleIdle: Bool
    let titleDirectory: String?
    switch remoteSignal {
    case .command(let cmd):
      titleCommand = cmd
      titleIdle = false
      titleDirectory = nil
    case .idle(let directory, let insideMultiplexer):
      titleCommand = nil
      titleIdle = insideMultiplexer || !alternate
      titleDirectory = directory
    case nil:
      titleCommand = nil
      titleIdle = false
      titleDirectory = nil
    }
    let atPrompt = phase == .prompt || phase == .finished
    let shellAtPrompt =
      phase == .unknown && effectiveInspection?.work != .running
      && effectiveInspection?.command.map(CommandIcons.isShell) == true
    let remoteIdle =
      isRemoteSSH && effectiveInspection == nil && phase == .unknown && titleCommand == nil
      && titleIdle
    let idle =
      atPrompt || (phase == .unknown && effectiveInspection?.idle == true) || shellAtPrompt || remoteIdle
    let detectedAgent = idle ? nil : terminal.agentIdentity ?? agent
    let foreground = effectiveInspection?.idle == true ? nil : effectiveInspection?.command
    let process = idle ? nil : command ?? foreground ?? titleCommand ?? detectedAgent
    let enriched = terminal.withMetadata(
      title: title, directory: directoryPath ?? titleDirectory, command: process)
    let name = CommandIcons.title(enriched, worktree: worktree)
    let known = CommandIcons.name(process, detectedAgent: command == nil ? detectedAgent : nil)
    let utility = process.flatMap(CommandIcons.utility)
    let remoteFullScreen = isRemoteSSH && effectiveInspection == nil && alternate
    let running =
      !idle
      && (phase == .running || effectiveInspection?.work == .running || remoteFullScreen
        || known != "terminal" || utility != nil)
    let icon = running && known == "terminal" ? (utility ?? "code-2") : known
    // The session picker prefers row.agent over row.icon. Keep both projections in sync
    // when a shell starts a new foreground command before Orca refreshes its agent identity.
    return CompanionRow(
      id, title: name, icon: .asset(icon), activity: running ? .working : .idle,
      agent: CommandIcons.agent(icon))
  }

  /// A local shell can send OSC 7, A/B and C (with or without the exec line) and then
  /// replace itself with ssh. There is no matching D. None of these are remote work.
  private func sshRow(
    _ id: CompanionTarget, terminal: OrcaTerminal, alias: String, observation: SSHForeground?,
    lastDirectory: String?
  ) -> CompanionRow {
    let signal =
      CommandIcons.remoteTitleSignal(title, sshAlias: alias)
      ?? CommandIcons.remoteTitleSignal(terminal.shellTitle, sshAlias: alias)
    var titleCommand: String?
    var titleDirectory: String?
    var muxPrompt = false
    switch signal {
    case .command(let name) where !completedTitle: titleCommand = name
    case .idle(let path, let mux):
      titleDirectory = path
      muxPrompt = mux
    default: break
    }
    let semantic = command.flatMap {
      CommandIcons.isSSHLaunch($0, alias: alias) || CommandIcons.isShell($0) ? nil : $0
    }
    let process: String?
    if let observation {
      // The TTY owner is authoritative, except for a multiplexer (whose active pane
      // is on another TTY) or an interpreter running a named coding agent.
      if let name = observation.command, ["tmux", "screen", "ssh"].contains(name) {
        process = muxPrompt ? nil : titleCommand ?? name
      } else if let name = observation.command, CommandIcons.isAgentRuntime(name.lowercased()),
        let titleCommand, CommandIcons.agent(CommandIcons.name(titleCommand)) != nil
      {
        process = titleCommand
      } else {
        process = observation.command
      }
    } else {
      process = semantic ?? titleCommand
    }
    let running = process != nil || (alternate && !muxPrompt && observation == nil)
    let known = CommandIcons.name(process)
    let icon = running && known == "terminal" ? (process.flatMap(CommandIcons.utility) ?? "code-2") : known
    let directory = observation?.directory ?? remoteDirectory ?? titleDirectory ?? lastDirectory
    return CompanionRow(
      id,
      title: terminal.customTitle ?? process.flatMap(CommandIcons.executable) ?? CommandIcons.folder(
        directory) ?? alias,
      icon: .asset(icon), activity: running ? .working : .idle, agent: CommandIcons.agent(icon))
  }

  var remoteDirectory: String? {
    guard let workingDirectory else { return nil }
    if workingDirectory.hasPrefix("file:") {
      guard !TerminalLinkCandidate.localHost(URLComponents(string: workingDirectory)?.host) else {
        return nil
      }
    } else if directorySource != .osc {
      // A bare snapshot cwd belongs to the local floating PTY.
      return nil
    }
    return directoryPath
  }
}
