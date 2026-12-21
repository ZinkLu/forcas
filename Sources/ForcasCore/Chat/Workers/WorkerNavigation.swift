import Foundation
import OrcaProtocol

extension ForcasStore {
  /// Called only from the user's Open action. partyOpen may reopen a terminal closed by Orca.
  func locateWorker(_ link: WorkerLink, allowReopen: Bool) async throws -> WorkerPartyLocation {
    guard let client = transport, connectionStatus.isConnected else { throw OrcaRpcError.closed }
    let connection = connectionID
    let selection = selectionID
    let raw = try await client.call(
      method: "orchestration.partyLocation", params: link.params, timeoutSeconds: 6)
    guard let location = WorkerPartyLocation(raw) else { throw OrcaRpcError.invalidResponse }
    guard !Task.isCancelled, connectionID == connection, selectionID == selection else {
      throw CancellationError()
    }
    switch location {
    case .lost(kind: "terminal", pairedServer: nil), .terminal(_, environment: nil):
      guard allowReopen else { return location }
      let opened = try await client.call(method: "orchestration.partyOpen", params: link.params)
      guard !Task.isCancelled, connectionID == connection, selectionID == selection else {
        throw CancellationError()
      }
      guard let next = WorkerPartyLocation(opened) else { throw OrcaRpcError.invalidResponse }
      return next
    default:
      return location
    }
  }
}

extension CompanionStore {
  /// Returns true only after a local Orca reveal. Never send host-focus navigation to a remote Mac.
  public func openWorker(_ link: WorkerLink, source id: String) async -> Bool {
    guard canNavigate, let host = source(id), host.available, let client = host.session.transport else {
      return false
    }
    let route = routeID
    let connection = host.session.connectionID
    func valid() -> Bool {
      !Task.isCancelled && visible && routeID == route && host.session.connectionID == connection
        && source(id)?.session === host.session
    }
    do {
      let location = try await host.session.locateWorker(link, allowReopen: host.isLocal)
      guard valid() else { return false }
      switch location {
      case .chat(let session, let worktree):
        if host.isLocal {
          _ = try await client.call(
            method: "agentSession.reveal", params: ["sessionId": .string(session)], timeoutSeconds: 4)
          return valid()
        }
        let target = (snapshot.bots + snapshot.projects).lazy.flatMap(\.leaves).first { row in
          switch row.id {
          case .bot(let source, _, let chat): return source == id && chat == session
          case .worktree(let source, let key, .chat(let chat)):
            return source == id && key.worktree == worktree && chat == session
          default: return false
          }
        }
        if let target {
          await select(target.id)
          return false
        }
      case .terminal(let handle, environment: nil):
        if host.isLocal {
          _ = try await client.call(
            method: "terminal.focus", params: ["terminal": .string(handle), "navigation": "host"],
            timeoutSeconds: 4)
          return valid()
        }
        if let target = snapshot.terminals.lazy.flatMap(\.rows).first(where: { row in
          guard case .terminal(let key, let terminal) = row.id else { return false }
          return terminal == handle && self.hosts.contains { $0.id == key && $0.source == id }
        }) {
          await select(target.id)
          return false
        }
      case .lost, .terminal: break
      }
    } catch is CancellationError {
      return false
    } catch {
      if valid() { self.error = "Couldn’t open worker" }
      return false
    }
    if valid() { error = "Worker unavailable on this host" }
    return false
  }
}
