import Foundation
import OrcaProtocol

/// A chat or terminal that was just closed. It lasts as long as the notice about it.
public struct ClosedChat: Identifiable, Equatable, Sendable {
  public let id = UUID()
  public let target: CompanionTarget
  /// Orca brings back tabs. A chat without one, and a terminal, are closed for good.
  public let canUndo: Bool
  /// It was on screen. Bringing it back shows it again.
  let wasOpen: Bool
  /// What took its place. Nil while that still opens.
  var successor: CompanionTarget?

  public var title: String { target.isTerminal ? "Terminal closed" : "Chat closed" }

  init(_ target: CompanionTarget, canUndo: Bool, wasOpen: Bool) {
    self.target = target
    self.canUndo = canUndo
    self.wasOpen = wasOpen
  }
}

/// What ⌘W closes next. An open menu comes before all of these.
public enum CloseStep: Equatable, Sendable {
  case file, worker
  case tab(CompanionTarget)
  /// Nothing here closes. The window hides instead.
  case window
}

extension CompanionStore {
  public var closeStep: CloseStep {
    if files.document != nil { return .file }
    if workerView != nil { return .worker }
    if let selection, canClose(selection) { return .tab(selection) }
    return .window
  }

  /// Main Chat stays for as long as its Bot does.
  public func canClose(_ target: CompanionTarget) -> Bool {
    guard case .bot(let sourceID, let bot, let chat?) = target else { return target.isLeaf }
    if snapshot.parent(target)?.isMain(target) == true { return false }
    return source(sourceID)?.session.mainChat(of: bot) != chat
  }

  /// Shows the notice and takes it away after a while.
  func announce(_ closed: ClosedChat) {
    noticeTask?.cancel()
    closedChat = closed
    noticeTask = Task { [weak self, noticeTime] in
      do { try await Task.sleep(for: noticeTime) } catch { return }
      if self?.closedChat?.id == closed.id { self?.closedChat = nil }
    }
  }

  public func dismissClosedChat() {
    noticeTask?.cancel()
    noticeTask = nil
    closedChat = nil
  }

  /// Brings the closed chat back, and shows it unless somebody went elsewhere meanwhile.
  public func undoClose() async {
    guard let closed = closedChat, closed.canUndo, !busy else { return }
    dismissClosedChat()
    guard !refuses(closed.target) else { return }
    busy = true
    let isBack = await reopen(closed.target)
    busy = false
    guard isBack else {
      error = "Couldn’t reopen this chat"
      return
    }
    rebuild()
    guard closed.wasOpen, closed.successor == nil || selection == closed.successor else { return }
    await select(closed.target, sidebar: false)
  }

  /// Orca reopens whichever tab was closed last in the workspace, by any client. Only its own list can
  /// tell whether that was this chat.
  private func reopen(_ target: CompanionTarget) async -> Bool {
    switch target {
    case .bot(let sourceID, let id, let chat?):
      guard let store = source(sourceID)?.session, let client = store.transport,
        let bot = store.bots.first(where: { $0.id == id }), let folder = bot.folderKey,
        (try? await CompanionRPC(client).reopenClosedTab(in: folder)) != nil
      else { return false }
      return await store.loadBotChats(bot, replacing: true)?.contains { $0.sessionID == chat } == true
    case .worktree(let sourceID, let key, let tab?):
      guard let row = tree(sourceID, key), let client = row.source.session.transport,
        (try? await CompanionRPC(client).reopenClosedTab(in: key)) != nil,
        await row.source.session.loadProjectTabs(row.workspace, replacing: true)
      else { return false }
      return row.source.session.outline.tabs[key]?.contains { $0.id == tab } == true
    default: return false
    }
  }
}

extension ForcasStore {
  /// The Bot's Main Chat, under the ID that its journal has now. A `/clear` changes that one.
  func mainChat(of bot: String) -> String? {
    let known = bots.first { $0.id == bot }?.chatSessionId
    let open = (outline.chats[bot] ?? []).filter { !$0.closed }
    let row = open.first(where: \.home) ?? open.first { $0.id == known || $0.sessionID == known }
    return row?.sessionID ?? known
  }
}
