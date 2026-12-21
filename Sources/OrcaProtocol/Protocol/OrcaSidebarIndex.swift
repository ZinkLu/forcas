import Foundation

/// Membership comes from the host's open surfaces. A status alone cannot reopen a tab.
public enum OrcaSidebarIndex {
  static func isOpen(_ row: JSONValue) -> Bool {
    guard row["tab"] != false, row["open"] != false, row["isOpen"] != false else { return false }
    for flag in ["closed", "archived", "deleted", "hidden", "removed"] {
      if row[flag] == true { return false }
      if let stamp = row[flag + "At"], stamp != .null { return false }
    }
    return row["removing"] != true && row["removalRecorded"] != true
  }

  static func activity(_ value: String) -> OrcaSessionActivityState {
    switch value {
    case "blocked", "waiting", "permission", "attention", "needs-you": .attention
    case "working", "replying": .working
    default: .idle
    }
  }

  static func agentActivity(_ row: JSONValue) -> OrcaSessionActivityState? {
    guard row["restoredUnconfirmed"] != true, row["sleptAt"]?.doubleValue == nil,
      row["interrupted"] != true, row["workingMode"] != "monitoring"
    else { return .idle }
    if let verdict = row["activity"]?["status"]?.stringValue { return activity(verdict) }
    guard let state = row["state"]?.stringValue else { return nil }
    if row["structuredHostOwned"] != true,
      let stamp = row["evidenceObservedAt"]?.doubleValue ?? row["updatedAt"]?.doubleValue,
      Date().timeIntervalSince1970 * 1000 - stamp > 30 * 60 * 1000
    {
      return .idle
    }
    return activity(state)
  }

  /// Mirrors useBotOwnChatTree → botSidebarListedChats. A missing tab bit on older
  /// chatTree hosts means open. Terminal-only automation runs don't own a chat.
  public static func botChats(_ result: JSONValue, botID: String) throws -> [OrcaBotChatRow] {
    guard let entries = result["chats"]?.arrayValue, (result["botId"]?.stringValue ?? botID) == botID
    else { throw OrcaRpcError.invalidResponse }
    var seen = Set<String>()
    var sessions = Set<String>()
    let hasHome = entries.contains {
      ($0["origin"] == "home" || $0["home"] == true) && $0["closed"] != true
        && ($0["botId"]?.stringValue ?? botID) == botID
    }
    let roomAttention =
      hasHome
      && entries.contains {
        ($0["botId"]?.stringValue ?? botID) == botID
          && $0["chatId"]?.stringValue?.hasPrefix("bot-group-member-") == true
          && $0["running"]?.arrayValue?.contains { $0["state"] == "needs-you" } == true
      }
    let rows = entries.filter {
      ($0["botId"]?.stringValue ?? botID) == botID && $0["run"]?.objectValue == nil
        && $0["ephemeral"] != true && $0["isWorker"] != true
    }.compactMap { row in
      OrcaBotChatRow.parse(row, roomAttention: roomAttention && row["origin"] == "home")
    }.filter {
      !$0.closed && seen.insert($0.id).inserted && sessions.insert($0.sessionID).inserted
    }
    func rank(_ chat: OrcaBotChatRow) -> Int {
      if chat.home { return 0 }
      if chat.activity == .attention || chat.workerAttention { return 1 }
      return chat.activity == .working ? 2 : 3
    }
    return rows.filter { !hasHome || !$0.id.hasPrefix("bot-group-member-") }.sorted {
      let a = rank($0)
      let b = rank($1)
      return a == b ? $0.lastActivityAt > $1.lastActivityAt : a < b
    }
  }

  public static func readBotChats(_ bot: OrcaBot, on client: any OrcaUnaryRpcTransport) async throws
    -> [OrcaBotChatRow]
  {
    let params = ["botId": JSONValue.string(bot.id)]
    do {
      let value = try await client.call(method: "bots.chatTree", params: params, timeoutSeconds: 6)
      return try botChats(value, botID: bot.id)
    } catch OrcaRpcError.rpcError(let code, _, _)
      where code == "method_not_found" || code == "unknown_method"
    {
      // Before chatTree a mail recipient could still be reachable after closing its tab.
    }
    try Task.checkCancellation()
    let result = try await client.call(method: "bots.chats", params: params, timeoutSeconds: 6)
    let rows = try botChats(result, botID: bot.id)
    if rows.isEmpty { return [] }
    guard !bot.folderWorkspaceId.isEmpty else { throw OrcaRpcError.invalidResponse }
    let folder =
      bot.folderWorkspaceId.hasPrefix("folder:") ? bot.folderWorkspaceId : "folder:" + bot.folderWorkspaceId
    let snapshot = try await client.call(
      method: "session.tabs.list", params: ["worktree": .string(folder)], timeoutSeconds: 5)
    guard snapshot["worktree"]?.stringValue == folder,
      (snapshot["hostId"]?.stringValue ?? "local") == bot.hostId,
      snapshot["agentSessionsUnverifiable"] != true, let tabs = snapshot["tabs"]?.arrayValue
    else { throw OrcaRpcError.invalidResponse }
    let open = Set(
      tabs.filter { isOpen($0) && $0["type"] == "agent-session" }
        .compactMap { $0["sessionId"]?.stringValue })
    return rows.filter { open.contains($0.sessionID) }
  }
}

/// worktree.ps snapshots carry indices into exactly one previous reply. Reject an
/// incomplete patch as a unit and request a fresh base on the next read.
public struct WorktreeIndex: Sendable {
  public private(set) var result: JSONValue?
  public init() {}
  public var parameters: [String: JSONValue] {
    var params: [String: JSONValue] = [
      "limit": 10_000, "acceptRowDelta": true, "supportsWorktreeVisibilitySourceDefaults": true
    ]
    params["afterSnapshotId"] = result?["snapshotId"]
    return params
  }

  public mutating func apply(_ next: JSONValue) throws {
    if next["unchanged"] == true {
      guard let id = result?["snapshotId"]?.stringValue, next["snapshotId"]?.stringValue == id
      else { throw OrcaRpcError.invalidResponse }
      return
    }
    if let changes = next["rowsFromBase"]?.arrayValue {
      guard let base = result?["snapshotId"]?.stringValue, next["baseSnapshotId"]?.stringValue == base,
        let prior = result?["worktrees"]?.arrayValue, var fields = next.objectValue,
        next["snapshotId"]?.stringValue != nil
      else { throw OrcaRpcError.invalidResponse }
      let rows = try changes.map { change -> JSONValue in
        if let index = change.intValue, prior.indices.contains(index) { return prior[index] }
        guard change["worktreeId"]?.stringValue != nil else { throw OrcaRpcError.invalidResponse }
        return change
      }
      fields["rowsFromBase"] = nil
      fields["baseSnapshotId"] = nil
      fields["worktrees"] = .array(rows)
      result = .object(fields)
    } else {
      guard next["worktrees"]?.arrayValue != nil else { throw OrcaRpcError.invalidResponse }
      result = next
    }
  }
}
