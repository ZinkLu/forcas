import Combine
import Foundation
import Observation
import OrcaProtocol

/// Owns the runtime's bot roster, per-session status map, needs-you counts, completion
/// ordering, avatar data, and cached ranked `BotIslandRow` projections.
@MainActor
@Observable
public final class BotRoster {
  public var bots: [OrcaBot] = [] {
    didSet {
      rankingRevision &+= 1
      if oldValue != bots { botsChanged.send(bots) }
    }
  }
  public var botAvatarData: [String: Data] = [:] {
    didSet {
      sidebarChanged.send()
    }
  }
  public var needsYouCounts: [String: Int] = [:] {
    didSet {
      rankingRevision &+= 1
      if oldValue != needsYouCounts { sidebarChanged.send() }
    }
  }
  public var sessionStatuses: [String: OrcaSessionStatus] = [:] {
    didSet {
      rankingRevision &+= 1
      var next = completions
      next.observe(bots: bots, statuses: sessionStatuses, infer: !usesCompletionFeed)
      if next != completions { completions = next }
      if oldValue != sessionStatuses { sidebarChanged.send() }
    }
  }
  public internal(set) var completions = BotCompletionOrder()
  public internal(set) var botsError: String?
  /// False while the person has Bots turned off on this host. It makes no new one then.
  public internal(set) var botsEnabled = true
  internal var usesCompletionFeed = false

  @ObservationIgnored let botsChanged = PassthroughSubject<[OrcaBot], Never>()
  @ObservationIgnored let sidebarChanged = PassthroughSubject<Void, Never>()

  @ObservationIgnored private var pendingCompletions: [OrcaTurnCompletion] = []
  @ObservationIgnored private var completionTask: Task<Void, Never>?
  @ObservationIgnored private var pendingBots: Set<String> = []
  @ObservationIgnored private var allBotsChanged = false
  @ObservationIgnored private var countsAt: Double = 0
  @ObservationIgnored private var expiryTask: Task<Void, Never>?
  @ObservationIgnored private var botRefreshTask: Task<Void, Never>?

  @ObservationIgnored private var rankingRevision: UInt64 = 0
  @ObservationIgnored private var cachedRank:
    (rosterRevision: UInt64, drivesSidebar: Bool, outlineRevision: UInt64, rows: [BotIslandRow])?
  @ObservationIgnored var rankComputeCount = 0

  public init() {}

  public func rankedRows(
    outline: WorkspaceOutline,
    drivesSidebar: Bool,
    sidebarStatus: (OrcaBotChatRow, String) -> OrcaSessionStatus
  ) -> [BotIslandRow] {
    let outlineRev = outline.chatsRevision
    if let cached = cachedRank,
      cached.rosterRevision == rankingRevision,
      cached.drivesSidebar == drivesSidebar,
      cached.outlineRevision == outlineRev
    {
      return cached.rows
    }
    rankComputeCount &+= 1
    let owners = BotStatusOwners(bots)
    var statuses = sessionStatuses.filter { _, status in
      guard let id = owners.id(for: status) else { return false }
      return !drivesSidebar && outline.chats[id] == nil
    }
    for bot in bots where bot.hostId == "local" {
      for row in outline.chats[bot.id] ?? [] where !row.closed {
        statuses[row.sessionID] = sidebarStatus(row, bot.folderWorkspaceId)
      }
    }
    let rows = BotStatusReducer.rankBotRows(
      bots: bots, sessionStatuses: statuses, needsYouCounts: needsYouCounts)
    cachedRank = (rankingRevision, drivesSidebar, outlineRev, rows)
    return rows
  }

  public func applyCounts(_ value: JSONValue, onStale: @escaping @MainActor () async -> Void) {
    guard let data = value["counts"]?.objectValue else { return }
    let stamp = value["at"]?.doubleValue ?? 0
    guard stamp >= countsAt else { return }
    countsAt = stamp
    let next = data.compactMapValues { $0.intValue }.filter { $0.value > 0 }
    if needsYouCounts != next { needsYouCounts = next }
    expiryTask?.cancel()
    if let delay = value["staleInMs"]?.intValue, delay > 0 {
      expiryTask = Task {
        do { try await Task.sleep(for: .milliseconds(max(250, delay))) } catch { return }
        await onStale()
      }
    }
  }

  public func applyBotListSnapshot(
    _ raw: JSONValue,
    outline: WorkspaceOutline,
    onStaleCounts: @escaping @MainActor () async -> Void
  ) {
    let snap = OrcaBotListSnapshot.parse(raw)
    applyCounts(
      [
        "counts": raw["needsYou"] ?? .null, "at": raw["needsYouAt"] ?? .null,
        "staleInMs": raw["needsYouStaleInMs"] ?? .null
      ], onStale: onStaleCounts)
    if botsError != nil { botsError = nil }
    if botsEnabled != snap.botsEnabled { botsEnabled = snap.botsEnabled }
    if bots != snap.bots {
      let previousBots = Dictionary(bots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      for bot in snap.bots
      where previousBots[bot.id]?.avatar != bot.avatar
        || previousBots[bot.id]?.avatarRevision != bot.avatarRevision
      {
        botAvatarData[bot.id] = nil
      }
      bots = snap.bots
      let live = Set(bots.map(\.id))
      for id in botAvatarData.keys where !live.contains(id) { botAvatarData[id] = nil }
      outline.reconcile(bots: bots)
    }
    if bots.isEmpty, !needsYouCounts.isEmpty { needsYouCounts = [:] }
  }

  public struct StatusFrameOutcome: Sendable, Equatable {
    public let removedSessions: Bool
    public let affectedBotIDs: [String]
    public internal(set) var conversationNames: [String: String] = [:]
  }

  @discardableResult
  public func applyStatusFrame(
    _ frame: OrcaRpcStreamFrame,
    outline: WorkspaceOutline,
    drivesSidebar: Bool,
    active: (session: String, fence: Int)? = nil
  ) -> StatusFrameOutcome {
    guard frame.ok, let result = frame.result, let type = result["type"]?.stringValue else {
      if !frame.ok { AppLogger.transport.warning("Status stream unavailable") }
      return .init(removedSessions: false, affectedBotIDs: [])
    }

    func stale(_ incoming: OrcaSessionStatus) -> Bool {
      if let active, active.session == incoming.sessionId, let fence = incoming.runtime?.fence,
        fence < active.fence
      {
        return true
      }
      guard let existing = sessionStatuses[incoming.sessionId] else { return false }
      if let old = existing.runtime?.fence, let new = incoming.runtime?.fence, old != new {
        return new < old
      }
      return incoming.updatedAt < existing.updatedAt
    }

    switch type {
    case "snapshot":
      // Orca publishes naming changes as separate snapshots with sessions: []. Only a
      // nonempty baseline or explicit "removed" frame can retire existing statuses.
      var next = sessionStatuses
      if let sessions = result["sessions"]?.arrayValue, !sessions.isEmpty {
        next = [:]
        for raw in sessions {
          if let parsed = OrcaSessionStatus.parse(raw) {
            next[parsed.sessionId] = stale(parsed) ? sessionStatuses[parsed.sessionId] : parsed
          }
        }
      }
      var names: [String: String] = [:]
      for entry in result["conversationNames"]?.arrayValue ?? [] {
        guard let id = entry["sessionId"]?.stringValue, !id.isEmpty,
          let name = entry["conversationName"]?.stringValue.flatMap(CompanionRPC.chatName)
        else { continue }
        names[id] = name
        if next[id] != nil { next[id]?.conversationName = name }
      }
      if sessionStatuses != next { sessionStatuses = next }
      outline.applyConversationNames(names)
      return .init(removedSessions: false, affectedBotIDs: [], conversationNames: names)

    case "status":
      if let raw = result["session"], let parsed = OrcaSessionStatus.parse(raw),
        parsed != sessionStatuses[parsed.sessionId],
        !stale(parsed)
      {
        sessionStatuses[parsed.sessionId] = parsed
      }
      return .init(removedSessions: false, affectedBotIDs: [])

    case "removed":
      let ids = Set(result["sessionIds"]?.stringArrayValue ?? [])
      guard !ids.isEmpty else { return .init(removedSessions: false, affectedBotIDs: []) }
      sessionStatuses = sessionStatuses.filter { !ids.contains($0.key) }
      let affected =
        drivesSidebar
        ? outline.chats.compactMap { key, rows in
          rows.contains { ids.contains($0.sessionID) } ? key : nil
        }
        : []
      return .init(removedSessions: true, affectedBotIDs: affected)

    default:
      return .init(removedSessions: false, affectedBotIDs: [])
    }
  }

  public func handleCompletionFrame(_ frame: OrcaRpcStreamFrame) {
    guard frame.ok, frame.result?["type"]?.stringValue != "end" else {
      usesCompletionFeed = false
      return
    }
    guard frame.result?["type"]?.stringValue == "completion", let raw = frame.result?["completion"],
      let edge = OrcaTurnCompletion(raw)
    else { return }
    pendingCompletions.append(edge)
    if pendingCompletions.count >= 128 {
      completionTask?.cancel()
      flushCompletions()
    } else if completionTask == nil {
      completionTask = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
        self?.flushCompletions()
      }
    }
  }

  public func flushCompletions() {
    completionTask = nil
    var next = completions
    next.record(bots: bots, edges: pendingCompletions)
    pendingCompletions.removeAll(keepingCapacity: true)
    if completions != next {
      completions = next
      sidebarChanged.send()
    }
  }

  public func scheduleRefresh(
    ids: [String]?,
    perform: @escaping @MainActor (Set<String>?) async -> Void
  ) {
    if let ids { pendingBots.formUnion(ids) } else { allBotsChanged = true }
    guard botRefreshTask == nil else { return }
    botRefreshTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
      guard let self else { return }
      let changed = allBotsChanged ? nil : pendingBots
      pendingBots = []
      allBotsChanged = false
      botRefreshTask = nil
      await perform(changed)
    }
  }

  public func applyUnixAgentStatuses(
    _ snapshot: [String: OrcaSessionStatus],
    activeSessionId: String?,
    suspended: Bool
  ) {
    var next = snapshot
    if !suspended, let sid = activeSessionId, var detail = sessionStatuses[sid],
      detail.updatedAt >= (next[sid]?.updatedAt ?? 0)
    {
      detail.publishedAgent = next[sid]?.publishedAgent
      detail.stagedPick = next[sid]?.stagedPick
      detail.conversationName = next[sid]?.conversationName ?? detail.conversationName
      next[sid] = detail
    }
    if sessionStatuses != next { sessionStatuses = next }
  }

  public func invalidateTransient() {
    expiryTask?.cancel()
    expiryTask = nil
    botRefreshTask?.cancel()
    botRefreshTask = nil
    completionTask?.cancel()
    completionTask = nil
    countsAt = 0
    pendingBots = []
    allBotsChanged = false
    pendingCompletions = []
    usesCompletionFeed = false
    sessionStatuses = [:]
    completions.resetBaseline()
    cachedRank = nil
  }

  public func resetForIdentityChange() {
    bots = []
    botAvatarData = [:]
    needsYouCounts = [:]
    sessionStatuses = [:]
    completions = BotCompletionOrder()
    botsError = nil
    cachedRank = nil
  }
}
