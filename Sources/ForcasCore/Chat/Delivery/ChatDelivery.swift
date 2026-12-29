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
    draft.dismissActionNotice()
    draft.sendError = nil
    switch commandMenu.action(for: draft.text, skills: draft.chosenSkills) {
    case .control(let command):
      await run(command, draft: draft)
    case .compact:
      await compact(draft, typed: true, delivery: delivery)
    case .unavailable(let reason):
      draft.actionError = reason
    case .message(let message):
      if message != draft.text && (!draft.textAttachments.isEmpty || !draft.attachments.items.isEmpty) {
        draft.actionError = "This command takes no attachments."
        return
      }
      _ = await deliver(draft.messageText, clearing: draft, delivery: delivery)
    }
  }

  /// A dispatch that nobody answers must not show “waiting” forever. The message stays with Orca. No retry.
  public func limitPendingDispatch(for draft: ChatDraft) async {
    let selection = selectionID
    while selection == selectionID, draft === activeDraft, draft.awaitingDispatch,
      let id = draft.lastOperation
    {
      do { try await Task.sleep(for: .seconds(30)) } catch { return }
      guard !Task.isCancelled, selection == selectionID, draft === activeDraft else { return }
      // Another message can go out meanwhile. It gets its own time.
      guard draft.lastOperation == id, !draft.submitting else { continue }
      guard draft.awaitingDispatch else { return }
      draft.releaseDispatch()
      if !draft.pendingOnHost {
        let key = "orca:" + id
        if let echo = draft.submissions.echoes[key] {
          draft.submissions.echo(echo, problem: "Delivery unconfirmed")
          submissionProblems[key] = "Delivery unconfirmed"
        }
      }
      return
    }
  }

  @discardableResult
  public func sendMessage(_ rawText: String) async -> Bool {
    await deliver(rawText, clearing: nil, delivery: .message)
  }

  private func deliver(_ rawText: String, clearing composer: ChatDraft?, delivery: OrcaChatDelivery) async
    -> Bool
  {
    let input = composer?.input ?? ChatDraft.Input(text: rawText)
    let images = input.images
    guard case .message(let text) = commandMenu.action(for: rawText, skills: composer?.chosenSkills ?? []),
      !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty,
      let sessionId = activeSessionId, canSubmit(delivery)
    else { return false }
    lastErrorMessage = nil
    guard text.utf8.count <= 256 * 1024 else {
      activeDraft.sendError = "Message too long. Split it before sending."
      return false
    }
    guard images.count <= OrcaChatUpload.maxCount,
      images.reduce(0, { $0 + $1.data.count }) <= OrcaChatUpload.maxBytes, input.skills.count <= 16
    else {
      activeDraft.sendError = "Too many attachments or skills. Split this message."
      return false
    }
    guard let client = transport else { return false }
    let selection = selectionID
    let draft = activeDraft
    let epoch = connectionID
    let fence = currentFence
    let context = chatModelContext
    let target = nextAgent?.target
    let next = target?.agent
    let pick = delivery == .steer ? nil : ownChoice
    let modelRequest = draft.models.request
    let surface = navigation.surface
    // Capture the recipient at submit time. Discovery, staging and uploads can all suspend.
    var sameRecipient: Bool {
      selection == selectionID && epoch == connectionID && draft === activeDraft
        && navigation.surface == surface && allowsChatActions && !isStoppingTurn && !waitingForAction
        && chatModelContext == context && nextAgent?.target == target
        && (delivery == .steer || ownChoice == pick) && (pick == nil || draft.models.agent == context.agent)
    }
    func checkRecipient() throws {
      try Task.checkCancellation()
      guard sameRecipient else { throw ChatConfigurationError.changed }
    }
    isSendingMessage = true
    draft.submitting = true
    let queueVersion = draft.queue.version
    defer {
      draft.submitting = false
      if selection == selectionID { isSendingMessage = false }
    }
    var operation = CanonicalFingerprint.makeOperationId()
    var tempID: String { "orca:\(operation)" }
    var repeats = false
    var handedOff = false
    var canCloseLostSend = false
    do {
      // A choice that is still on its way decides which Agent answers.
      _ = await draft.staging?.value
      // Never guess what the host can parse. A failed read ends here, before anything is sent.
      let capabilities = try await modelService.capabilities(client, epoch: epoch)
      try checkRecipient()
      canCloseLostSend = capabilities.closeLostSend
      var fields = delivery.fields(text)
      if let pick {
        let (key, value) = try await modelService.validatedFields(
          client, epoch: epoch, context: context, choice: pick)
        fields[key] = value
        try checkRecipient()
      }
      if !images.isEmpty {
        let references = try await prepareImages(
          images, for: draft, client: client, session: sessionId, text: text, delivery: delivery)
        fields["body"] = delivery.fields(text, attachments: references)["body"]
      }
      if pick != nil || delivery != .message || !images.isEmpty {
        // Recheck after discovery. What was picked or attached for a new turn needs an idle chat on the same
        // runtime fence. Orca itself decides what a steer or a queued message means once the turn is over,
        // but an Agent that compacts turns a steer down.
        var page: JSONValue?
        switch delivery {
        case .message: page = try await newestPage(of: sessionId, on: client)
        case .steer: page = try? await newestPage(of: sessionId, on: client)
        case .queue: break
        }
        try checkRecipient()
        if let page {
          guard context.matches(page),
            (page["actionablePromptIds"]?.arrayValue ?? []).isEmpty
              || onlyNewerPrompts(Set(page["actionablePromptIds"]?.stringArrayValue ?? []))
          else { throw ChatConfigurationError.changed }
        }
        if delivery == .message {
          guard let page, page["sessionId"]?.stringValue == sessionId,
            page["fence"]?.intValue == fence
          else { throw ChatConfigurationError.changed }
          guard page["working"]?.boolValue != true, !isActiveSessionWorking else {
            throw ChatConfigurationError.busy
          }
        } else if delivery == .steer {
          if compacting || page?["activity"]?["text"]?.stringValue == "Compacting the conversation" {
            throw ChatConfigurationError.compacting
          }
        }
        // Another catalog read can finish while validation is in flight. The recipient, fence and
        // actual choice still have to match, but a new read ID alone doesn't invalidate a send.
        if pick != nil && draft.models.invalid {
          if draft.models.loading { throw ChatConfigurationError.loading }
          return false  // The current model menu already offers Reload and Use Default.
        }
      }
      if delivery == .steer {
        guard followUps?.steer == true, !compacting, draft.queue.pause == nil
        else { return false }
      }
      guard surface == .gui else { return false }
      if let composer,
        composer.input != input || !composer.attachments.ready
      {
        return false
      }
      guard images.isEmpty || acceptsImages else { throw OrcaChatUpload.Failure.changed }
      if let composer, !composer.chosenSkills.isEmpty, var body = fields["body"]?.objectValue {
        let commands = currentCommandRows
        let refs: [JSONValue] = composer.chosenSkills.compactMap { command in
          guard !command.isMCP, let path = command.path, text.contains(command.token),
            commands.contains(where: { $0.id == command.id })
          else { return nil }
          return ["name": .string(command.name), "path": .string(path)]
        }
        if !refs.isEmpty { body["skills"] = .array(refs) }
        fields["body"] = .object(body)
      }
      OrcaSendTarget.name(
        in: &fields, agent: activeSessionStatus?.publishedAgent, target: target,
        capabilities: capabilities)
      // Older hosts give no word on what they do with an ID they have seen before.
      if capabilities.answersRepeats, let earlier = draft.operation(repeating: fields) {
        operation = earlier
        repeats = true
      }
      let params = OrcaChatMutation.parameters(
        method: "agentSession.send", session: sessionId, fence: fence,
        operation: operation, fields: fields)
      // Orca journals this same key. The authoritative row replaces the temporary one.
      let nextSeq = (chatItems.last?.sequence ?? 0) + 1
      if let composer, composer.messageText == rawText {
        composer.clearText()
        composer.attachments.replace([])
      }
      draft.begin(operation, fields: fields, input: input, pick: pick)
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
        if repeats { chatItems.removeAll { $0.id == tempID && $0.revision == -1 } }
        chatItems.append(echo)
      }
      draft.localSendID = UUID()
      handedOff = true
      let reply = try await client.call(method: "agentSession.send", params: params, timeoutSeconds: 15)
      if draft.observedOperation == operation { return draft.dispatchConfirmed }
      if reply["ok"]?.boolValue == false, reply["refusal"] == nil,
        let legacy = reply["error"], let code = legacy["code"]?.stringValue,
        let message = legacy["message"]?.stringValue
      {
        throw OrcaRpcError.rpcError(code: code, message: message)
      }
      if let refusal = OrcaSendRefusal(reply, agent: next ?? chatModelContext.agent) {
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
        if draft.pendingOnHost {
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
          draft.receiveQueued(card)
          if card.state == .returned || card.failed { return false }
        case .withdrawn:
          throw ChatDispatchRefusal(["rejection": ["kind": "cancelled"]])
        case .dispatched:
          draft.hold(starting: true)
          if !current { draft.releaseDispatch() }
        }
      }
      if selection == selectionID, wsClient == nil {
        await reloadActiveChatHistory(sessionId: sessionId)
      }
      return draft.dispatchConfirmed
    } catch {
      let isRefused = isDefinitiveRefusal(error, repeats: repeats)
      var check: SendCheck?
      if handedOff, !isRefused, draft.observedOperation != operation, !draft.pendingOnHost {
        // The answer got lost, or it proves nothing. Orca knows whether it has the message.
        check = epoch == connectionID ? await checkSend(operation, in: sessionId) : nil
        // The journal may have shown the message meanwhile.
        if check == .recorded, epoch == connectionID, draft.observedOperation != operation,
          !draft.pendingOnHost
        {
          keepRecorded(operation, of: draft)
        }
      }
      if handedOff && draft.observedOperation == operation { return draft.dispatchConfirmed }
      if handedOff && draft.pendingOnHost {
        if draft !== activeDraft || epoch != connectionID { draft.releaseDispatch() }
        return false
      }
      if handedOff {
        draft.pendingResponse = false
        draft.awaitingDispatch = false
        if check == .neverAdmitted {
          draft.neverAdmitted()
        } else if isRefused {
          draft.recoverDraft()
          draft.lastOperation = nil
        } else {
          draft.uncertain(requiresProof: canCloseLostSend)
          if check == nil || canCloseLostSend {
            draft.unasked = operation
            draft.inconclusiveEpoch = check == nil ? nil : epoch
          }
          // The host knows a repeated ID and still can’t say how it ended. Asking once more changes nothing.
          if (error as? OrcaSendRefusal)?.idIsSpent == true || (repeats && error is ChatConfigurationError) {
            draft.spendOperation()
          }
        }
        draft.submissions.remove(tempID)
        if draft === activeDraft {
          chatItems.removeAll { $0.id == tempID && $0.revision == -1 }
          submissionProblems = draft.submissions.problems
        }
      }
      if check == .neverAdmitted { return false }
      if !handedOff {
        guard selection == selectionID else { return false }
        guard !Task.isCancelled, epoch == connectionID, draft === activeDraft, allowsChatActions else {
          return false
        }
        let issue = error as? ChatConfigurationError
        if !sameRecipient || issue == .changed || issue == .unverified || issue == .superseded {
          draft.sendError = ChatConfigurationError.changed.localizedDescription
          return false
        }
        if issue == .busy {
          draft.sendError = error.localizedDescription
          return false
        }
      }
      let neverLeft = (error as? OrcaRpcError)?.neverLeft == true
      if let failure = error as? OrcaChatUpload.Failure {
        draft.sendError = failure.localizedDescription
      } else if !handedOff && pick != nil && !neverLeft {
        if error as? ChatConfigurationError == .stale, draft.models.request == modelRequest {
          draft.models.error = ChatConfigurationError.display(error)
        } else {
          draft.sendError = ChatConfigurationError.display(error)
        }
      } else if draft.deliveryWarning == nil {
        // A warning is taken back once Orca turns out to have the message. A copy of it here would stay.
        draft.sendError = neverLeft ? "Not sent. This host isn’t connected." : error.localizedDescription
      }
      return false
    }
  }

  /// The newest page with a single row. What the chat is doing right now stands beside the rows.
  private func newestPage(
    of session: String, on client: any OrcaUnaryRpcTransport
  ) async throws -> JSONValue? {
    try await client.call(
      method: "agentSession.history",
      params: ["sessionId": .string(session), "direction": "tail", "limit": 1], timeoutSeconds: 5)["page"]
  }

  private enum SendCheck { case recorded, neverAdmitted, unknown }

  /// A plain negative can also mean an unreadable journal. Only closing an absent ID
  /// proves the original send cannot arrive later. Nil defers the check until reconnect.
  private func checkSend(_ operation: String, in session: String) async -> SendCheck? {
    guard let client = transport else { return nil }
    let epoch = connectionID
    do {
      let capabilities = try await modelService.capabilities(client, epoch: epoch)
      guard epoch == connectionID else { return nil }
      guard capabilities.sendRecorded || capabilities.closeLostSend else { return .unknown }
      var params: [String: JSONValue] = ["sessionId": .string(session), "clientMessageId": .string(operation)]
      if capabilities.closeLostSend { params["closeIfAbsent"] = true }
      let reply = try await client.call(
        method: "agentSession.sendRecorded", params: params, timeoutSeconds: 10)
      guard epoch == connectionID else { return nil }
      if reply["recorded"] == true { return .recorded }
      if capabilities.closeLostSend, reply["recorded"] == false, reply["neverAdmitted"] == true {
        return .neverAdmitted
      }
      return .unknown
    } catch {
      return (error as? OrcaRpcError)?.code == nil ? nil : .unknown
    }
  }

  private func keepRecorded(_ operation: String, of draft: ChatDraft) {
    draft.hold(starting: false)
    let key = "orca:" + operation
    if let echo = draft.submissions.echoes[key] { draft.submissions.echo(echo, problem: nil) }
    if draft === activeDraft { submissionProblems = draft.submissions.problems }
  }

  /// A lost connection took both the answer and the chance to ask for it. The chat is back now. If its page
  /// doesn’t show the message, ask once.
  func settleLostAnswer(in session: String) {
    let draft = activeDraft
    guard let operation = draft.unasked, draft.lastOperation == operation, !draft.submitting,
      draft.inconclusiveEpoch != connectionID
    else { return }
    draft.unasked = nil
    let epoch = connectionID
    Task { [weak self] in
      guard let self else { return }
      let answer = self.connectionID == epoch ? await self.checkSend(operation, in: session) : nil
      guard draft.lastOperation == operation, draft.observedOperation != operation,
        !draft.pendingOnHost, !draft.submitting
      else { return }
      if answer == .recorded {
        self.keepRecorded(operation, of: draft)
      } else if answer == .neverAdmitted {
        draft.neverAdmitted()
      } else {
        draft.inconclusiveEpoch = epoch
        draft.unasked = operation
      }
    }
  }

  /// Whether an error proves that Orca doesn’t have the message.
  /// - Parameter repeats: The same ID went out before, and its answer was lost. Then only an answer about
  ///   this ID settles both tries.
  func isDefinitiveRefusal(_ error: any Error, repeats: Bool = false) -> Bool {
    if error is ChatDispatchRefusal { return true }
    if let refusal = error as? OrcaSendRefusal {
      return repeats ? refusal.settlesEarlierTries : !refusal.uncertain
    }
    guard !repeats, let error = error as? OrcaRpcError else { return false }
    // The host turns these codes away before it runs anything. Any other error may follow the write.
    return error.neverLeft
      || ["method_not_found", "method_not_supported", "invalid_argument", "unauthorized"].contains(error.code)
  }
}
