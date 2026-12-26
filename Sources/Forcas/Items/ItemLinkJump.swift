import AppKit
import ForcasCore
import Foundation
import OrcaProtocol

/// Opens Bot links from chat Markdown (`item:<n>`, `bot:`, `bot-chat:`, `conversation:`, `orca:`).
/// `item:<n>` normally jumps inside the chat page first; Swift only handles the drawer fallback and
/// the non-item links. It never launches external Orca.app for an `item:` link.
extension CompanionUI {
  /// Fallback for `item:<number>` when the chat stream has no bubble for it: opens this Bot's Items
  /// drawer and its item page. Degrades without opening external apps or doing anything in non-Bot views.
  func openItemFromLink(_ number: Int) {
    guard number > 0, number < 10_000_000_000 else { return }
    Task { [weak self] in
      await self?.showItemInDrawer(number)
    }
  }

  /// Links that are not web addresses or files: Bot mentions, another chat of a Bot, or Orca deep links.
  func openCustomLinkFromChat(_ url: URL) {
    guard let scheme = url.scheme?.lowercased() else { return }
    switch scheme {
    case "orca":
      // Only an explicit `orca://` deep link may leave for external Orca.app.
      guard url.host?.isEmpty == false else { return }
      NSWorkspace.shared.open(url)
    case "bot":
      guard let raw = Self.suffix(of: url, prefix: "bot:"), Self.isBotID(raw) else { return }
      Task { [weak self] in
        await self?.jumpToBot(raw)
      }
    case "bot-chat":
      guard let raw = Self.suffix(of: url, prefix: "bot-chat:") else { return }
      let parts = raw.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
      guard parts.count == 2, let bot = parts.first, Self.isBotID(bot),
        let chat = parts.last, Self.isChatID(chat)
      else { return }
      Task { [weak self] in
        await self?.jumpToChat(bot, chat: chat)
      }
    case "conversation":
      guard let target = Self.conversationTarget(url) else { return }
      Task { [weak self] in
        await self?.jumpToChat(target.bot, chat: target.chat)
      }
    default:
      break
    }
  }

  // MARK: - Drawer fallback for item links

  private func showItemInDrawer(_ number: Int) async {
    guard number > 0, number < 10_000_000_000 else { return }
    let store = store
    guard let drawer = store.drawerBot else { return }
    let botID = drawer.bot.id
    let session = drawer.source.session
    let items = session.botItems

    if items.access == .hidden { await items.prepare() }
    guard !Task.isCancelled, items.access != .hidden else { return }

    // Switch the drawer to Items before opening it so opening never loads a file tree it will not show.
    await store.showDrawer(.items)
    if !store.showingFiles {
      await store.toggleFiles()
    }
    if showsPanel {
      onExpand()
    } else {
      onResize()
    }
    guard !Task.isCancelled else { return }
    items.watch(botID)
    items.retry()

    // The item is already in the board Forcas holds. `open` also refreshes its page from the host.
    if let row = items.board(of: botID)?.all.first(where: { $0.item.number == number }) {
      items.open(row.id, of: botID)
      return
    }

    // The list has not caught up (or the item is an older closed one): ask the host by number, then
    // select by the item's uid.
    guard let transport = session.connection.transport else { return }
    let reply = try? await transport.call(
      method: "bots.items.owner.show",
      params: ["item": .string(String(number)), "newest": true],
      timeoutSeconds: 8
    )
    guard !Task.isCancelled, let reply, let detail = BotItemDetail(reply),
      detail.item.number == number
    else { return }
    // Never pull the drawer back to an item after the reader moved to another Bot, tab or chat meanwhile.
    guard store.showingFiles, items.pane(of: botID) == .items,
      store.drawerBot.map({ $0.bot.id == botID && $0.source.id == drawer.source.id }) == true
    else { return }
    items.open(detail.item.uid, of: botID)
  }

  // MARK: - Bot and chat jumps

  /// True when the item's chat is reachable and differs from the currently displayed Bot chat.
  func canJumpToItemChat(_ chat: BotItem.Chat, bot botID: String, source sourceID: String) -> Bool {
    guard !chat.gone, let source = store.workspaceSource(sourceID) else { return false }
    let session = source.session
    if case .bot(let currentSource, let currentBot, let currentChat)? = store.selection,
      currentSource == sourceID, currentBot == botID
    {
      if chat.kind == .home, currentChat == nil { return false }
      if currentChat == chat.id { return false }
    }
    if chat.kind == .home { return true }
    let inActive =
      session.selectedBotId == botID
      && session.activeBotChats.contains(where: { $0.sessionID == chat.id && !$0.closed })
    let inOutline =
      session.outline.chats[botID]?.contains(where: { $0.sessionID == chat.id && !$0.closed }) ?? false
    return inActive || inOutline
  }

  func openItemChat(_ chat: BotItem.Chat, bot botID: String, source sourceID: String) {
    guard canJumpToItemChat(chat, bot: botID, source: sourceID) else { return }
    select(.bot(source: sourceID, bot: botID, chat: chat.kind == .home ? nil : chat.id))
  }

  private func jumpToBot(_ botID: String) async {
    guard let source = store.drawerBot?.source ?? store.source,
      source.session.bots.contains(where: { $0.id == botID })
    else { return }
    await store.select(.bot(source: source.id, bot: botID, chat: nil))
  }

  private func jumpToChat(_ botID: String?, chat: String) async {
    guard let source = store.drawerBot?.source ?? store.source else { return }
    let session = source.session
    guard let targetBot = botID ?? session.selectedBotId, !targetBot.isEmpty else { return }
    // Only select chats we already know are open for this Bot: `select` clears the selection when a
    // target chat does not exist, and a mistyped link must never throw the reader out of their chat.
    let inActive =
      session.selectedBotId == targetBot
      && session.activeBotChats.contains(where: { $0.sessionID == chat && !$0.closed })
    let inOutline =
      session.outline.chats[targetBot]?.contains(where: { $0.sessionID == chat && !$0.closed }) ?? false
    guard inActive || inOutline else { return }
    await store.select(.bot(source: source.id, bot: targetBot, chat: chat))
  }

  // MARK: - Link parsing

  private static func suffix(of url: URL, prefix: String) -> String? {
    let raw = url.absoluteString
    guard raw.lowercased().hasPrefix(prefix.lowercased()) else { return nil }
    let body = String(raw.dropFirst(prefix.count))
    return body.isEmpty ? nil : body
  }

  private static func isBotID(_ value: String) -> Bool {
    (1...128).contains(value.utf8.count)
      && value.utf8.allSatisfy { byte in
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
          || byte == 95
      }
  }

  private static func isChatID(_ value: String) -> Bool {
    (1...256).contains(value.utf8.count)
      && value.utf8.allSatisfy { byte in
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
          || byte == 95
      }
  }

  private static func conversationTarget(_ url: URL) -> (bot: String?, chat: String)? {
    let host = (url.host ?? "").removingPercentEncoding ?? (url.host ?? "")
    let segments = url.path.split(separator: "/", omittingEmptySubsequences: true).map { part in
      String(part).removingPercentEncoding ?? String(part)
    }
    if !host.isEmpty {
      if segments.isEmpty, isChatID(host) { return (nil, host) }
      if segments.count == 1, let chat = segments.first, isBotID(host), isChatID(chat) {
        return (host, chat)
      }
      return nil
    }
    if segments.count == 1, let chat = segments.first, isChatID(chat) { return (nil, chat) }
    return nil
  }
}
