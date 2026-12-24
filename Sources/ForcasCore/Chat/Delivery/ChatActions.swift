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
    let menu = activeDraft.models
    return menu.epoch == connectionID && menu.catalog?.canCompact == true && !menu.loading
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

  public var compactIssue: String? {
    let draft = activeDraft
    guard let input = ChatCompactInput(draft.text), draft.action == nil else { return nil }
    if !draft.textAttachments.isEmpty { return "Remove text attachments to compact." }
    if !draft.attachments.items.isEmpty { return "Remove images to compact." }
    if draft.models.loading { return nil }
    if !supportsCompact { return "Compact isn’t available for this chat." }
    if input.instructions != nil && draft.models.catalog?.compactInstructions != true {
      return "This agent only accepts /compact without instructions."
    }
    if (input.instructions?.utf8.count ?? 0) > 256 * 1024 { return "Shorten the instructions." }
    if isActiveSessionWorking && followUps?.capabilities?.queuedCommands != true {
      return "Wait for this turn to finish before compacting."
    }
    return nil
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
    return activeDraft.queue.cards.contains {
      $0.id == card.id && $0.body == card.body && $0.state == card.state
        && $0.paused == card.paused && $0.failed == card.failed && $0.steering == card.steering
        && ($0.isPersonal || $0.waitingAgentMail)
    }
  }

  public func canSendNow(_ card: OrcaQueueCard) -> Bool {
    guard canChange(card), !waitingForAction, !compacting else { return false }
    if card.hasImages && !acceptsImages { return false }
    // A message for another Agent never joins this Agent's turn.
    let isForeign = card.targetAgent.map { $0 != activeSessionStatus?.publishedAgent } == true
    return !isActiveSessionWorking || (card.steerable && !isForeign && followUps?.steer == true)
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

  public func steerHead(in draft: ChatDraft) async {
    guard draft === activeDraft, liveTurn.working, let first = draft.queue.cards.first, first.steerable else {
      return
    }
    await sendQueued(first, in: draft)
  }

  public func removeQueued(_ card: OrcaQueueCard, in draft: ChatDraft) async {
    guard draft === activeDraft, canChange(card) else { return }
    await perform(.remove(card.id), on: draft)
  }
  public func sendQueued(_ card: OrcaQueueCard, in draft: ChatDraft) async {
    guard draft === activeDraft, canSendNow(card) else { return }
    await perform(.sendNow(card.id), on: draft)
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
    draft.action = action
    defer { draft.action = nil }
    let timeout: TimeInterval = if case .compact = action { 195 } else { 15 }
    func stillHere() -> Bool { epoch == connectionID && selection == selectionID && draft === activeDraft }
    do {
      let reply = try await client.call(method: action.method, params: params, timeoutSeconds: timeout)
      let result = try action.read(reply, operation: operation)
      switch result {
      case .updated:
        draft.editor = nil
      case .removed, .resumed:
        break
      case .compacted:
        // The command result is not token usage. The journal distinguishes skipped from completed.
        break
      case .queued(let card):
        switch card.state {
        case .returned, .withdrawn: throw OrcaChatAction.Failure.rejected
        case .waiting:
          if case .compact = action, stillHere() { draft.queue.acknowledge(card, versionAtSend: version) }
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
      if let commandText, draft.text == commandText { draft.text = "" }
      if case .remove = action { draft.clearHeldWarning() }
      if case .sendNow = action { draft.clearHeldWarning() }
      if case .resume = action { draft.clearHeldWarning() }
    } catch {
      if let refusal = error as? ChatDispatchRefusal {
        draft.actionError = refusal.explanation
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
    if case .clear = action {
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
