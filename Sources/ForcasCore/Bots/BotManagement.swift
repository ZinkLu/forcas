import Foundation
import OrcaProtocol

/// One editable picture. During creation the mascot remains as a fallback until an upload succeeds.
public struct BotAvatarDraft: Equatable, Sendable {
  public private(set) var mascot: OrcaBotMascot?
  public private(set) var upload: OrcaBotPicture?

  public init() {}
  public var changed: Bool { mascot != nil || upload != nil }

  public mutating func choose(_ mascot: OrcaBotMascot) {
    self.mascot = mascot
    upload = nil
  }

  public mutating func choose(_ picture: OrcaBotPicture) { upload = picture }

  public mutating func shuffle(current: String? = nil) {
    let shown = mascot?.avatar ?? current
    if let next = OrcaBotMascot.choices.filter({ $0.avatar != shown }).randomElement() {
      choose(next)
    }
  }
}

/// Captured when the menu opens. Two paired hosts can have the very same Bot and session IDs.
public struct ManagedBot: Equatable, Sendable {
  public let target: CompanionTarget
  public let bot: OrcaBot
  public let host: String
  fileprivate let identity: String

  fileprivate func owns(_ row: CompanionTarget?) -> Bool {
    if case .terminal(let place, _) = row {
      return place == CompanionTarget.place(bot: bot.id, on: target.owner)
    }
    return row?.botHeader == target
  }
}

extension CompanionStore {
  public func managedBot(_ target: CompanionTarget) -> ManagedBot? {
    guard case .bot(let sourceID, let id, nil) = target, let host = source(sourceID),
      let identity = host.session.currentIdentity,
      let bot = host.session.bots.first(where: { $0.id == id && $0.hostId == "local" })
    else { return nil }
    return ManagedBot(
      target: target, bot: bot, host: host.isLocal ? "Local" : host.label, identity: identity)
  }

  /// Orca treats the local socket as a CLI caller. Only a paired owner can create or delete Bots.
  func botOwnerClient(_ host: WorkspaceSource) async -> (any OrcaUnaryRpcTransport)? {
    let store = host.session
    let identity = store.currentIdentity
    if case .liveUnix = store.connectionStatus { await store.upgradeLocalToLiveStream(persist: false) }
    guard let client = store.wsClient, host.isReachable, store.currentIdentity == identity,
      source(host.id)?.session === store, !Task.isCancelled
    else {
      error = "Connect to Orca as the owner to manage Bots"
      return nil
    }
    return client
  }

  private func owner(of item: ManagedBot) -> WorkspaceSource? {
    guard !refuses(item.target) else { return nil }
    guard let host = source(item.target.owner), host.isReachable,
      let live = managedBot(item.target), live.identity == item.identity,
      live.bot.folderWorkspaceId == item.bot.folderWorkspaceId
    else {
      error = "Bot unavailable"
      return nil
    }
    return host
  }

  @discardableResult
  public func saveAvatar(_ draft: BotAvatarDraft, for item: ManagedBot) async -> Bool {
    guard !busy, draft.changed, let host = owner(of: item) else { return false }
    guard let client = host.session.transport else {
      error = "Host unavailable"
      return false
    }
    busy = true
    defer { busy = false }
    error = nil
    let store = host.session
    let epoch = store.connectionID
    let rpc = CompanionRPC(client)
    do {
      let saved: OrcaBot
      let data: Data?
      if let picture = draft.upload {
        saved = try await rpc.uploadAvatar(picture, for: item.bot.id)
        data = picture.png
      } else if let mascot = draft.mascot {
        saved = try await rpc.setMascot(mascot, for: item.bot.id)
        data = await store.artwork.mascot(mascot.id)
      } else {
        return false
      }
      guard connection(of: host.id) == epoch, owner(of: item)?.session === store,
        saved.hostId == item.bot.hostId, saved.folderWorkspaceId == item.bot.folderWorkspaceId
      else { throw OrcaRpcError.closed }
      store.installBotPicture(saved, data: data)
      rebuild()
      if let picture = draft.upload {
        await store.artwork.remember(picture, for: saved, scope: item.identity)
      }
      return true
    } catch {
      // A lost reply can follow a committed write. Never repeat the mutation automatically.
      if store.connectionID == epoch { await store.refreshBots() }
      self.error = Self.words(for: error, else: "Couldn’t save the Bot avatar")
      return false
    }
  }

  /// The user has confirmed removal of this Bot only. Orca stops its workers and removes its
  /// folder workspace. There is no separate chat close, filesystem deletion or Undo.
  @discardableResult
  public func deleteBot(_ item: ManagedBot) async -> Bool {
    guard !busy, canNavigate, let host = owner(of: item) else { return false }
    busy = true
    defer { busy = false }
    error = nil
    let store = host.session
    guard let client = await botOwnerClient(host), owner(of: item)?.session === store, canNavigate else {
      return false
    }
    let epoch = store.connectionID
    let bot = item.bot
    let position = snapshot.bots.firstIndex { $0.id == item.target } ?? 0
    // botsChanged can reach the store before the reply and retire the outline and active session.
    var sessions = Set((store.outline.chats[bot.id] ?? []).flatMap { [$0.id, $0.sessionID] })
    if let home = bot.chatSessionId { sessions.insert(home) }
    let owners = BotStatusOwners(store.bots)
    for status in store.sessionStatuses.values where owners.id(for: status) == bot.id {
      sessions.insert(status.sessionId)
    }
    let unconfirmed = "Couldn’t confirm deletion. Check the Bot list before retrying."
    do {
      try await CompanionRPC(client).deleteBot(bot.id)
    } catch {
      guard connection(of: host.id) == epoch else {
        self.error = unconfirmed
        return false
      }
      let unknown = (error as? OrcaRpcError)?.leavesOutcomeUnknown == true
      if unknown { await store.refreshBots() }
      guard store.botsError == nil, store.bots.allSatisfy({ $0.id != bot.id }) else {
        self.error = unknown ? unconfirmed : Self.words(for: error, else: "Couldn’t delete the Bot")
        return false
      }
    }
    guard connection(of: host.id) == epoch, source(host.id)?.session === store else {
      error = unconfirmed
      return false
    }
    store.forgetBot(bot, sessions: sessions)
    if let folder = bot.folderKey {
      inventoryTickets[host.id] = nil
      for terminal in inventories[host.id] ?? [] where terminal.workspace == folder {
        forgetTerminal(terminal, on: host)
      }
    }
    collapsed.remove(item.target)
    order.forgetBot(item.target.orderKey, in: preferences)
    if item.owns(previous[.bots]) { previous[.bots] = nil }
    if item.owns(closedChat?.target) { dismissClosedChat() }
    rebuild()
    guard item.owns(selection), canNavigate else { return true }
    retireRoute()
    // Prefer the next visible Bot, then the preceding one. Leave the Bots page empty if none remain.
    let siblings = snapshot.bots
    let candidates = siblings.dropFirst(position) + siblings.prefix(position).reversed()
    if let next = candidates.first(where: { !isOffline($0.id) }) {
      await select(next.id, sidebar: false)
    }
    return true
  }
}
