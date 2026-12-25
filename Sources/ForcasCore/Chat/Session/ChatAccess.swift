import CryptoKit
import Foundation
import OrcaProtocol

enum ChatRestriction: String, Sendable {
  case foreignWorktree, ambiguousWorktree, foreignBot, pausedBot, botStatusUnavailable, transcript,
    closedWorker

  var message: String {
    switch self {
    case .foreignWorktree: "Open this worktree on its own Orca host."
    case .ambiguousWorktree: "Orca returned this worktree ID on multiple hosts."
    case .foreignBot: "Open this bot on its own Orca host."
    case .pausedBot: "Paused bot · History only"
    case .botStatusUnavailable: "Bot status unavailable · History only"
    case .transcript: "History only · Open in Orca to reply"
    case .closedWorker: "This worker has closed"
    }
  }
}

/// Only gate transitions invalidate this value. Neither the draft nor server prose belongs in logs.
public struct ChatGateState: Equatable, Sendable {
  let epoch: UUID
  let transport: String
  let restriction: ChatRestriction?
  let historyProblem: Bool
  let transcriptOnly: Bool
  let ready: Bool
  let submitting: Bool
  let editingQueue: Bool
  let waiting: Bool
  let suspended: Bool

  public var editable: Bool { restriction == nil && !submitting && !editingQueue }
  var summary: String {
    "readOnlyReason=\(restriction?.rawValue ?? "none") historyProblem=\(historyProblem)"
      + " transcriptOnly=\(transcriptOnly) editable=\(editable) ready=\(ready)"
      + " submitting=\(submitting) queueEditor=\(editingQueue) waiting=\(waiting) suspended=\(suspended)"
  }
}

enum ChatRead: String { case bots, history, transcript, subscribe }

extension ForcasStore {
  private var transportKind: String {
    switch connectionStatus {
    case .liveUnix: "unix"
    case .liveWebSocket: runtimeIsLocal ? "localWS" : "pairedWS"
    case .connecting: "connecting"
    case .offline: "offline"
    }
  }

  public var chatGate: ChatGateState {
    ChatGateState(
      epoch: connectionID, transport: transportKind, restriction: chatRestriction,
      historyProblem: historyProblem != nil, transcriptOnly: transcriptOnly, ready: chatReady,
      submitting: activeDraft.submitting, editingQueue: activeDraft.editor != nil,
      waiting: waitingForAction, suspended: workspaceSuspended)
  }

  private var gateScope: String? {
    guard let id = activeSessionId else { return nil }
    let scope = (currentIdentity ?? avatarScope) + "\u{1f}" + id
    let key = SHA256.hash(data: Data(scope.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    return "session=\(key) epoch=\(connectionID.uuidString) transport=\(transportKind)"
  }

  var chatGateLogMessage: String? {
    guard let gateScope else { return nil }
    return "gate \(gateScope) \(chatGate.summary)"
  }

  public func logChatGate() {
    guard let message = chatGateLogMessage else { return }
    AppLogger.chat.notice(message)
  }

  func chatFailureLogMessage(_ stage: ChatRead, _ error: any Error) -> String? {
    guard let gateScope else { return nil }
    let rpc = error as? OrcaRpcError
    // A legacy runtime_error may put arbitrary text in situation. Allow only known symbols.
    let code: String
    switch rpc?.situation {
    case "method_not_found", "unknown_method", "method_not_supported",
      "structured_agent_session_unsupported", "agent_session_journal_unreadable",
      "permission_denied", "forbidden", "unauthorized", "agent_no_transcript",
      "agent_unknown", "agent_session_not_found", "runtime_error":
      code = rpc?.situation ?? "unknown"
    default:
      switch rpc {
      case .timeout: code = "timeout"
      case .closed: code = "closed"
      case .notSent: code = "notSent"
      case .invalidResponse: code = "invalidResponse"
      default: code = "unknown"
      }
    }
    let reason: String
    switch rpc?.refusal?.reason {
    case "clientCapabilityMissing", "hostDisabled", "hostUnsupported", "journalUnavailable",
      "journalWrittenByNewerOrca", "journalCorrupt", "journalStorageFull":
      reason = rpc?.refusal?.reason ?? "unknown"
    case nil: reason = "none"
    default: reason = "unknown"
    }
    return "read=\(stage.rawValue) \(gateScope) refusal=\(code) reason=\(reason)"
  }

  func logChatFailure(_ stage: ChatRead, _ error: any Error) {
    guard let event = chatFailureLogMessage(stage, error), lastChatFailure != event else { return }
    lastChatFailure = event
    AppLogger.chat.warning(event)
  }
}
