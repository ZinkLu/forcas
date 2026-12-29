import Foundation
import Observation
import OrcaProtocol

public struct ChatCompactInput: Equatable, Sendable {
  public let instructions: String?
  public init?(_ text: String) {
    let parts = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
    guard parts.first?.lowercased() == "/compact" else { return nil }
    let detail = parts.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    instructions = detail.isEmpty ? nil : detail
  }
}

@MainActor
@Observable
public final class ChatQueueEditor: Identifiable {
  public let id = UUID()
  public let card: OrcaQueueCard
  public var text: String
  public private(set) var held = false
  public private(set) var issue: String?
  @ObservationIgnored fileprivate var leaseID: String?
  fileprivate init(_ card: OrcaQueueCard, text: String) {
    self.card = card
    self.text = text
  }

  public var canSave: Bool {
    held && text != card.editText && text.utf8.count <= 256 * 1024
      && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || card.hasImages)
      && ChatCompactInput(text) == nil
  }
  fileprivate func mark(held: Bool, issue: String? = nil) {
    self.held = held
    self.issue = issue
  }
}

extension ForcasStore {
  private var actionsReady: Bool {
    guard activeSessionId != nil, chatReady, allowsChatActions, navigation.surface == .gui,
      !isLoadingChat, !isSendingMessage, !activeDraft.submitting, activeDraft.action == nil,
      !activeDraft.stopping, activeSessionStatus?.stopping != true, !Task.isCancelled
    else { return false }
    return true
  }

  public var supportsCompact: Bool {
    commandMenu.action(for: "/compact") == .compact
  }

  var typedCompact: ChatCompactInput? {
    guard let input = ChatCompactInput(activeDraft.text),
      commandMenu.action(for: activeDraft.text, skills: activeDraft.chosenSkills) == .compact
    else { return nil }
    return input
  }

  public func canCompact(_ input: ChatCompactInput? = nil, delivery: OrcaChatDelivery? = nil) -> Bool {
    guard supportsCompact, actionsReady, !compacting, !waitingForAction,
      activeDraft.deliveryWarning == nil, activeDraft.editor == nil,
      !(activeDraft.pendingResponse || activeDraft.awaitingDispatch) || liveTurn.working,
      input?.instructions == nil || activeDraft.models.catalog?.compactInstructions == true,
      (input?.instructions?.utf8.count ?? 0) <= 256 * 1024, activeDraft.queue.pause == nil
    else { return false }
    if isActiveSessionWorking {
      return liveTurn.working && (delivery == nil || delivery == .queue)
        && followUps?.capabilities?.queuedCommands == true
    }
    return delivery == nil || delivery == .message
  }

  public func compact(_ draft: ChatDraft, typed: Bool = false, delivery: OrcaChatDelivery? = nil) async {
    guard draft === activeDraft else { return }
    let input = typed ? ChatCompactInput(draft.text) : nil
    guard
      !typed
        || (input != nil && draft.textAttachments.isEmpty && draft.attachments.items.isEmpty
          && draft.attachments.ready),
      canCompact(input, delivery: delivery)
    else { return }
    let action = OrcaChatAction.compact(instructions: input?.instructions, queue: isActiveSessionWorking)
    await perform(action, on: draft, commandText: typed ? draft.text : nil)
  }

  public var canResumeQueue: Bool {
    actionsReady && activeDraft.queue.pause != nil && activeDraft.editor == nil && !waitingForAction
      && followUps?.queue == true
  }

  public func canChange(_ card: OrcaQueueCard, edit: Bool = false) -> Bool {
    guard actionsReady, activeDraft.editor == nil, current(card) else { return false }
    if edit { return card.editText != nil && followUps?.capabilities?.editQueuedMessages == true }
    return followUps?.queue == true
  }

  private func current(_ card: OrcaQueueCard) -> Bool {
    guard card.isPersonal || card.waitingAgentMail else { return false }
    return activeDraft.queue.cards.contains(card)
  }

  public func canSendNow(_ card: OrcaQueueCard) -> Bool {
    guard canChange(card), !waitingForAction, !compacting else { return false }
    if card.hasImages && !acceptsImages { return false }
    if !isActiveSessionWorking && card.limitHeld { return false }
    // A message for another Agent never joins this Agent's turn.
    let isForeign = card.targetAgent.map { $0 != activeSessionStatus?.publishedAgent } == true
    return !isActiveSessionWorking || (card.steerable && !isForeign && replyActions.steer)
  }

  public func editQueued(_ card: OrcaQueueCard, in draft: ChatDraft) {
    guard draft === activeDraft, canChange(card, edit: true), let text = card.editText else { return }
    draft.dismissActionNotice()
    draft.editor = ChatQueueEditor(card, text: text)
  }
  public func endEditing(_ editor: ChatQueueEditor, in draft: ChatDraft) {
    guard draft.editor === editor, draft.action == nil else { return }
    draft.editor = nil
  }

  /// A hold is caller-scoped. Renewal only lives while the editor is visible.
  /// On navigation, keep the local edit in its originating draft, not the lease.
  public func hold(_ editor: ChatQueueEditor, in draft: ChatDraft) async {
    guard draft === activeDraft, draft.editor === editor, let session = activeSessionId,
      let channel = transport, allowsChatActions, followUps?.capabilities?.editQueuedMessages == true,
      let lease = OrcaEditLease(card: editor.card, session: session), current(editor.card)
    else {
      editor.mark(held: false, issue: "Original unavailable. Copy your edit or cancel.")
      return
    }
    let epoch = connectionID
    let selection = selectionID
    editor.leaseID = lease.id
    editor.mark(held: false)
    var state = OrcaEditLease.Action.acquire
    do {
      while !Task.isCancelled, epoch == connectionID, selection == selectionID, allowsChatActions,
        draft === activeDraft, draft.editor === editor, editor.leaseID == lease.id, current(editor.card)
      {
        let delay = try await lease.change(state, on: channel)
        guard !Task.isCancelled, editor.leaseID == lease.id, current(editor.card),
          draft === activeDraft, draft.editor === editor, epoch == connectionID, selection == selectionID
        else { break }
        editor.mark(held: true)
        state = .renew
        try await Task.sleep(for: delay)
      }
    } catch {
      // Expired holds and transport failures both require a fresh comparison.
    }
    if editor.leaseID == lease.id {
      editor.leaseID = nil
      editor.mark(
        held: false, issue: Task.isCancelled ? nil : "Couldn’t hold this message. Your edit is kept.")
    }
    // A cancelled view task cannot do I/O itself. Release only our own edit ID.
    if connectionID == epoch {
      _ = await Task { try? await lease.change(.release, on: channel) }.value
    }
  }

  public func saveQueued(_ editor: ChatQueueEditor, in draft: ChatDraft) async {
    guard draft === activeDraft, draft.editor === editor, actionsReady, editor.canSave,
      followUps?.capabilities?.editQueuedMessages == true,
      let session = activeSessionId, current(editor.card),
      let fingerprint = editor.card.fingerprint(session: session)
    else {
      editor.mark(held: false, issue: "This message changed. Your edit is kept.")
      return
    }
    await perform(.edit(id: editor.card.id, fingerprint: fingerprint, text: editor.text), on: draft)
  }

  public func moveQueued(
    _ card: OrcaQueueCard, relativeTo anchor: OrcaQueueCard, after: Bool, in draft: ChatDraft
  ) async {
    guard draft === activeDraft, followUps?.capabilities?.reorder == true, canChange(card),
      card.isPersonal, anchor.isPersonal, card.id != anchor.id, draft.queue.cards.contains(anchor)
    else { return }
    await perform(.move(id: card.id, anchor: anchor.id, after: after), on: draft)
  }

  public func steerHead(in draft: ChatDraft, displayed: ChatQueue? = nil) async {
    // A newer publication can arrive between the key event and the MainActor task.
    let shown = displayed ?? draft.queue
    guard draft === activeDraft, liveTurn.working, shown.version == draft.queue.version,
      let target = shown.nextCard, target == draft.queue.nextCard, canSendNow(target)
    else { return }
    await sendQueued(target, in: draft)
  }

  public func removeQueued(_ card: OrcaQueueCard, in draft: ChatDraft) async {
    guard draft === activeDraft, canChange(card) else { return }
    await perform(.remove(card.id), on: draft)
  }
  public func sendQueued(_ card: OrcaQueueCard, in draft: ChatDraft) async {
    guard draft === activeDraft, canSendNow(card) else { return }
    var fingerprint: String?
    if followUps?.capabilities?.queuedSendFingerprint == true {
      guard let session = activeSessionId, let digest = card.fingerprint(session: session) else { return }
      fingerprint = digest
    }
    await perform(.sendNow(card.id, fingerprint: fingerprint), on: draft)
  }
  public func resumeQueue(_ draft: ChatDraft) async {
    guard draft === activeDraft, canResumeQueue else { return }
    await perform(.resume, on: draft)
  }

  func perform(_ action: OrcaChatAction, on draft: ChatDraft, commandText: String? = nil) async {
    guard let client = transport, let session = activeSessionId, actionsReady, draft === activeDraft else {
      return
    }
    let selection = selectionID
    let epoch = connectionID
    let operation = CanonicalFingerprint.makeOperationId()
    let version = draft.queue.version
    let params = OrcaChatMutation.parameters(
      method: action.method, session: session, fence: currentFence,
      operation: operation, fields: action.fields)
    draft.dismissActionNotice()
    draft.sendError = nil
    draft.action = action

    let timeout: TimeInterval =
      switch action {
      case .compact, .conversation: 195
      default: 15
      }
    func stillHere() -> Bool { epoch == connectionID && selection == selectionID && draft === activeDraft }
    do {
      let reply = try await client.call(method: action.method, params: params, timeoutSeconds: timeout)
      let result = try action.read(reply, operation: operation)
      switch result {
      case .updated:
        if case .edit(let id, _, let text) = action, var saved = draft.queuedInputs[id] {
          saved.text = text
          saved.pastes = []
          saved.skills.removeAll { !text.contains($0.token) }
          draft.queuedInputs[id] = saved
        }
        draft.editor = nil
      case .removed:
        if case .remove(let id) = action { draft.queuedInputs[id] = nil }
      case .resumed: break
      case .compacted:
        // The command result is not token usage. The journal distinguishes skipped from completed.
        break
      case .queued(let card):
        switch card.state {
        case .returned, .withdrawn: throw OrcaChatAction.Failure.rejected
        case .waiting:
          guard !card.failed else { throw OrcaChatAction.Failure.rejected }
          if case .compact = action, stillHere() {
            if let commandText { draft.queuedInputs[card.id] = .init(text: commandText) }
            draft.queue.acknowledge(card, versionAtSend: version)
          }
          if case .sendNow = action { draft.actionNote = "Waiting for the agent to take this message." }
        case .dispatched: break
        }
      case .submission(let record):
        if stillHere() { updateQueue(.null, submissions: ["submissions": .array([record])]) }
        switch record["dispatchState"]?.stringValue {
        case "refused", "rejected", "failed", "cancelled":
          throw ChatDispatchRefusal(record, agent: draft.followUpAgent)
        case "pending", "accepted": break
        case "unknown" where !ChatSubmissions.ambiguous(record): break
        default: throw OrcaChatAction.Failure.unconfirmed
        }
      }
      if let commandText, draft.text == commandText, draft.textAttachments.isEmpty { draft.text = "" }
      if case .remove = action { draft.clearHeldWarning() }
      if case .sendNow = action { draft.clearHeldWarning() }
      if case .resume = action { draft.clearHeldWarning() }
    } catch {
      if case .sendNow(let id, _) = action, let card = draft.queue.cards.first(where: { $0.id == id }),
        card.isPersonal, error as? OrcaChatAction.Failure != .changed
      {
        draft.failedQueueID = id
        draft.recoveredQueue.remove(id)
      }
      if let refusal = error as? ChatDispatchRefusal {
        draft.actionError = refusal.localizedDescription
      } else if let refusal = error as? OrcaSwitchRefusal {
        draft.actionError = refusal.text
      } else if let failure = error as? OrcaChatAction.Failure {
        draft.actionError = failure.localizedDescription
      } else {
        draft.actionError =
          (ChatConfigurationError.denied(error) ? OrcaChatAction.Failure.denied : .unconfirmed)
          .localizedDescription
      }
    }
    draft.action = nil
    if action == .clear {
      if stillHere(), draft.actionError == nil, let bot = selectedBot, navigation.sidebar == .bots {
        await loadBotChats(bot, replacing: true)
      }
      if stillHere() { await reloadActiveChatHistory(sessionId: session) }
      return
    }
    if stillHere(), !Task.isCancelled { await refreshQueue(draft, clearNotice: false) }
  }

  /// Read only the current queue publication. Avoid replacing the transcript,
  /// reading position or a newer subscription update while verifying a mutation.
  public func refreshQueue(_ draft: ChatDraft, clearNotice: Bool = true) async {
    guard draft === activeDraft, let channel = transport, let session = activeSessionId, allowsChatActions
    else { return }
    let selection = selectionID
    let epoch = connectionID
    let version = draft.queue.version
    do {
      let raw = try await channel.call(
        method: "agentSession.history",
        params: ["sessionId": .string(session), "direction": "tail", "limit": 1], timeoutSeconds: 6)
      guard selection == selectionID, draft === activeDraft, connectionID == epoch, !Task.isCancelled else {
        return
      }
      if version == draft.queue.version {
        guard let page = raw["page"], page["sessionId"]?.stringValue == session,
          page["fence"]?.intValue == currentFence,
          OrcaQueuePublication(page) != nil
        else { throw OrcaRpcError.invalidResponse }
        updateQueue(page, submissions: page)
      }
      if clearNotice { draft.dismissActionNotice() }
    } catch {
      if selection == selectionID, connectionID == epoch, draft.actionError == nil {
        draft.actionError = "Couldn’t refresh the queue."
      }
    }
  }
}
