import Foundation
import OrcaProtocol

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

  /// - Parameter current: The chat on screen, when it has to stay there.
  func panelTarget(keeping current: CompanionTarget?) -> CompanionTarget? {
    if let asking = asking(bots + projects) { return asking }
    // A Bot can wait for an answer to one of its items, which belongs to no chat.
    if let bot = indicator.avatars.first(where: { $0.activity == .needsYou }) { return opened(bot.id) }
    if let current { return current }
    return indicator.avatars.first.map { opened($0.id) } ?? recentChat
  }

  private func opened(_ target: CompanionTarget) -> CompanionTarget {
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
  /// The chat the small panel opens with. Keeps the user's current chat across reopenings, unless
  /// another chat actively waits for the person.
  public var panelTarget: CompanionTarget? {
    let hasCurrentChat = selection?.session != nil && snapshot.row(selection) != nil
    let hasDraft = shownSession == session.activeSessionId && session.activeDraft.isStarted
    let keepsCurrent = hasCurrentChat || (selection?.session != nil && (workerView != nil || hasDraft))
    return snapshot.panelTarget(keeping: keepsCurrent ? selection : nil)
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
