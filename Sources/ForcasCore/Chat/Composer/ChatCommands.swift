import Foundation
import OrcaProtocol

enum ChatCommand: String {
  case clear = "/clear"
  case fork = "/fork"
  init?(_ text: String) {
    guard let word = text.split(whereSeparator: \.isWhitespace).first else { return nil }
    self.init(rawValue: word.lowercased())
  }
}

extension ForcasStore {
  func run(_ command: ChatCommand, draft: ChatDraft) async {
    let text = draft.text
    guard draft === activeDraft, let source = activeSessionId, let agent = followUpAgent,
      let client = transport, !isActiveSessionWorking, !draft.pendingResponse, !draft.submitting,
      !waitingForAction, draft.action == nil, allowsChatActions, draft.queue.cards.isEmpty,
      draft.attachments.items.isEmpty, draft.textAttachments.isEmpty,
      text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == command.rawValue
    else {
      draft.actionError = "This command requires an idle chat and no attachments or arguments."
      return
    }
    guard draft.models.epoch == connectionID, let catalog = draft.models.catalog else {
      draft.actionError = "Chat commands unavailable."
      return
    }
    switch command {
    case .clear:
      guard catalog.canClear else {
        draft.actionError = "Clear is unavailable for this chat."
        return
      }
      await perform(.clear, on: draft, commandText: text)
    case .fork:
      guard followUps?.fork == true, catalog.forkSupported, let target = Self.latestForkItem(in: chatItems)
      else {
        draft.actionError = "No forkable response in this chat."
        return
      }
      let selector: String
      if navigation.sidebar == .bots, let bot = selectedBot, bot.hostId == "local" {
        let folder = bot.folderWorkspaceId
        selector = folder.hasPrefix("folder:") ? folder : "folder:" + folder
      } else if let workspace = focusedWorkspace, workspace.id.host == "local" {
        selector = "id:" + workspace.id.worktree
      } else {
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
        let row = OrcaBotChatRow(
          id: id, title: "Fork", lastActivityAt: Date().timeIntervalSince1970 * 1000,
          lastAsked: nil, lastSaid: nil, home: false, closed: false, agent: agent)
        if let bot = selectedBotId, navigation.sidebar == .bots {
          if !activeBotChats.contains(where: { $0.sessionID == id }) { activeBotChats.insert(row, at: 0) }
          outline.install(activeBotChats, botID: bot)
        } else if let key = navigation.worktreeID {
          if !navigation.projectChats.contains(where: { $0.id == id }) {
            navigation.currentTabs.append(.init(chat: row))
          }
          outline.install(navigation.currentTabs, tree: key)
        }
        chatRedirects.send((source, id))
        await selectChat(sessionId: id)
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
