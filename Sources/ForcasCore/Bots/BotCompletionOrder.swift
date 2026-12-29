import Foundation
import OrcaProtocol

/// This affects compact avatars only. The roster, chat selection and window focus are independent.
public struct BotCompletionOrder: Equatable, Sendable {
  public private(set) var ids: [String] = []
  public private(set) var event: UInt64 = 0
  private(set) var latest: [String] = []
  private var lastSeen: [String: OrcaSessionStatus] = [:]
  private var completedAt: [String: Double] = [:]
  private var userStops = Set<String>()
  private var seenTurns = Set<OrcaTurnCompletion.Identity>()
  private var recentTurns: [OrcaTurnCompletion.Identity] = []
  private struct Chat: Hashable {
    let bot: String
    let session: String
  }
  private var previews: [Chat: OrcaTurnCompletion] = [:]

  func preview(for chat: OrcaBotChatRow, of bot: OrcaBot, updated: Double) -> String? {
    guard let edge = previews[Chat(bot: bot.id, session: chat.sessionID)],
      edge.id.host == bot.hostId,
      edge.id.workspace == bot.folderWorkspaceId || edge.id.workspace == "folder:" + bot.folderWorkspaceId,
      max(updated, chat.lastActivityAt, chat.completedAt ?? 0) <= edge.completedAt
    else { return chat.lastSaid }
    return edge.preview(fallback: chat.lastSaid)
  }

  public init() {}

  public mutating func record(bots: [OrcaBot], edges: [OrcaTurnCompletion]) {
    var completed: [String: Double] = [:]
    for edge in edges {
      let matches = bots.filter { bot in
        bot.hostId == edge.id.host && !bot.folderWorkspaceId.isEmpty
          && (bot.folderWorkspaceId == edge.id.workspace
            || "folder:\(bot.folderWorkspaceId)" == edge.id.workspace)
      }
      guard matches.count == 1, let owner = matches.first, seenTurns.insert(edge.id).inserted else {
        continue
      }
      recentTurns.append(edge.id)
      let chat = Chat(bot: owner.id, session: edge.id.session)
      if previews[chat].map({ edge.completedAt >= $0.completedAt }) ?? true {
        previews[chat] = edge
      }
      if recentTurns.count > 512 {
        let expired = recentTurns.removeFirst()
        seenTurns.remove(expired)
        previews = previews.filter { $0.value.id != expired }
      }
      completed[owner.id] = max(completed[owner.id] ?? 0, edge.completedAt)
    }
    promote(completed)
  }

  mutating func requestedStop(_ session: String) {
    if lastSeen[session]?.status == .working { userStops.insert(session) }
  }

  mutating func stopRefused(_ session: String) { userStops.remove(session) }

  mutating func resetBaseline() {
    userStops = []
    lastSeen = [:]
    completedAt = [:]
    previews = [:]
  }

  public mutating func observe(bots: [OrcaBot], statuses: [String: OrcaSessionStatus], infer: Bool = true) {
    var completed: [String: Double] = [:]
    let owners = BotStatusOwners(bots)
    let live = Set(bots.map(\.id))
    ids.removeAll { !live.contains($0) }
    userStops.formIntersection(statuses.keys)
    lastSeen = lastSeen.filter { statuses[$0.key] != nil }
    completedAt = completedAt.filter { statuses[$0.key] != nil }
    for (id, next) in statuses {
      let previous = lastSeen[id]
      if let previous, previous.updatedAt > next.updatedAt { continue }
      lastSeen[id] = next
      let stopped = next.status != .working && userStops.remove(id) != nil
      guard infer, previous?.status == .working, next.status == .idle, !stopped,
        next.turnOutcome == nil || next.turnOutcome == .success,
        previous?.stopping != true, !next.stopping,
        next.updatedAt == 0 || completedAt[id].map({ $0 < next.updatedAt }) ?? true,
        let owner = owners.id(for: next)
      else { continue }
      completedAt[id] = next.updatedAt
      completed[owner] = max(completed[owner] ?? 0, next.updatedAt)
    }
    promote(completed)
  }

  private mutating func promote(_ completed: [String: Double]) {
    // Latest observed batch first. Within a single batch use time, then a stable ID tie-break.
    let ordered = completed.keys.sorted {
      completed[$0] == completed[$1] ? $0 < $1 : (completed[$0] ?? 0) > (completed[$1] ?? 0)
    }
    guard !ordered.isEmpty else { return }
    latest = ordered
    ids = ordered + ids.filter { completed[$0] == nil }
    event &+= 1
  }

  public func avatars(_ rows: [BotIslandRow]) -> [BotIslandRow] {
    let indexed = Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
    return rows.sorted { a, b in
      let first = indexed[a.id] ?? Int.max
      let second = indexed[b.id] ?? Int.max
      if first != second { return first < second }
      return (a.bot.sidebarOrder ?? Int.max, a.id) < (b.bot.sidebarOrder ?? Int.max, b.id)
    }
  }
}

/// Legacy status frames do not include a host. An exact home session wins. A
/// workspace alone identifies its bot only if there is one possible owner.
struct BotStatusOwners {
  private var sessions: [String: Set<String>] = [:]
  private var workspaces: [String: Set<String>] = [:]

  init(_ bots: [OrcaBot]) {
    for bot in bots {
      if let session = bot.chatSessionId, !session.isEmpty {
        sessions[session, default: []].insert(bot.id)
      }
      let folder = bot.folderWorkspaceId
      if !folder.isEmpty {
        workspaces[folder, default: []].insert(bot.id)
        workspaces["folder:\(folder)", default: []].insert(bot.id)
      }
    }
  }

  func id(for status: OrcaSessionStatus) -> String? {
    guard let matches = sessions[status.sessionId] ?? workspaces[status.workspaceId],
      matches.count == 1
    else { return nil }
    return matches.first
  }
}
