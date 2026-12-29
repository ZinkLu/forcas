import ForcasChatUI
import SwiftUI

extension SessionComposerDock {
  var feedback: ChatFeedback? {
    let open = ChatFeedback.Action("Open in Orca", perform: ui.openOrca)
    let retry = ChatFeedback.Action("Retry") { Task { await session.retryHistory(for: draft) } }
    if let issue = draft.attachments.issue {
      return .init(issue, error: true, actions: [.init("Dismiss", perform: draft.attachments.dismissIssue)])
    }
    if let issue = draft.deliveryWarning {
      return .init(
        issue, error: true,
        actions: draft.awaitingProof
          ? [open] : [.init("Dismiss", perform: draft.acknowledgeDeliveryWarning), open])
    }
    if let error = draft.sendError {
      return .init(error, error: true, actions: [.init("Dismiss", perform: draft.dismissSendError)])
    }
    if let issue = draft.actionError ?? draft.actionNote {
      return .init(
        issue, error: draft.actionError != nil,
        actions: [.init("Dismiss", perform: draft.dismissActionNotice)])
    }
    if let issue = session.historyProblem {
      return .init(issue, error: true, actions: session.canRetryHistory ? [retry, open] : [open])
    }
    if session.missingRequest { return .init("Needs You", actions: [open]) }
    if let reason = session.readOnlyReason {
      return .init(reason, actions: session.canRetryHistory ? [retry, open] : [open])
    }
    if let error = session.lastErrorMessage {
      return .init(error, error: true, actions: [.init("Dismiss") { session.lastErrorMessage = nil }])
    }
    if let note = session.usageLimitNotice { return .init(note) }
    if draft.queue.pause != nil, draft.queue.cards.allSatisfy(\.waitingAgentMail) {
      let resume = ChatFeedback.Action("Resume") { Task { await session.resumeQueue(draft) } }
      return .init("Queue paused.", actions: [session.canResumeQueue ? resume : open])
    }
    if let issue = draft.models.error, draft.models.invalid {
      return .init(
        issue, error: true,
        actions: [
          .init("Reload") { Task { await session.loadModels(for: draft, refresh: true) } },
          .init("Use Default") { Task { await session.choose(nil, for: draft) } }
        ])
    }
    if let text = session.interruptedText, draft.text.isEmpty {
      return .init("Interrupted", actions: [.init("Restore") { draft.text = text }])
    }
    if let uploading = draft.attachments.uploading {
      return .init("Uploading \(uploading) of \(draft.attachments.items.count)")
    }
    return nil
  }
}
