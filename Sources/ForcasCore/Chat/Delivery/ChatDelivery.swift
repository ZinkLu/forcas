import Foundation
import OrcaProtocol

extension ForcasStore {
  public func submit(_ draft: ChatDraft) async {
    if openPastChats(from: draft) { return }
    guard let action = replyActions.primary else { return }
    await submit(draft, delivery: action)
  }

  public func submit(_ draft: ChatDraft, delivery: OrcaChatDelivery) async {
    // It only changes what is on screen, so a running turn doesn't hold it back.
    if openPastChats(from: draft) { return }
    guard draft === activeDraft, canSubmit(delivery) else { return }
    if let command = ChatCommand(draft.text) {
      await run(command, draft: draft)
      return
    }
    let content = draft.messageText
    if ChatCompactInput(content) != nil {
      await compact(draft, typed: true, delivery: delivery)
      return
    }
    guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.items.isEmpty
    else { return }
    _ = await deliver(content, clearing: draft, delivery: delivery)
  }

  /// An unanswered dispatch must never lock a composer indefinitely. No retry.
  public func limitPendingDispatch(for draft: ChatDraft) async {
    guard draft === activeDraft, draft.awaitingDispatch, let id = draft.lastOperation else { return }
    let selection = selectionID
    do { try await Task.sleep(for: .seconds(30)) } catch { return }
    guard !Task.isCancelled, selection == selectionID, draft === activeDraft,
      draft.lastOperation == id, !draft.submitting, draft.awaitingDispatch
    else { return }
    draft.releaseDispatch()
    if !draft.pendingOnHost {
      let key = "orca:" + id
      if let echo = draft.submissions.echoes[key] {
        draft.submissions.echo(echo, problem: "Delivery unconfirmed")
        submissionProblems[key] = "Delivery unconfirmed"
      }
    }
  }

  @discardableResult
  public func sendMessage(_ rawText: String) async -> Bool {
    await deliver(rawText, clearing: nil, delivery: .message)
  }

  private func deliver(_ rawText: String, clearing composer: ChatDraft?, delivery: OrcaChatDelivery) async
    -> Bool
  {
    let images = composer?.attachments.items ?? []
    guard ChatCommand(rawText) == nil, ChatCompactInput(rawText) == nil,
      !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty,
      let sessionId = activeSessionId, canSubmit(delivery)
    else { return false }
    let text = rawText
    lastErrorMessage = nil
    guard text.utf8.count <= 256 * 1024 else {
      lastErrorMessage = "Message too long. Split it before sending."
      return false
    }
    guard let client = transport else { return false }
    let selection = selectionID
    let draft = activeDraft
    let epoch = connectionID
    let turnID = liveTurn.turnID
    let turnUser = liveTurn.latestUser
    let fence = currentFence
    let next = nextAgent?.target.agent
    let pick = delivery == .steer ? nil : ownChoice
    let modelRequest = draft.models.request
    let surface = navigation.surface
    isSendingMessage = true
    draft.submitting = true
    let queueVersion = draft.queue.version
    defer {
      draft.submitting = false
      if selection == selectionID { isSendingMessage = false }
    }
    let operation = CanonicalFingerprint.makeOperationId()
    let tempID = "orca:\(operation)"
    var handedOff = false
    do {
      // A choice that is still on its way decides which Agent answers.
      _ = await draft.staging?.value
      // Never guess what the host can parse. A failed read ends here, before anything is sent.
      let capabilities = try await modelService.capabilities(client, epoch: epoch)
      guard selection == selectionID, draft === activeDraft, epoch == connectionID,
        navigation.surface == surface, delivery == .steer || ownChoice == pick,
        nextAgent?.target.agent == next, allowsChatActions, !Task.isCancelled
      else { return false }
      var fields = delivery.fields(text)
      if let pick {
        let context = chatModelContext
        let (key, value) = try await modelService.validatedFields(
          client, epoch: epoch, context: context, choice: pick)
        fields[key] = value
        guard selection == selectionID, draft === activeDraft, epoch == connectionID,
          navigation.surface == surface, ownChoice == pick, allowsChatActions,
          !Task.isCancelled
        else { return false }
      }
      if !images.isEmpty {
        let references = try await prepareImages(
          images, for: draft, client: client, session: sessionId, text: text, delivery: delivery)
        fields["body"] = delivery.fields(text, attachments: references)["body"]
      }
      if pick != nil || delivery != .message || !images.isEmpty {
        // Recheck after discovery. The host may have moved to another turn or runtime fence.
        let snapshot = try await client.call(
          method: "agentSession.history",
          params: ["sessionId": .string(sessionId), "direction": "tail", "limit": 1], timeoutSeconds: 5)
        guard selection == selectionID, epoch == connectionID, draft === activeDraft,
          navigation.surface == surface, allowsChatActions, !waitingForAction, !draft.stopping,
          activeSessionStatus?.stopping != true,
          delivery == .steer || next != nil
            || (ownChoice == pick && draft.models.request == modelRequest && !draft.models.invalid),
          !Task.isCancelled
        else { return false }
        guard let page = snapshot["page"], page["sessionId"]?.stringValue == sessionId,
          page["fence"]?.intValue == fence, currentFence == fence,
          (page["actionablePromptIds"]?.arrayValue ?? []).isEmpty
            || onlyNewerPrompts(Set(page["actionablePromptIds"]?.stringArrayValue ?? []))
        else { throw ChatConfigurationError.changed }
        if delivery == .message {
          guard page["working"]?.boolValue != true, !isActiveSessionWorking else {
            throw ChatConfigurationError.busy
          }
        } else {
          let latest = page["latestTurn"]?["turn"]
          guard liveTurn.working, page["working"]?.boolValue == true,
            liveTurn.turnID == turnID, liveTurn.latestUser == turnUser,
            turnID == nil || latest?["turnId"]?.stringValue == turnID,
            turnUser == nil || latest?["userItemId"]?.stringValue == turnUser,
            page["queuePause"] == nil || page["queuePause"] == .null,
            delivery == .queue
              ? replyActions.queue
              : (replyActions.steer
                && page["activity"]?["text"]?.stringValue != "Compacting the conversation")
          else { throw ChatConfigurationError.changed }
        }
      }
      try Task.checkCancellation()
      guard allowsChatActions, draft === activeDraft, epoch == connectionID, selection == selectionID,
        navigation.surface == .gui, navigation.surface == surface, nextAgent?.target.agent == next
      else { return false }
      if let composer,
        composer.messageText != text || composer.attachments.items != images || !composer.attachments.ready
      {
        return false
      }
      guard images.isEmpty || acceptsImages else { throw OrcaChatUpload.Failure.changed }
      if let composer, !composer.chosenSkills.isEmpty, var body = fields["body"]?.objectValue {
        let refs: [JSONValue] = composer.chosenSkills.compactMap { command in
          guard let path = command.path, text.contains(command.token) else { return nil }
          return ["name": .string(command.name), "path": .string(path)]
        }
        if !refs.isEmpty { body["skills"] = .array(refs) }
        fields["body"] = .object(body)
      }
      OrcaSendTarget.name(
        in: &fields, agent: activeSessionStatus?.publishedAgent, target: nextAgent?.target,
        capabilities: capabilities)
      let params = OrcaChatMutation.parameters(
        method: "agentSession.send", session: sessionId, fence: currentFence,
        operation: operation, fields: fields)
      // Orca journals this same key. The authoritative row replaces the temporary one.
      let nextSeq = (chatItems.last?.sequence ?? 0) + 1
      draft.restoredAfterUncertainty = nil
      if let composer, composer.messageText == text {
        composer.clearText()
        composer.attachments.replace([])
      }
      draft.observedOperation = nil
      draft.dispatchConfirmed = false
      draft.lastOperation = operation
      draft.lastText = text
      draft.lastImages = images
      draft.originalSelection = pick
      draft.pendingResponse = delivery == .message
      if delivery != .steer {
        draft.models.accepted = nil
        draft.models.notice = nil
      }
      if let body = fields["body"],
        let echo = OrcaChatItem.parse([
          "itemId": .string(tempID), "sequence": .int(Int64(nextSeq)), "revision": -1, "body": body,
          "observedAt": .double(Date().timeIntervalSince1970 * 1000)
        ])
      {
        draft.submissions.echo(echo, problem: "Sending…")
        submissionProblems[tempID] = "Sending…"
        chatItems.append(echo)
      }
      handedOff = true
      let reply = try await client.call(method: "agentSession.send", params: params, timeoutSeconds: 15)
      if draft.observedOperation == operation { return draft.dispatchConfirmed }
      if reply["ok"]?.boolValue == false, reply["refusal"] == nil,
        let legacy = reply["error"], let code = legacy["code"]?.stringValue,
        let message = legacy["message"]?.stringValue
      {
        throw OrcaRpcError.rpcError(code: code, message: message)
      }
      if let refusal = OrcaSendRefusal(reply) {
        // The draft comes back with the reason next to the Agent that was picked.
        if next != nil, let reason = OrcaSwitchRefusal(reply) {
          draft.agentMenu.report(.refused(reason), for: next)
        }
        throw refusal
      }
      guard draft.lastOperation == operation,
        let receipt = OrcaSendReceipt(reply, operation: operation, text: text)
      else { throw ChatConfigurationError.ambiguous }
      let current = draft === activeDraft && epoch == connectionID && sessionId == activeSessionId
      switch receipt {
      case .submission(let record):
        draft.submissions.observe(
          ["submissions": .array([record])], items: current ? chatItems : [],
          floor: draft.history.floor?.sequence)
        if current {
          submissionProblems = draft.submissions.problems
          updatePresentedRows()
          if record["queuedMessageId"] != nil {
            chatItems.removeAll { $0.id == tempID && $0.revision == -1 }
          }
          updateQueue(.null, submissions: ["submissions": .array([record])])
          chatItems = draft.submissions.includingEchoes(chatItems)
        }
        try draft.recordAdmission(record)
        if draft.awaitingDispatch {
          if !current { draft.releaseDispatch() }
        } else {
          draft.confirmed()
          if current { submissionProblems[tempID] = nil }
          draft.lastOperation = nil
        }
      case .queued(let card):
        // A matching journal hand-off can overtake an older queue receipt.
        if draft.pendingOnHost { return false }
        draft.pendingResponse = false
        draft.submissions.remove(tempID)
        if current {
          submissionProblems[tempID] = nil
          chatItems.removeAll { $0.id == tempID && $0.revision == -1 }
        }
        switch card.state {
        case .waiting, .returned:
          if current { draft.queue.acknowledge(card, versionAtSend: queueVersion) }
          // Without a turn to wait for, the host holds it for something the old Agent still runs.
          if next != nil, delivery == .message { draft.agentMenu.waitsForTask = true }
          if card.state == .returned {
            draft.deliveryWarning = "Message held in Orca’s queue."
            draft.lastOperation = nil
            return false
          }
          draft.confirmed()
        case .withdrawn:
          throw ChatDispatchRefusal(["rejection": ["kind": "cancelled"]])
        case .dispatched:
          draft.awaitingDispatch = true
          if !current { draft.releaseDispatch() }
        }
      }
      if selection == selectionID, wsClient == nil {
        await reloadActiveChatHistory(sessionId: sessionId)
      }
      return draft.dispatchConfirmed
    } catch {
      if handedOff && draft.observedOperation == operation { return draft.dispatchConfirmed }
      if handedOff && draft.pendingOnHost {
        if draft !== activeDraft || epoch != connectionID { draft.releaseDispatch() }
        return false
      }
      if handedOff {
        draft.pendingResponse = false
        draft.awaitingDispatch = false
        if isDefinitiveRefusal(error) {
          if composer != nil && (error as? ChatDispatchRefusal)?.keptInQueue != true { draft.recoverDraft() }
          draft.lastOperation = nil
        } else {
          draft.uncertain()
        }
      }
      guard selection == selectionID else { return false }
      if handedOff, let echo = draft.submissions.echoes[tempID] {
        if (error as? ChatDispatchRefusal)?.keptInQueue == true {
          draft.submissions.remove(tempID)
          chatItems.removeAll { $0.id == tempID && $0.revision == -1 }
        } else {
          draft.submissions.echo(
            echo, problem: isDefinitiveRefusal(error) ? "Not sent" : "Delivery unconfirmed")
        }
        submissionProblems = draft.submissions.problems
      }
      if let failure = error as? OrcaChatUpload.Failure {
        lastErrorMessage = failure.localizedDescription
      } else if !handedOff && pick != nil {
        draft.models.error = ChatConfigurationError.display(error)
      } else {
        lastErrorMessage = draft.deliveryWarning ?? error.localizedDescription
      }
      return false
    }
  }

  func isDefinitiveRefusal(_ error: any Error) -> Bool {
    if error is ChatDispatchRefusal { return true }
    if let refusal = error as? OrcaSendRefusal { return !refusal.uncertain }
    if case OrcaRpcError.rpcError(let code, _, _) = error {
      return [
        "method_not_found", "method_not_supported", "invalid_argument", "unauthorized"
      ].contains(code)
    }
    return false
  }
}
