import Foundation
import OrcaProtocol

extension ForcasStore {
  func run(_ command: ChatCommandMenu.Control, draft: ChatDraft) async {
    let text = draft.text
    let argument =
      text.split(maxSplits: 1, whereSeparator: \.isWhitespace).dropFirst().first?
      .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard draft === activeDraft, let source = activeSessionId,
      let client = transport, !expectsReply, !draft.submitting, !waitingForAction,
      draft.action == nil, allowsChatActions, draft.queue.cards.isEmpty,
      draft.attachments.items.isEmpty, draft.textAttachments.isEmpty,
      argument.isEmpty || command == .model || command == .effort
    else {
      draft.actionError = "This command requires an idle chat and no attachments or arguments."
      return
    }
    switch command {
    case .conversation(let name):
      await perform(.conversation(name), on: draft, commandText: text)
    case .interaction(let mode):
      if await setComposerOption("interactionMode", value: mode, for: draft), draft.text == text {
        draft.text = ""
      }
    case .model, .effort:
      if argument.isEmpty {
        draft.text = ""
        draft.modelPickerRequest = UUID()
        return
      }
      let models = shownModels
      let choice: OrcaChatSelection
      func matches(_ value: String) -> Bool { value.caseInsensitiveCompare(argument) == .orderedSame }
      if command == .model,
        let row = models.catalog?.pickerModels(matching: argument).first(where: {
          matches($0.id) || matches($0.label)
        })
      {
        choice = .init(model: row.id)
      } else if command == .effort, let row = models.row,
        let effort = row.efforts.first(where: { matches($0.id) || matches($0.label) })
      {
        choice = .init(model: row.id, effort: effort.id)
      } else {
        draft.actionError = command == .model ? "Unknown model." : "Unknown reasoning effort."
        return
      }
      await choose(choice, for: draft)
      if draft === activeDraft, draft.text == text, shownModels.choice == choice, !shownModels.invalid {
        draft.text = ""
      }
    case .fork:
      guard let agent = followUpAgent, let target = Self.latestForkItem(in: chatItems)
      else {
        draft.actionError = "No forkable response in this chat."
        return
      }
      guard let selector = chatWorkspace?.selector else {
        draft.actionError = "Workspace unavailable."
        return
      }
      let id = UUID().uuidString.lowercased()
      let params = OrcaChatMutation.parameters(
        method: "agentSession.create", session: id, fence: nil,
        operation: CanonicalFingerprint.makeOperationId(),
        fields: [
          "worktree": .string(selector), "agent": .string(agent),
          "forkFrom": ["sessionId": .string(source), "throughItemId": .string(target)]
        ])
      let selection = selectionID
      let epoch = connectionID
      draft.submitting = true
      defer { draft.submitting = false }
      do {
        let reply = try await client.call(method: "agentSession.create", params: params, timeoutSeconds: 30)
        guard reply["ok"] == true, reply["value"]?["sessionId"]?.stringValue == id else {
          throw OrcaRpcError.invalidResponse
        }
        if draft.text == text { draft.text = "" }
        guard selection == selectionID, epoch == connectionID, draft === activeDraft else { return }
        await showSibling(id, title: "Fork", agent: agent)
      } catch { draft.actionError = "Couldn’t confirm the fork. Check Orca." }
    }
  }

  static func latestForkItem(in items: [OrcaChatItem]) -> String? {
    for item in items.reversed() {
      if item.detail.contextClear || item.card?.name == "forkedFrom" { return nil }
      if item.scope.agent == nil, item.detail.role == "assistant", item.card == nil, item.revision >= 0,
        item.fragments.contains(where: {
          if case .assistantMessage(_, false) = $0.kind { return true }
          return false
        })
      {
        return item.id
      }
    }
    return nil
  }

  public func clearGoal(in draft: ChatDraft) async {
    guard draft === activeDraft, let session = activeSessionId, let options = draft.models.catalog?.options,
      options.goal != nil, allowsChatActions, !draft.changingOption
    else { return }
    if !options.hostGoal {
      _ = await sendMessage("/goal clear")
      return
    }
    draft.changingOption = true
    defer { draft.changingOption = false }
    let method = "agentSession.threadGoal"
    let params = OrcaChatMutation.parameters(
      method: method, session: session, fence: currentFence,
      operation: CanonicalFingerprint.makeOperationId(), fields: ["change": ["kind": "clear"]])
    do {
      let result = try await callRPC(method: method, params: params)
      guard result["ok"] == true, result["value"]?["change"] == "clear" else {
        throw OrcaRpcError.invalidResponse
      }
      if activeDraft === draft { await loadModels(for: draft) }
    } catch { draft.actionError = "Couldn’t clear the goal." }
  }
}
