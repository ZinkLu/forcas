import Foundation
import OrcaProtocol

extension CompanionStore {
  /// This runs only for an explicit Open in Orca action. Never take focus on another computer.
  public func revealInLocalOrca() async {
    guard let source, source.isLocal, let client = source.session.transport, let target = selection else {
      return
    }
    if let document = files.document, case .worktree(_, let key, _) = target,
      document.path.allSatisfy(OrcaFileClient.valid)
    {
      _ = try? await client.call(
        method: "files.open",
        params: [
          "worktree": .string(key.selector),
          "relativePath": .string(document.path.joined(separator: "/")), "navigation": "host"
        ], timeoutSeconds: 4)
    } else if let id = target.session {
      _ = try? await client.call(
        method: "agentSession.reveal", params: ["sessionId": .string(id)], timeoutSeconds: 4)
    } else if target.isTerminal, let (_, terminal) = instance(target) {
      _ = try? await client.call(
        method: "terminal.focus",
        params: [
          "terminal": .string(terminal.id), "navigation": "host"
        ], timeoutSeconds: 4)
    } else if case .worktree(_, let key, _) = target {
      _ = try? await client.call(
        method: "worktree.activate", params: ["worktree": .string(key.selector)], timeoutSeconds: 4)
    }
  }
}
