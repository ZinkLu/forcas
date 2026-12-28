import Darwin
import Foundation
import OrcaProtocol

/// An observation from the other end of one specific interactive SSH connection.
/// A nil command means a verified shell. No observation means we must rely on the VT.
struct SSHForeground: Equatable, Sendable {
  let command: String?
  let directory: String?

  init?(_ data: Data) {
    guard data.count <= 4096, let line = String(data: data, encoding: .utf8),
      line.last == "\n"
    else { return nil }
    let fields = line.dropLast().split(separator: "\t", omittingEmptySubsequences: false)
    guard fields.count == 3, fields[0] == "forcas-tty", (1...128).contains(fields[1].utf8.count),
      fields[1].allSatisfy({ $0.isLetter || $0.isNumber || "._+-".contains($0) }),
      fields[2].isEmpty || fields[2].hasPrefix("/"),
      fields[2].rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    let name = String(fields[1])
    command = CommandIcons.isShell(name) ? nil : name
    directory = fields[2].isEmpty ? nil : String(fields[2])
  }
}

/// OpenSSH owns the socket for the lifetime of the interactive client (ControlPersist=no).
/// Never borrow the file browser's shared master, even for the same user and host.
enum SSHForegroundProbe {
  static func prepare(_ alias: String) async -> TerminalSSHControl? {
    guard SSHConfig().allowsTerminalControl(alias), SSHFileTransport.controlSocketPath() != nil else {
      return nil
    }
    return TerminalSSHControl()
  }

  static func available(_ control: TerminalSSHControl) -> Bool {
    var info = Darwin.stat()
    return lstat(TerminalSSHControl.directory, &info) == 0 && info.st_uid == getuid()
      && (info.st_mode & (S_IFMT | 0o777)) == (S_IFDIR | 0o700)
      && lstat(control.path, &info) == 0 && info.st_uid == getuid() && (info.st_mode & S_IFMT) == S_IFSOCK
  }

  static func remove(_ control: TerminalSSHControl) {
    // Normally ssh has already unlinked it. Also cover a PTY killed without a clean SSH exit.
    if available(control) { unlink(control.path) }
  }

  static func arguments(_ control: TerminalSSHControl) -> [String] {
    // ssh -S alone reconnects if the master disappears. Never authenticate again, run Match
    // or ProxyJump again, allocate another PTY, or send bytes to a forced command's stdin.
    [
      "-F", "/dev/null", "-nT", "-S", control.path, "-o", "ControlMaster=no", "-o", "BatchMode=yes",
      "-o", "ProxyCommand=/usr/bin/false", "-o", "ClearAllForwardings=yes", "--", "forcas.invalid",
      "/bin/sh -c '" + program.replacingOccurrences(of: "'", with: "'\\''") + "'"
    ]
  }

  static func read(_ control: TerminalSSHControl) async throws -> SSHForeground? {
    guard available(control) else { return nil }
    let data = try await LocalCommand.run(
      executable: "/usr/bin/ssh", arguments: arguments(control), input: Data(), limit: 4096,
      timeout: .seconds(2))
    guard let observation = SSHForeground(data) else { throw OrcaRpcError.invalidResponse }
    return observation
  }

  /// The probe and the login are sibling channels under the same sshd session process.
  /// Resolve its *one* PTY, then its foreground process group. Never guess from a user's
  /// newest shell or read argv/environment. Missing tools or ambiguous ownership fail closed.
  static let program = #"""
    export LC_ALL=C
    pair=$(ps -U "$(id -u)" -o pid=,ppid=,pgid=,tpgid=,tty=,comm= | awk -v probe="$$" '
      {
        parent[$1]=$2; group[$1]=$3; fg[$1]=$4; tty[$1]=$5
        sub(/^.*\//, "", $6); sub(/^tmux:$/, "tmux", $6); name[$1]=$6
      }
      END {
        for (i=0; i<4; i++) {
          owner=parent[probe]
          if (owner+0 <= 1) exit 1
          if (name[owner] ~ /^sshd(-session)?:?$/) break
          probe=owner
        }
        if (i==4) exit 1
        for (p in parent) if (parent[p]==owner && p!=probe && fg[p]+0>0 && tty[p] !~ /^\?/) {
          if (login) exit 1
          login=p
        }
        if (!login) exit 1
        leader=fg[login]
        if (tty[leader]!=tty[login] || group[leader]!=leader || !name[leader]) exit 1
        print login, name[leader]
      }') || exit 1
    pid=${pair%% *}
    cmd=${pair#* }
    dir=$(readlink "/proc/$pid/cwd" 2>/dev/null) ||
      dir=$(lsof -nP -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n\//\//p')
    printf 'forcas-tty\t%s\t%s\n' "$cmd" "$dir"
    """#
}

/// One coalesced read per live PTY. Newer VT evidence wins over a reply already in flight.
@MainActor
final class SSHForegroundMonitor {
  typealias Reader = @Sendable (TerminalSSHControl) async throws -> SSHForeground?
  let control: TerminalSSHControl
  private let read: Reader
  private let changed: () -> Void
  private(set) var observation: SSHForeground?
  private(set) var lastDirectory: String?
  private var task: Task<Void, Never>?
  private var failures = 0

  init(_ control: TerminalSSHControl, read: @escaping Reader, changed: @escaping () -> Void) {
    self.control = control
    self.read = read
    self.changed = changed
  }

  deinit { task?.cancel() }

  func stop() {
    task?.cancel()
    task = nil
  }

  func observe(_ state: TerminalLiveState, after previous: TerminalLiveState, alias: String) {
    let title = CommandIcons.remoteTitleSignal(state.title, sshAlias: alias)
    let directoryChanged = previous.workingDirectory != state.workingDirectory && state.remoteDirectory != nil
    guard
      previous.phase != state.phase || previous.command != state.command
        || previous.alternate != state.alternate
        || (directoryChanged && observation?.command == nil)
        || (title != nil && title != CommandIcons.remoteTitleSignal(previous.title, sshAlias: alias))
    else { return }
    stop()
    // A new title, shell marker or screen transition invalidates the old foreground
    // immediately. Retain the directory so the idle label doesn't jump back to the alias.
    observation = nil
    if case .idle(let directory?, _) = title { lastDirectory = directory }
    if let directory = state.remoteDirectory { lastDirectory = directory }
    if state.alternate || state.phase == .running { refresh(afterInput: true) }
  }

  func refresh(afterInput: Bool = false) {
    // A restricted shell or MaxSessions=1 must not receive repeated failed requests.
    guard failures < 3 else { return }
    if afterInput { stop() }
    guard task == nil else { return }
    task = Task { [weak self, read, control] in
      if afterInput {
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
      }
      let next: SSHForeground?
      do {
        next = try await read(control)
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.task = nil
        // In particular, refused multiplex channels can print a diagnostic in the master.
        // Do not try another session after OpenSSH rejects the request.
        if let exit = error as? LocalCommand.Exit, [126, 127, 255].contains(exit.status) {
          self.failures = 3
        } else {
          self.failures += 1
        }
        // A single timeout shouldn't flash an idle row between two equal samples.
        if self.failures >= 2, self.observation != nil {
          self.observation = nil
          self.changed()
        }
        return
      }
      guard let self, !Task.isCancelled else { return }
      self.task = nil
      self.failures = 0
      guard next != self.observation else { return }
      if let directory = next?.directory { self.lastDirectory = directory }
      self.observation = next
      self.changed()
    }
  }
}
