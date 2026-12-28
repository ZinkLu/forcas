import Foundation
import OrcaProtocol

struct LoopbackLink {
  private let components: URLComponents
  let port: Int

  init?(_ url: URL) {
    guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
      let host = parts.host?.lowercased(), ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host),
      let port = parts.port
    else { return nil }
    components = parts
    self.port = port
  }

  func mapped(to local: UInt16) throws -> URL {
    var parts = components
    // Both built-in transports listen on IPv4 only. In particular, ::1 may be another Mac service.
    parts.host = "127.0.0.1"
    parts.port = Int(local)
    guard let url = parts.url else { throw PortIssue.invalidPort }
    return url
  }
}

/// Capture the producing runtime when rendering. Preview windows can outlive the selection.
public struct SessionLinkOrigin: Equatable, Sendable {
  let source: String
  let epoch: UUID
  let executionHost: String
  var alias: String?
}

extension CompanionStore {
  public func chatLinkOrigin(for session: ForcasStore) -> SessionLinkOrigin? {
    guard let source, source.session === session, let id = session.activeSessionId, shownSession == id
    else { return nil }
    let host: String
    if let workerView {
      guard workerView.source == source.id, let workspace = workerView.workspace else { return nil }
      host = workspace.host
    } else {
      switch selection {
      case .bot(let owner, let bot, _):
        guard owner == source.id, let selected = session.selectedBot, selected.id == bot else { return nil }
        host = selected.hostId
      case .worktree(let owner, let key, _):
        guard owner == source.id, key == session.navigation.worktreeID,
          session.navigation.routeIssue == nil
        else { return nil }
        host = key.host
      default: return nil
      }
    }
    return SessionLinkOrigin(source: source.id, epoch: session.connectionID, executionHost: host)
  }

  public func terminalLinkOrigin(for session: ForcasStore) -> SessionLinkOrigin? {
    guard let source, source.session === session, let tty = session.terminal.selection,
      shownTerminal?.isSameProcess(as: tty) == true, session.terminal.issue == nil
    else { return nil }
    if let workerView {
      guard workerView.source == source.id else { return nil }
    } else if case .terminal(let place, let handle) = selection {
      guard handle == tty.id, place == hostFor(tty, source: source.id) else { return nil }
    } else if case .worktree(let owner, let key, _) = selection {
      guard owner == source.id, key == tty.workspace else { return nil }
    } else {
      return nil
    }
    return terminalLinkOrigin(tty, on: source, state: session.terminal.liveState)
  }

  func terminalLinkOrigin(_ tty: OrcaTerminal, on source: WorkspaceSource, state: TerminalLiveState)
    -> SessionLinkOrigin?
  {
    guard tty.connected, !tty.unverifiable else { return nil }
    let key = terminalKey(tty, source: source.id)
    let alias = sshSessions[key]
    if alias != nil {
      guard source.isLocal, tty.workspace == .floating else { return nil }
    } else if tty.workspace.host == "local" {
      // An untracked SSH client or a foreign OSC 7 directory can rule out this Mac, but neither
      // terminal output nor a process title is authority to dial an SSH destination.
      guard
        ![commandInfo[key]?.command, state.command, tty.command].contains(
          where: CommandIcons.isSSHTransportCommand)
      else { return nil }
      if source.isLocal, let cwd = state.workingDirectory, cwd.hasPrefix("file:"),
        !TerminalLinkCandidate.localHost(URLComponents(string: cwd)?.host)
      {
        return nil
      }
    }
    return SessionLinkOrigin(
      source: source.id, epoch: source.session.connectionID, executionHost: tty.workspace.host, alias: alias)
  }

  /// Only called by a user activation. A public URL never requires a connection or an SSH lookup.
  public func openSessionLink(
    _ url: URL, from origin: SessionLinkOrigin?, open: @MainActor (URL) -> Void
  ) async {
    guard !Task.isCancelled else { return }
    guard let link = LoopbackLink(url) else {
      open(url)
      return
    }
    if failedLink == url { error = nil }
    do {
      guard let origin else { throw PortIssue.unknownHost }
      let item = try linkSource(origin)
      let alias = try await sshAlias(for: origin, on: item)
      try Task.checkCancellation()
      _ = try linkSource(origin)
      if item.isLocal, alias == nil {
        open(url)
        return
      }
      guard let port = UInt16(exactly: link.port), port > 0 else { throw PortIssue.invalidPort }
      let destination = try PortDestination(source: item, alias: alias, port: port)
      let mapping = try await forwards.forward(destination, on: item, title: alias ?? item.label)
      guard await forwards.isReady(mapping) else { throw PortIssue.disconnected }
      try Task.checkCancellation()
      _ = try linkSource(origin)
      open(try link.mapped(to: mapping.local))
    } catch is CancellationError {
      return
    } catch {
      guard !Task.isCancelled else { return }
      self.error = (error as? PortIssue ?? .unavailable).localizedDescription
      failedLink = url
    }
  }

  private func linkSource(_ origin: SessionLinkOrigin) throws -> WorkspaceSource {
    guard let item = source(origin.source), item.isReachable, item.session.connectionID == origin.epoch,
      item.isLocal == item.session.runtimeIsLocal
    else { throw PortIssue.disconnected }
    return item
  }

  func sshAlias(for origin: SessionLinkOrigin, on item: WorkspaceSource) async throws -> String? {
    if origin.executionHost == "local" { return origin.alias }
    let target = String(origin.executionHost.dropFirst(4))
    guard item.isLocal, origin.executionHost.hasPrefix("ssh:"), !target.isEmpty,
      targets[item.id]?.first(where: { $0.id == target })?.connected != false,
      let client = item.session.transport,
      let config = try await CompanionRPC(client).sshConfiguration(for: target)
    else { throw PortIssue.unknownHost }
    let matches = aliases.filter { $0.matches(config) }
    guard matches.count == 1, let match = matches.first else { throw PortIssue.unknownHost }
    return match.alias
  }
}
