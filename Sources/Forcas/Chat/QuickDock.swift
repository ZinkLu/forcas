import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

extension ForcasStore {
  /// What Return and Send do with this draft, in the window and in the small panel.
  func quickState(of draft: ChatDraft) -> ChatComposerState {
    var state = ChatComposerState()
    let actions = replyActions
    state.editable = draft === activeDraft && chatGate.editable
    state.working = isActiveSessionWorking
    state.waiting = waitingForAction
    state.canSend = !state.working && canSubmit(.message)
    state.canQueue = canSubmit(.queue)
    state.canSteer = canSubmit(.steer)
    state.offersQueue = actions.queue
    state.offersSteer = actions.steer
    return state
  }
}

/// The composer of the small panel. It writes in the same draft as the one in the window.
// elyx: blocks/notch-dock.elyx#stickyComposer
struct QuickDock: View {
  @ObservedObject var ui: CompanionUI
  @ObservedObject var session: ForcasStore
  @Bindable var draft: ChatDraft
  let promptOwnsFocus: Bool
  let isReady: Bool
  @Environment(\.glassPalette) private var glass

  private var hasAttachments: Bool {
    !draft.attachments.items.isEmpty || !draft.textAttachments.isEmpty || draft.attachments.busy
  }

  private var issue: String? {
    let failure = draft.failedSubmission.map { $0.isEmpty ? "Delivery failed" : $0 }
    return draft.attachments.issue ?? draft.deliveryWarning ?? failure ?? draft.actionError
      ?? session.historyProblem
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      // Retry, Discard and everything else that can be done about it is in the window.
      if let issue {
        Text(verbatim: issue).font(CompanionType.caption.regular).foregroundStyle(glass.error).lineLimit(2)
          .padding(.horizontal, 4)
      }
      if !session.transcriptOnly {
        if hasAttachments {
          ExpandButton(ui: ui).frame(maxWidth: .infinity).frame(height: 40)
        } else {
          QuickComposer(
            text: $draft.composerText, state: state, promptOwnsFocus: promptOwnsFocus,
            send: { [ui, session, draft] delivery in
              await session.submit(draft, delivery: delivery)
              // `/resume` asks which chat, and only the window has that list.
              if draft.pastChats != nil { ui.onExpand() }
            },
            escape: { [ui] in
              if ui.hasPresentation { ui.show(nil) } else { ui.onMinimize() }
            },
            focusHandled: { [ui] in ui.composerFocusHandled($0) })
        }
      }
    }.padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 12)
  }

  private var state: ChatComposerState {
    var state = session.quickState(of: draft)
    if isReady { state.focusRequest = ui.composerFocus }
    return state
  }
}
