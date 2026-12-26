import Foundation
import OrcaProtocol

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
  }

  mutating func prompt() {
    phase = .prompt
    command = nil
  }

  func row(
    _ id: CompanionTarget, terminal: OrcaTerminal, inspection: TerminalForeground?,
    agent: String?, worktree: String?, sshAlias: String? = nil
  ) -> CompanionRow {
    let isSSHRelay = sshAlias != nil
    let isRemoteSSH = isSSHRelay || terminal.workspace.host.hasPrefix("ssh:")
    let effectiveInspection: TerminalForeground?
    if isSSHRelay {
      // Local PTY inspection on a direct SSH wild terminal only sees macOS `/usr/bin/ssh`,
      // never the remote shell or foreground program inside the SSH session.
      effectiveInspection = nil
    } else if isRemoteSSH, CommandIcons.isSSHTransportCommand(inspection?.command) {
      effectiveInspection = nil
    } else {
      effectiveInspection = inspection
    }
    let remoteSignal =
      isRemoteSSH && effectiveInspection == nil
      ? CommandIcons.remoteTitleSignal(title ?? terminal.title, sshAlias: sshAlias) : nil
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
      && (titleIdle || (!alternate && isSSHRelay && terminal.agentIdentity == nil && agent == nil))
    let idle =
      atPrompt || (phase == .unknown && effectiveInspection?.idle == true) || shellAtPrompt || remoteIdle
    let detectedAgent = idle ? nil : terminal.agentIdentity ?? agent
    let foreground = effectiveInspection?.idle == true ? nil : effectiveInspection?.command
    let process = idle ? nil : command ?? foreground ?? titleCommand ?? detectedAgent
    let enriched = terminal.withMetadata(
      title: title, directory: directoryPath ?? titleDirectory, command: process)
    let name = CommandIcons.title(
      enriched, worktree: isSSHRelay ? nil : worktree, includeWorktreePath: !isSSHRelay)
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
}
