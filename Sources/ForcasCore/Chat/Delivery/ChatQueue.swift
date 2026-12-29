import Foundation
import OrcaProtocol

/// Published cards belong to one draft. There is no process-wide outbox and
/// nothing here re-sends after a reconnect.
public struct ChatQueue: Equatable, Sendable {
  public private(set) var cards: [OrcaQueueCard] = []
  public private(set) var pause: String?
  public private(set) var next: String?
  private var selected: OrcaQueueCard?
  private var useLegacyOrder = true
  var nextCard: OrcaQueueCard? {
    if useLegacyOrder { return cards.first(where: \.steerable) }
    guard let selected, selected.steerable, cards.contains(selected) else { return nil }
    return selected
  }
  private(set) var version: UInt64 = 0
  private var handedOff = Set<String>()
  private var suppressed = Set<String>()
  private(set) var waitingForHandoff = Set<String>()
  var hidden: Set<String> { suppressed.union(waitingForHandoff) }
  private var published: [OrcaQueueCard] = []

  mutating func publish(_ payload: JSONValue, submissions: JSONValue) {
    if let update = OrcaQueuePublication(payload) {
      version &+= 1
      published = update.cards
      pause = update.pause
      next = update.next
      useLegacyOrder = !update.hasNextField
      selected = update.cards.first { $0.id == update.next }
      handedOff.formIntersection(update.cards.map(\.id))
    }
    for row in submissions["submissions"]?.arrayValue ?? [] {
      guard let id = row["clientMessageId"]?.stringValue else { continue }
      let item = "orca:" + id
      if row["handoverRecorded"]?.boolValue == true, row["dispatchState"]?.stringValue == "pending",
        row["handedOverAt"] == nil, row["queuedMessageId"] == nil
      {
        waitingForHandoff.insert(item)
      } else {
        waitingForHandoff.remove(item)
      }
      if row["keptAsQueuedMessageId"]?.stringValue?.isEmpty == false {
        suppressed.insert(item)
      }
      if let queueID = row["queuedMessageId"]?.stringValue {
        switch row["dispatchState"]?.stringValue {
        case "pending", "accepted", "unknown":
          handedOff.insert(queueID)
        case "rejected", "cancelled", "refused", "failed":
          handedOff.remove(queueID)
          suppressed.insert(item)
        default: break
        }
      }
    }
    refresh()
  }

  mutating func acknowledge(_ card: OrcaQueueCard, versionAtSend: UInt64) {
    // A publication that overtook the unary reply wins, even if it was empty.
    guard versionAtSend == version, !handedOff.contains(card.id),
      card.state == .waiting || card.state == .returned
    else { return }
    published.removeAll { $0.id == card.id }
    published.append(card)
    published.sort { ($0.position, $0.id) < ($1.position, $1.id) }
    refresh()
  }

  private mutating func refresh() {
    cards = published.filter { $0.state == .returned || !handedOff.contains($0.id) }
  }
}

/// One resolver for the composer, Return, and callers without an explicit
/// delivery. A disabled default never falls through to a different request.
public struct ChatReplyActions: Equatable, Sendable {
  public let steer: Bool
  public let queue: Bool
  public let primary: OrcaChatDelivery?

  /// - Parameter switching: The message is for another Agent. It can't join this Agent's turn.
  init(
    working: Bool, permissions: OrcaFollowUps?, compacting: Bool, blocked: Bool, switching: Bool = false,
    prefersQueue: Bool = true
  ) {
    steer = working && !blocked && !compacting && !switching && permissions?.steer == true
    queue = working && !blocked && permissions?.queue == true
    if blocked {
      primary = nil
    } else if !working {
      primary = .message
    } else {
      primary = steer && (!queue || !prefersQueue) ? .steer : queue ? .queue : nil
    }
  }
}

extension ForcasStore {
  public func loadFollowUps(for draft: ChatDraft) async {
    guard draft === activeDraft, let client = transport, allowsChatActions, chatReady, !Task.isCancelled
    else { return }
    let binding = selectionID
    let epoch = connectionID
    let agent = chatModelContext.agent
    let flags = try? await modelService.capabilities(client, epoch: epoch)
    guard !Task.isCancelled, selectionID == binding, epoch == connectionID, draft === activeDraft else {
      return
    }
    let inventory: JSONValue?
    if flags?.registeredAgents == true, let agent, !agent.isEmpty {
      inventory = try? await client.call(method: "agentSession.agents", params: [:], timeoutSeconds: 5)
    } else {
      inventory = nil
    }
    guard !Task.isCancelled, selectionID == binding, epoch == connectionID, draft === activeDraft,
      chatModelContext.agent == agent, allowsChatActions
    else { return }
    draft.imageAgents = OrcaFollowUps.imageAgents(inventory)
    draft.followUpAgent = agent
    draft.followUpEpoch = epoch
    draft.followUps = OrcaFollowUps(agent: agent, inventory: inventory, capabilities: flags)
  }

  public var followUpAgent: String? { chatModelContext.agent }

  public var followUps: OrcaFollowUps? {
    let draft = activeDraft
    // Observe the first inventory even before its agent and connection are known.
    let inventory = draft.followUps
    guard draft.followUpEpoch == connectionID, draft.followUpAgent == followUpAgent else { return nil }
    return inventory?.resolving(runtimeOptions?.steering ?? sessionRuntime?.steering)
  }

  func onlyNewerPrompts(_ ids: Set<String>?) -> Bool {
    let pending = presentedRows.map(\.item).filter { $0.isPendingPrompt && ids?.contains($0.id) != false }
    guard !pending.isEmpty, ids == nil || ids == Set(pending.map(\.id)) else { return false }
    return pending.allSatisfy {
      guard case .approval = $0.kind else { return false }
      return $0.detail.subject == .unknown
    }
  }

  public var waitingForAction: Bool {
    if onlyNewerPrompts(liveTurn.prompts) { return false }
    return activeSessionStatus?.status == .attention || liveTurn.prompts?.isEmpty == false
      || presentedRows.contains(where: {
        $0.item.isPendingPrompt && liveTurn.prompts?.contains($0.id) != false
      })
  }

  /// A staged provider can take the next message. A held card keeps its own destination
  /// until the host republishes the queue.
  public var usageLimitNotice: String? {
    guard !isActiveSessionWorking, nextAgent == nil else { return nil }
    let held = activeDraft.queue.cards.contains { $0.limitHeld && $0.state == .waiting }
    let status = activeSessionStatus?.usageLimitContinue
    let cut = chatItems.last { $0.detail.usageLimit != nil || $0.detail.chatSwitch != nil }?.detail.usageLimit
    let matched =
      cut?.turnItemID != nil && cut?.turnItemID == chatItems.last(where: { $0.detail.lifecycle != nil })?.id
    let when = status?.date ?? (held || matched ? cut?.date : nil)
    guard held || (when.map { $0 > Date() } == true) else { return nil }
    let message = held ? "Queue paused at usage limit." : "Usage limit reached."
    guard let when, when > Date() else { return message }
    let time = when.formatted(date: .abbreviated, time: .shortened)
    return message + (status?.scheduled == true ? " Resumes at " : " Resets at ") + time + "."
  }

  public var replyActions: ChatReplyActions {
    ChatReplyActions(
      working: isActiveSessionWorking, permissions: followUps, compacting: compacting || typedCompact != nil,
      blocked: waitingForAction || activeDraft.stopping || activeSessionStatus?.stopping == true
        || activeDraft.queue.pause != nil || readOnlyReason != nil,
      switching: nextAgent != nil, prefersQueue: prefersQueue)
  }

  public func canSubmit(_ delivery: OrcaChatDelivery) -> Bool {
    guard activeSessionId != nil, allowsChatActions, !isLoadingChat, !isSendingMessage,
      !activeDraft.submitting, !activeDraft.changingOption, activeDraft.deliveryWarning == nil,
      activeDraft.action == nil, activeDraft.editor == nil, activeDraft.attachments.ready,
      activeDraft.attachments.items.isEmpty || acceptsImages,
      !activeDraft.stopping, activeSessionStatus?.stopping != true, !waitingForAction,
      activeDraft.queue.pause == nil, chatReady
    else { return false }
    if let compact = typedCompact {
      return activeDraft.textAttachments.isEmpty && activeDraft.attachments.items.isEmpty
        && canCompact(compact, delivery: delivery)
    }
    if delivery == .steer {
      // Steering changes the current input, never a model or an effort setting.
      return liveTurn.working && replyActions.steer
    }
    // A message for another Agent takes nothing from this menu.
    guard
      nextAgent != nil
        || (!activeDraft.models.invalid
          && (activeDraft.models.choice == nil || activeDraft.models.epoch == connectionID))
    else { return false }
    if delivery == .queue { return liveTurn.working && replyActions.queue }
    return canEditModel && !activeDraft.pendingResponse
  }

  func updateQueue(_ payload: JSONValue, submissions: JSONValue) {
    let draft = activeDraft
    var q = draft.queue
    q.publish(payload, submissions: submissions)
    let records = submissions["submissions"]?.arrayValue ?? []
    if let operation = draft.lastOperation, let card = q.cards.first(where: { $0.id == operation }),
      !records.contains(where: { $0["clientMessageId"]?.stringValue == operation }),
      draft.observedOperation != operation || card.state == .returned || card.failed
    {
      let key = "orca:" + operation
      draft.submissions.remove(key)
      if chatItems.contains(where: { $0.id == key && $0.revision == -1 }) {
        chatItems.removeAll { $0.id == key && $0.revision == -1 }
        submissionProblems[key] = nil
      }
      draft.observedOperation = operation
      draft.receiveQueued(card)
    }
    for row in records {
      guard let id = row["queuedMessageId"]?.stringValue, let saved = draft.queuedInputs[id],
        !ChatSubmissions.ambiguous(row)
      else { continue }
      switch row["dispatchState"]?.stringValue {
      case "accepted": draft.queuedInputs[id] = nil
      case "rejected", "refused", "failed", "cancelled":
        // The handoff may fail after the queue has already dropped its card.
        guard !q.cards.contains(where: { $0.id == id }), !draft.recoveredQueue.contains(id) else { continue }
        draft.queuedInputs[id] = nil
        draft.recoveredQueue.insert(id)
        draft.prepend(saved)
        draft.sendError = ChatDispatchRefusal(row, agent: draft.followUpAgent).explanation
      default: break
      }
    }
    for card in q.cards where card.state == .returned {
      if !draft.queue.cards.contains(where: { $0.id == card.id && $0.state == .returned }) {
        draft.recoverQueued(card)
      }
    }
    if q != draft.queue {
      let changed = q.hidden != draft.queue.hidden || q.waitingForHandoff != draft.queue.waitingForHandoff
      draft.queue = q
      if changed { schedulePresentedRowsUpdate() }
    }
  }
}

extension ForcasStore {
  /// Copy only personal messages. The queue remains authoritative and is never resumed or sent here.
  public func copyQueued(_ card: OrcaQueueCard, to draft: ChatDraft) async {
    let selection = selectionID
    let epoch = connectionID
    func current() -> Bool {
      draft === activeDraft && selection == selectionID && connectionID == epoch
        && draft.canRecover(card)
    }
    guard current() else { return }
    do {
      var copy: ChatDraft.Input
      if let saved = draft.queuedInputs[card.id] {
        copy = saved
      } else {
        guard let text = card.editText else { return }
        copy = .init(text: text)
        for block in card.body?["blocks"]?.arrayValue ?? [] where block["type"] == "image-ref" {
          guard let source = chatImageSource, let path = block["path"]?.stringValue,
            copy.images.count < OrcaChatUpload.maxCount
          else { throw OrcaChatImageRead.Failure.denied }
          let image = OrcaChatImage(path: path)
          guard case .stored = try OrcaChatImageRead(image, worktree: source.scope.workspace, root: nil)
          else { throw OrcaChatImageRead.Failure.denied }
          let data = try await source.bytes(for: image)
          guard current() else { return }
          copy.images.append(.init(name: "Image", data: data))
        }
        for ref in card.body?["skills"]?.arrayValue ?? [] {
          let path = ref["path"]?.stringValue
          if let skill = currentCommandRows.first(where: {
            $0.category == .skill && $0.name == ref["name"]?.stringValue && $0.path == path
          }) {
            copy.skills.append(skill)
          }
        }
      }
      guard current(), !copy.empty else { return }
      draft.prepend(copy)
      draft.didRecover(card)
      draft.actionNote = "A copy remains in Orca’s queue."
    } catch {
      if current() { draft.actionError = "Couldn’t copy the attachments. The message is still in Orca." }
    }
  }
}
