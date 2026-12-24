import Foundation
import OrcaProtocol

/// Tracks the user's last viewed page before folding to the notch and any Bot replies that arrive
/// while folded, so the notch promotes replying Bots to the front and opens directly into the most
/// recent replying Bot's chat—while restoring the exact last page when no new reply arrived.
public struct StickyDockMemory: Equatable, Sendable {
  public struct BotChatSignal: Equatable, Sendable {
    public let bot: CompanionTarget
    public let chat: CompanionTarget
    public let activity: CompanionActivity
    public let updated: Double
    public let completedAt: Double?
    public let lastSaid: String?

    public init(
      bot: CompanionTarget, chat: CompanionTarget, activity: CompanionActivity, updated: Double,
      completedAt: Double? = nil, lastSaid: String? = nil
    ) {
      self.bot = bot
      self.chat = chat
      self.activity = activity
      self.updated = updated
      self.completedAt = completedAt
      self.lastSaid = lastSaid
    }
  }

  public struct BotGroupSignal: Equatable, Sendable {
    public let bot: CompanionTarget
    public let mainChat: CompanionTarget?
    public let needsYouCount: Int
    public let chats: [BotChatSignal]

    public init(
      bot: CompanionTarget, mainChat: CompanionTarget?, needsYouCount: Int, chats: [BotChatSignal]
    ) {
      self.bot = bot
      self.mainChat = mainChat
      self.needsYouCount = needsYouCount
      self.chats = chats
    }
  }

  public struct BotReply: Equatable, Sendable {
    public let bot: CompanionTarget
    public let chat: CompanionTarget
    public let sequence: UInt64
    public let timestamp: Double
  }

  private struct ChatBaseline: Equatable, Sendable {
    var activity: CompanionActivity
    var updated: Double
    var completedAt: Double?
    var lastSaid: String?
  }

  public private(set) var isFolded = false
  /// The exact page the user was viewing right before folding into the notch.
  public private(set) var lastPage: CompanionTarget?
  /// Replies that arrived during the current folded interval, newest last.
  public private(set) var repliesWhileFolded: [BotReply] = []
  private var knownBots = Set<CompanionTarget>()
  private var knownSources = Set<String>()
  private var chatBaselines: [CompanionTarget: ChatBaseline] = [:]
  private var needsBaselines: [CompanionTarget: Int] = [:]
  private var nextSequence: UInt64 = 0

  public init() {}

  /// Most recent Bot reply that arrived during the current folded interval.
  public var latestReply: BotReply? { repliesWhileFolded.last }

  /// Bot header targets that replied while folded, ordered newest-first for notch avatar priority.
  public var promotedBots: [CompanionTarget] {
    var seen = Set<CompanionTarget>()
    var ordered: [CompanionTarget] = []
    for reply in repliesWhileFolded.reversed() {
      if seen.insert(reply.bot).inserted { ordered.append(reply.bot) }
    }
    return ordered
  }

  /// Called when shrinking the Main Window or folding StickyChat back into the notch.
  /// Captures the exact current selection and snapshots every Bot's baseline so pre-existing
  /// unreads do not steal focus on subsequent openings.
  public mutating func enterNotch(
    currentPage: CompanionTarget?, bots: [BotGroupSignal], connectedSources: Set<String>
  ) {
    if let currentPage { lastPage = currentPage }
    isFolded = true
    repliesWhileFolded = []
    knownSources = connectedSources
    seedBaselines(bots)
  }

  /// Called when opening StickyChat or expanding into the Main Window.
  /// Consumes any pending folded replies so old notifications never repeatedly steal focus.
  public mutating func leaveNotch(currentPage: CompanionTarget? = nil) {
    if let currentPage { lastPage = currentPage }
    isFolded = false
    repliesWhileFolded = []
  }

  /// Keeps `lastPage` aligned with explicit user navigation while visible.
  public mutating func recordVisibleSelection(_ selection: CompanionTarget?) {
    guard !isFolded, let selection else { return }
    lastPage = selection
  }

  /// Observes projected Bot chat states. While folded, any newly arrived Bot reply promotes that
  /// Bot to index 0 of the notch capsule and makes its replying chat the StickyChat open target.
  @discardableResult
  public mutating func observe(
    bots: [BotGroupSignal], connectedSources: Set<String>
  ) -> Bool {
    guard isFolded else {
      knownSources = connectedSources
      seedBaselines(bots)
      return false
    }

    let liveBots = Set(bots.map(\.bot))
    let liveChats = Set(bots.flatMap { $0.chats.map(\.chat) })
    let previousReplies = repliesWhileFolded
    repliesWhileFolded.removeAll { reply in
      !liveBots.contains(reply.bot) || (reply.chat.session != nil && !liveChats.contains(reply.chat))
    }

    var newlyDetected: [(bot: CompanionTarget, chat: CompanionTarget, timestamp: Double)] = []
    for group in bots {
      let sourceID = group.bot.owner
      let sourceWasKnown = knownSources.contains(sourceID)
      let botWasKnown = knownBots.contains(group.bot)

      // A newly connected host seeds its baseline first so historical unreads from initial sync
      // are not mistaken for brand-new replies while folded.
      if !sourceWasKnown && !botWasKnown {
        seedBaseline(for: group)
        continue
      }

      let previousNeeds = needsBaselines[group.bot] ?? 0
      var botSignaledChat: (chat: CompanionTarget, timestamp: Double)?
      for chat in group.chats {
        let current = ChatBaseline(
          activity: chat.activity, updated: chat.updated, completedAt: chat.completedAt,
          lastSaid: chat.lastSaid)
        let previous = chatBaselines[chat.chat]
        chatBaselines[chat.chat] = current

        if isNewReply(previous: previous, current: current, botWasKnown: botWasKnown) {
          if let existing = botSignaledChat {
            if chat.updated >= existing.timestamp { botSignaledChat = (chat.chat, chat.updated) }
          } else {
            botSignaledChat = (chat.chat, chat.updated)
          }
        }
      }

      if let signaled = botSignaledChat {
        newlyDetected.append((group.bot, signaled.chat, signaled.timestamp))
      } else if botWasKnown, group.needsYouCount > previousNeeds {
        let fallbackChat =
          group.chats.filter { $0.activity == .needsYou }.max { $0.updated < $1.updated }?.chat
          ?? group.mainChat ?? group.bot
        let stamp = group.chats.map(\.updated).max() ?? 0
        newlyDetected.append((group.bot, fallbackChat, stamp))
      }

      knownBots.insert(group.bot)
      needsBaselines[group.bot] = group.needsYouCount
    }
    knownSources.formUnion(connectedSources)

    // Process detections oldest-to-newest so the newest reply gets the highest sequence (frontmost).
    for hit in newlyDetected.sorted(by: {
      $0.timestamp == $1.timestamp ? $0.bot.orderKey < $1.bot.orderKey : $0.timestamp < $1.timestamp
    }) {
      nextSequence &+= 1
      repliesWhileFolded.removeAll { $0.bot == hit.bot }
      repliesWhileFolded.append(
        BotReply(bot: hit.bot, chat: hit.chat, sequence: nextSequence, timestamp: hit.timestamp))
    }

    return repliesWhileFolded != previousReplies
  }

  private func isNewReply(
    previous: ChatBaseline?, current: ChatBaseline, botWasKnown: Bool
  ) -> Bool {
    // Working means the Bot is still running and has not replied yet.
    guard current.activity != .working else { return false }
    guard let previous else {
      // Brand-new chat arriving on an already-known Bot while folded (e.g. proactive bot thread).
      return botWasKnown && (current.activity == .unread || current.activity == .needsYou)
    }
    if current.activity == .unread || current.activity == .needsYou, previous.activity != current.activity {
      return true
    }
    if current.activity == .unread || current.activity == .needsYou {
      if current.updated > previous.updated { return true }
      if let nowDone = current.completedAt, nowDone > (previous.completedAt ?? 0) { return true }
    }
    if let nowDone = current.completedAt, nowDone > (previous.completedAt ?? 0),
      previous.completedAt != nil || previous.activity == .working
    {
      return true
    }
    if let said = current.lastSaid, !said.isEmpty, said != previous.lastSaid,
      previous.lastSaid != nil || current.updated > previous.updated
    {
      return true
    }
    return false
  }

  private mutating func seedBaselines(_ bots: [BotGroupSignal]) {
    knownBots = []
    chatBaselines = [:]
    needsBaselines = [:]
    for group in bots { seedBaseline(for: group) }
  }

  private mutating func seedBaseline(for group: BotGroupSignal) {
    knownBots.insert(group.bot)
    needsBaselines[group.bot] = group.needsYouCount
    for chat in group.chats {
      chatBaselines[chat.chat] = ChatBaseline(
        activity: chat.activity, updated: chat.updated, completedAt: chat.completedAt,
        lastSaid: chat.lastSaid)
    }
  }
}

/// What the small panel lists and opens. It shows the same chat as the window.
extension CompanionSnapshot {
  /// Chats of a row, without its terminals.
  private func chats(_ group: CompanionGroup) -> [CompanionRow] {
    group.entries.filter { !$0.id.isTerminal && $0.id.session != nil }
  }

  /// The newest chat among these that waits for the person.
  private func asking(_ groups: [CompanionGroup]) -> CompanionTarget? {
    groups.flatMap(chats).filter { $0.activity == .needsYou }.max { $0.updated < $1.updated }?.id
  }

  /// A project without chats and a host without terminals have nothing to open here.
  public func railGroups(_ mode: CompanionMode) -> [CompanionGroup] {
    switch mode {
    case .bots: bots
    case .projects: projects.filter { !chats($0).isEmpty }
    case .term: terminals.filter { !$0.entries.isEmpty }
    }
  }

  /// What a click on an avatar of the rail opens. A chat that waits for the person comes first.
  public func railTarget(_ group: CompanionGroup) -> CompanionTarget {
    if let asking = asking([group]) { return asking }
    switch group.id.mode {
    case .bots: return group.main?.id ?? group.id
    case .projects: return chats(group).max { $0.updated < $1.updated }?.id ?? group.id
    case .term: return group.entries.max { $0.updated < $1.updated }?.id ?? group.id
    }
  }

  func opened(_ target: CompanionTarget) -> CompanionTarget {
    guard target.session == nil, let group = parent(target) else { return target }
    return group.main?.id ?? group.id
  }
}

extension ChatDraft {
  /// Something is written or attached and was not sent.
  public var isStarted: Bool {
    !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !textAttachments.isEmpty
      || !attachments.items.isEmpty || attachments.busy
  }
}

extension CompanionStore {
  /// The target the small panel opens with:
  /// 1. If a Bot replied while folded in the notch, jump straight to that Bot's replying chat.
  /// 2. Otherwise open the exact last page the user was viewing before folding (any Bot chat,
  ///    Project chat, terminal, or active worker view) instead of snapping to Main Chat.
  /// 3. If no remembered page exists or it was closed, fall back to the newest avatar or recent chat.
  public var panelTarget: CompanionTarget? {
    if let reply = stickyMemory.latestReply {
      if snapshot.row(reply.chat) != nil { return reply.chat }
      if snapshot.parent(reply.bot) != nil { return snapshot.opened(reply.bot) }
    }
    if let kept = preferredLastPage { return kept }
    return snapshot.indicator.avatars.first.map { snapshot.opened($0.id) } ?? snapshot.recentChat
  }

  private var preferredLastPage: CompanionTarget? {
    let candidates = [stickyMemory.lastPage, selection].compactMap { $0 }
    for target in candidates where isAvailableInPanel(target) {
      return target
    }
    return nil
  }

  private func isAvailableInPanel(_ target: CompanionTarget) -> Bool {
    if target == selection {
      if workerView != nil { return true }
      if target.session != nil, shownSession == session.activeSessionId, session.activeDraft.isStarted {
        return true
      }
    }
    if target.isTerminal {
      return snapshot.row(target) != nil || instance(target) != nil
    }
    if snapshot.row(target) != nil { return true }
    if case .bot(let sourceID, let bot, let chat) = target {
      guard snapshot.parent(.bot(source: sourceID, bot: bot, chat: nil)) != nil else { return false }
      guard chat != nil else { return true }
      // Keep an unresolved Bot chat only while its chat list has not been loaded yet; a loaded
      // list without `chat` means that chat was closed while folded.
      return source(sourceID)?.session.outline.chats[bot] == nil
    }
    return false
  }

  /// The title of the small panel. It never names a Bot or a project.
  public var panelTitle: String {
    if let workerView { return workerView.title }
    guard let selection, let group, let selected else { return mode.rawValue }
    if selection.mode == .bots, group.carries(selection) { return "Main Chat" }
    return selection.isLeaf ? selected.title : mode.rawValue
  }

  /// Nil for a terminal without an Agent.
  public var panelAgent: String? { workerView?.worker?.agent ?? selected?.agent }
}
