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
    agent: String?, worktree: String?
  ) -> CompanionRow {
    let atPrompt = phase == .prompt || phase == .finished
    let idle = atPrompt || (phase == .unknown && inspection?.idle == true)
    let detectedAgent = idle ? nil : terminal.agentIdentity ?? agent
    let foreground = inspection?.idle == true ? nil : inspection?.command
    let process = idle ? nil : command ?? foreground ?? detectedAgent
    let enriched = terminal.withMetadata(title: title, directory: directoryPath, command: process)
    let name = CommandIcons.title(enriched, worktree: worktree)
    let known = CommandIcons.name(process, detectedAgent: command == nil ? detectedAgent : nil)
    let running = !idle && (phase == .running || inspection?.work == .running || known != "terminal")
    let icon = running && known == "terminal" ? Self.utilityIcon(process == nil ? "" : name) : known
    // The session picker prefers row.agent over row.icon. Keep both projections in sync
    // when a shell starts a new foreground command before Orca refreshes its agent identity.
    return CompanionRow(
      id, title: name, icon: .asset(icon), activity: running ? .working : .idle,
      agent: CommandIcons.agent(icon))
  }

  private static func utilityIcon(_ name: String) -> String {
    switch name.lowercased() {
    case "vi", "vim", "nvim", "nano", "emacs", "hx", "micro": "pencil"
    case "fzf", "fd", "find", "ag": "search"
    case "ssh", "mosh", "sftp", "scp": "server"
    case "curl", "wget", "http": "globe"
    case "psql", "sqlite3", "mysql", "redis-cli": "database"
    case "make", "cmake", "ninja", "just": "wrench"
    default: "code-2"
    }
  }
}
