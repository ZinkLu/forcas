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
        issue, error: true, actions: [.init("Dismiss", perform: draft.acknowledgeDeliveryWarning), open])
    }
    if let failure = draft.failedSubmission {
      let empty = draft.text.isEmpty && !draft.attachments.pending
      return .init(
        failure.isEmpty ? "Delivery failed" : failure, error: true,
        actions: [
          .init(empty ? "Restore" : "Swap Draft", perform: empty ? draft.restoreFailure : draft.swapFailure),
          .init("Discard", perform: draft.discardFailure)
        ])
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
    if let issue = draft.models.error, draft.models.invalid {
      return .init(
        issue, error: true,
        actions: [.init("Reload") { Task { await session.loadModels(for: draft, refresh: true) } }])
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
