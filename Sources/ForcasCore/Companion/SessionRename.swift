import Foundation
import OrcaProtocol

/// A menu may outlive its connection or the PTY occupying a pane.
public struct SessionRename: Equatable, Sendable {
  public let target: CompanionTarget
  public let title: String
  fileprivate let source: String
  fileprivate let epoch: UUID
  fileprivate let terminal: OrcaTerminal?

  public func accepts(_ input: String) -> Bool {
    target.isTerminal || CompanionRPC.chatName(input) != nil
  }
}

extension CompanionStore {
  public func renameItem(for target: CompanionTarget) -> SessionRename? {
    guard target.isLeaf, let row = snapshot.row(target) else { return nil }
    if target.isTerminal {
      guard let (item, tty) = instance(target), item.isReachable, tty.connected, !tty.unverifiable,
        !tty.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        inventory(item.id, epoch: item.session.connectionID)?.contains(where: {
          $0.isSameProcess(as: tty)
        }) == true
      else { return nil }
      return .init(
        target: target, title: row.title, source: item.id, epoch: item.session.connectionID,
        terminal: tty)
    }
    guard let item = source(target.owner), item.isReachable, let session = target.session,
      !session.isEmpty
    else { return nil }
    let store = item.session
    let title: String
    switch target {
    case .bot(_, let bot, _):
      guard store.mainChat(of: bot) != session,
        let chat = store.outline.chats[bot]?.first(where: {
          $0.sessionID == session && !$0.closed && !$0.home
        })
      else { return nil }
      title = chat.displayTitle
    case .worktree(_, let key, let tab?):
      guard store.navigation.routeIssue(for: key) == nil, let tree = tree(item.id, key),
        let chat = tabs(in: tree).first(where: { $0.id == tab })?.chat
      else { return nil }
      title = chat.displayTitle
    default: return nil
    }
    return .init(target: target, title: title, source: item.id, epoch: store.connectionID, terminal: nil)
  }

  /// Returns a problem for the dialog. The selection, composer and PTY stay where they are.
  public func rename(_ item: SessionRename, to input: String) async -> String? {
    guard !busy else { return "Another operation is in progress" }
    guard item.accepts(input) else { return "Enter a chat name up to 4,096 characters" }
    guard let current = renameItem(for: item.target), current.epoch == item.epoch,
      current.source == item.source, let store = source(item.source)?.session, let client = store.transport
    else { return "Session unavailable" }
    busy = true
    defer { busy = false }
    let rpc = CompanionRPC(client)
    do {
      if let tty = item.terminal {
        guard current.terminal?.isSameProcess(as: tty) == true else { return "Terminal changed" }
        let title = try await rpc.renameTerminal(tty, title: input)
        guard connection(of: item.source) == item.epoch else { return "Host disconnected" }
        inventoryTickets[item.source] = nil
        setTerminalTitle(title, for: tty, on: item.source)
      } else if let session = item.target.session {
        let name = try await rpc.renameChat(session, name: input)
        guard connection(of: item.source) == item.epoch else { return "Host disconnected" }
        store.applyConversationNames([session: name])
      }
      rebuild()
      return nil
    } catch CompanionRPC.RenameError.notApplied {
      return "Orca didn’t apply the new name"
    } catch CompanionRPC.RenameError.terminalChanged {
      return "Terminal changed. Open its menu again."
    } catch {
      return Self.words(
        for: error,
        else: item.target.isTerminal ? "Couldn’t rename this terminal" : "Couldn’t rename this chat")
    }
  }
}
