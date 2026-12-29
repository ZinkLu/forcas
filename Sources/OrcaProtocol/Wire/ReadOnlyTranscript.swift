import Foundation

extension OrcaWorkspace {
  /// A PTY handle is not a chat ID. Only agent.list states whether an agent
  /// has a transcript and which host and worktree own its Orca session ID.
  public func listedChats(in snapshot: JSONValue) -> [OrcaBotChatRow] {
    var seen = Set<String>()
    return (snapshot["agents"]?.arrayValue ?? []).compactMap { row in
      guard OrcaSidebarIndex.isOpen(row), row["worktreeId"]?.stringValue == id.worktree,
        (row["hostId"]?.stringValue ?? "local") == id.host,
        row["kind"]?.stringValue == "chat",
        let session = row["orcaSessionId"]?.stringValue, !session.isEmpty,
        seen.insert(session).inserted
      else { return nil }
      let rowAgent = row.agentIdentifier()
      let name = row.nonemptyString("conversationName") ?? row.nonemptyString("title") ?? rowAgent
      return OrcaBotChatRow(
        id: session, title: name, lastActivityAt: row["updatedAt"]?.doubleValue ?? 0,
        lastAsked: nil, lastSaid: nil, home: false, closed: false,
        agent: rowAgent)
    }
  }
}

/// The host projects the provider transcript into plain, read-only entries.
/// IDs here are presentation positions, never journal IDs for mutations.
public struct OrcaTranscript: Sendable, Equatable {
  public let items: [OrcaChatItem]
  public let limited: Bool
  public let terminal: Bool

  public init(_ raw: JSONValue, session: String, expectingTerminal: Bool) throws {
    guard raw["orcaSessionId"]?.stringValue == session,
      let entries = raw["entries"]?.arrayValue,
      raw["kind"]?.stringValue == (expectingTerminal ? "terminal" : "chat"),
      raw["source"]?.stringValue == (expectingTerminal ? "transcript" : "chat")
    else { throw OrcaRpcError.invalidResponse }
    terminal = expectingTerminal
    limited = raw["limited"]?.boolValue == true
    var rows: [OrcaChatItem] = []
    func append(_ kind: OrcaChatItemKind) {
      let index = rows.count
      rows.append(OrcaChatItem(itemId: "reader-\(index)", sequence: index, observedAt: 0, kind: kind))
    }
    func tool(_ value: JSONValue) {
      guard let name = value["name"]?.stringValue else { return }
      append(
        .toolCall(
          name: name, state: value["state"]?.stringValue ?? "unknown",
          inputSummary: nil, outputPreview: nil))
    }
    for entry in entries {
      let text = entry["text"]?.stringValue ?? ""
      switch entry["kind"]?.stringValue {
      case "message":
        if !text.isEmpty {
          switch entry["role"]?.stringValue {
          case "user": append(.userMessage(text: text))
          case "assistant": append(.assistantMessage(text: text, isStreaming: false))
          default: append(.systemNote(text: text))
          }
        }
        for value in entry["tools"]?.arrayValue ?? [] { tool(value) }
      case "tool": tool(entry)
      case "error", "question", "approval": append(.systemNote(text: text))
      default: append(.systemNote(text: "Unsupported history entry"))
      }
    }
    items = rows
  }
}
