import Foundation

/// Read-only status fallback for a local Unix connection, where subscribeStatus is unavailable.
/// agent.list also returns terminal agents. Only an explicit structured chat can contribute a dot.
public enum OrcaAgentCatalog {
  public static func statuses(in result: JSONValue) -> [String: OrcaSessionStatus]? {
    guard let agents = result["agents"]?.arrayValue, result["truncated"] != true else { return nil }
    var rows: [String: OrcaSessionStatus] = [:]
    var ambiguous = Set<String>()
    for entry in agents {
      guard OrcaSidebarIndex.isOpen(entry), entry["kind"] == "chat",
        let id = entry["orcaSessionId"]?.stringValue?.nonEmpty,
        let workspace = entry["worktreeId"]?.stringValue?.nonEmpty, !ambiguous.contains(id),
        let stamp = entry["updatedAt"]?.doubleValue, stamp.isFinite, stamp >= 0
      else { continue }
      // A session ID alone is insufficient to route to multiple execution hosts. A paired
      // runtime still reports its own native chats as local within its transport.
      if (entry["hostId"]?.stringValue ?? "local") != "local"
        || rows[id].map({ $0.workspaceId != workspace }) == true
      {
        ambiguous.insert(id)
        rows[id] = nil
        continue
      }
      let status: OrcaSessionActivityState
      switch entry["state"]?.stringValue {
      case "working": status = .working
      case "waiting", "blocked": status = .attention
      case "done": status = .idle
      default: continue
      }
      if let current = rows[id], current.updatedAt >= stamp { continue }
      let rowAgent = entry.agentIdentifier()
      rows[id] = .init(
        sessionId: id, workspaceId: workspace, agent: rowAgent ?? "",
        status: status,
        conversationName: entry.nonemptyString("conversationName") ?? entry.nonemptyString("title"),
        updatedAt: stamp,
        publishedAgent: rowAgent)
    }
    return rows
  }
}
