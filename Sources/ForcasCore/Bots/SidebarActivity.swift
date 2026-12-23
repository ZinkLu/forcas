import Foundation
import OrcaProtocol

extension ForcasStore {
  /// An index row establishes membership. The shared status stream can refine the
  /// row, but an old journal read cannot keep a background Unix chat working.
  func sidebarStatus(_ chat: OrcaBotChatRow, workspace: String) -> OrcaSessionStatus {
    let stamp = max(chat.lastActivityAt, chat.completedAt ?? 0)
    // A Worker that waits says nothing about the chat it belongs to.
    let independentGate = chat.home && chat.activity == .attention && chat.completedAt != nil
    let summary = OrcaSessionStatus(
      sessionId: chat.sessionID, workspaceId: workspace, agent: chat.agent ?? "",
      status: independentGate ? .attention : chat.activity ?? .idle,
      conversationName: chat.title, updatedAt: stamp, statusStartedAt: chat.completedAt)
    guard let status = sessionStatuses[chat.sessionID],
      status.workspaceId.isEmpty || status.workspaceId == workspace
        || status.workspaceId == "folder:" + workspace,
      !independentGate || status.status == .attention,
      status.updatedAt > stamp || chat.activity == nil
    else { return summary }
    if drivesSidebar && wsClient == nil && chat.activity != nil
      && (workspaceSuspended || activeSessionId != chat.sessionID)
    {
      return summary
    }
    return status
  }
}

extension ForcasStore {
  /// The host sets unseen only on bot-originated root threads. Old hosts
  /// do not advertise a separate capability, so remember method absence.
  public func markViewedBotChat(session: String, focused: Bool) async {
    guard focused, chatReady, !workspaceSuspended, allowsChatActions, !transcriptOnly,
      activeSessionId == session, navigation.sidebar == .bots, navigation.surface == .gui,
      let bot = selectedBot, bot.hostId == "local", let client = transport,
      let row = activeBotChats.first(where: { $0.sessionID == session }), row.unseen,
      seenUnavailable != connectionID, !Task.isCancelled, seenInFlight.insert(row.id).inserted
    else { return }
    let epoch = connectionID
    defer { seenInFlight.remove(row.id) }
    do {
      _ = try await client.call(
        method: "bots.chats.seen", params: ["sessionIds": .array([.string(row.id)])], timeoutSeconds: 5)
    } catch OrcaRpcError.rpcError(let code, _, _)
      where code == "method_not_found" || code == "method_not_supported"
    {
      seenUnavailable = epoch
    } catch {}
  }
}
