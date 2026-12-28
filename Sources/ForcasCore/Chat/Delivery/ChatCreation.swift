import Foundation
import Observation
import OrcaProtocol

/// A separate, explicit creation flow. Until Create is pressed the old chat stays mounted
/// in the store and its draft, model selection and reading position are untouched.
@MainActor
@Observable
public final class ChatCreation {
  /// A new conversation can be prepared without sending or editing the current one.
  /// Keep the text separate even when Orca later returns an existing empty Bot chat.
  public var firstMessage = "" {
    didSet { if firstMessage != oldValue && supported { error = nil } }
  }
  public private(set) var attachments = ChatAttachments()
  public internal(set) var acceptsImages = false
  func restore(_ seed: ChatDraftCache.Seed?) {
    if let seed {
      firstMessage = seed.text
      attachments = seed.images
      agent = seed.agent
      models.choice = seed.choice
    }
    attachments.onChange = { [weak self] in
      if self?.supported == true { self?.error = nil }
    }
  }
  var hasDraft: Bool { !firstMessage.isEmpty || attachments.pending }
  public internal(set) var agents: [String] = []
  public internal(set) var agent: String?
  public internal(set) var models = ChatModelMenu()
  public internal(set) var supported = false
  public internal(set) var busy = false
  public internal(set) var error: String?
  public var isBot: Bool { botID != nil }
  public var ready: Bool {
    supported && !busy && !models.loading && !models.invalid && agent != nil
      && attachments.ready && (attachments.items.isEmpty || acceptsImages)
  }
  struct Destination: Hashable {
    let bot: String?
    let tree: String?
  }
  var destination: Destination { .init(bot: botID, tree: worktree) }

  let botID: String?
  let worktree: String?
  let epoch: UUID
  let selection: UUID
  let preferred: String?
  var useCreateOptions = false
  var useAgentArgument = false
  private(set) var listing = false

  func setListing(_ active: Bool) {
    listing = active
    if active {
      supported = false
      agents = []
      error = nil
      models.request = UUID()
      models.loading = false
    }
  }

  init(bot: String?, worktree: String?, epoch: UUID, selection: UUID, preferred: String?) {
    botID = bot
    self.worktree = worktree
    self.epoch = epoch
    self.selection = selection
    self.preferred = preferred
  }
}

extension ForcasStore {
  public var canStartChat: Bool {
    guard allowsWorkspaceActions else { return false }
    if navigation.sidebar == .bots { return selectedBot != nil }
    return navigation.worktree != nil && navigation.routeIssue == nil
  }

  public func beginChatCreation() {
    guard canStartChat, creation == nil else { return }
    let bot = navigation.sidebar == .bots ? selectedBot : nil
    let worktree = focusedWorkspace.flatMap { $0.id.host == "local" ? "id:" + $0.id.worktree : nil }
    terminal.unbind()
    let form = ChatCreation(
      bot: bot?.id, worktree: worktree, epoch: connectionID, selection: selectionID,
      preferred: chatModelContext.agent ?? bot?.agent)
    form.restore(drafts.uncreated[form.destination])
    creation = form
  }

  public func cancelCreation() {
    if creation?.busy != true { creation = nil }
  }

  private func valid(_ form: ChatCreation) -> Bool {
    canStartChat && creation === form && form.epoch == connectionID && form.selection == selectionID
      && connectionStatus.isConnected && !Task.isCancelled
  }

  public func loadAgents(for form: ChatCreation) async {
    guard valid(form), let client = transport, !form.busy, !form.listing else { return }
    form.setListing(true)
    defer { form.setListing(false) }
    let roster: JSONValue
    do {
      // The host's availability snapshot may itself need up to ten seconds.
      roster = try await client.call(method: "bots.agentChoices", timeoutSeconds: 14)
    } catch {
      guard valid(form) else { return }
      form.error =
        ChatConfigurationError.denied(error)
        ? "Orca denied access to chat agents." : "Couldn’t load chat agents."
      return
    }
    guard valid(form) else { return }
    let available = roster["newChatAgents"]?.arrayValue?.compactMap { $0["agent"]?.stringValue }
    let agents = available ?? roster["agents"]?.stringArrayValue ?? []
    let unavailable = roster["unavailable"]?.objectValue ?? [:]
    form.useAgentArgument = available != nil
    let preferred = form.agent ?? form.preferred ?? roster["defaultAgent"]?.stringValue
    var seen = Set<String>()
    // An existing chat may have used an agent that has since been removed.
    // Legacy bot runtimes can only launch the agent configured on this bot.
    form.agents = agents.filter { id in
      !id.isEmpty && unavailable[id] == nil && seen.insert(id).inserted
        && (!form.isBot || available != nil || id == selectedBot?.agent)
    }
    guard let agent = preferred.flatMap({ form.agents.contains($0) ? $0 : nil }) ?? form.agents.first else {
      form.error = "No chat agents available."
      return
    }
    if let previous = form.agent, previous != agent, form.models.choice != nil {
      form.error = "The previous agent is unavailable. Choose an agent."
      return
    }
    await selectAgent(agent, for: form)
  }

  public func selectAgent(_ agent: String, for form: ChatCreation, refresh: Bool = false) async {
    guard valid(form), let client = transport, form.agents.contains(agent), !form.busy else { return }
    if form.agent != agent { form.models = ChatModelMenu() }
    form.agent = agent
    form.acceptsImages = false
    form.supported = false
    form.error = nil
    let ticket = form.models.begin(connectionID)
    defer { if form.models.request == ticket { form.models.loading = false } }
    do {
      if !form.isBot {
        guard let tree = form.worktree else { throw ChatConfigurationError.unsupported }
        let support = try await client.call(
          method: "agentSession.createSupport",
          params: ["agent": .string(agent), "worktree": .string(tree)], timeoutSeconds: 7)
        guard valid(form), form.models.request == ticket else { return }
        guard support["supported"]?.boolValue == true else { throw ChatConfigurationError.unsupported }
      }
      form.supported = true
      let (models, flags) = try await modelService.read(
        client, epoch: form.epoch, context: .init(session: nil, agent: agent, worktree: form.worktree),
        model: form.models.choice?.model, refresh: refresh)
      guard valid(form), form.models.request == ticket else { return }
      if flags.attachments && flags.registeredAgents {
        let agents = try? await client.call(method: "agentSession.agents", params: [:], timeoutSeconds: 5)
        guard valid(form), form.models.request == ticket else { return }
        form.acceptsImages = OrcaFollowUps(agent: agent, inventory: agents, capabilities: flags).images
      }
      form.useCreateOptions = !form.isBot && flags.canCreateWithModel
      form.models.install(models, writable: form.useCreateOptions || flags.sendField != nil)
      if !form.models.canChoose && !models.models.isEmpty {
        form.models.error = "Orca only supports the default model here."
      }
    } catch {
      guard valid(form), form.models.request == ticket else { return }
      if form.supported {
        form.models.error = ChatConfigurationError.display(error)
      } else {
        form.error = ChatConfigurationError.display(error)
      }
    }
  }

  public func choose(_ choice: OrcaChatSelection?, for form: ChatCreation) async {
    guard valid(form), !form.busy, let agent = form.agent else { return }
    form.models.choose(choice)
    if choice != nil, form.models.row?.effortsKnown == false { await selectAgent(agent, for: form) }
  }

  public func createChat(_ form: ChatCreation) async {
    guard valid(form), form.ready, let client = transport, let agent = form.agent else { return }
    form.busy = true
    form.error = nil
    defer { form.busy = false }
    let pick = form.models.choice
    var replace = false
    var creationRequested = false
    do {
      if let pick {
        let (current, flags) = try await modelService.read(
          client, epoch: form.epoch, context: .init(session: nil, agent: agent, worktree: form.worktree),
          model: pick.model)
        guard valid(form), form.models.choice == pick else { return }
        guard current.accepts(pick) else { throw ChatConfigurationError.stale }
        replace = flags.canReplaceOnCreate
        guard form.useCreateOptions || flags.sendField != nil else { throw ChatConfigurationError.readOnly }
      }
      let session: String
      let reused: Bool
      if let bot = form.botID {
        guard selectedBot?.id == bot, navigation.sidebar == .bots else { return }
        var fields: [String: JSONValue] = ["botId": .string(bot)]
        if form.useAgentArgument { fields["agent"] = .string(agent) }
        creationRequested = true
        let response = try await callRPC(method: "bots.session.start", params: fields)
        guard valid(form) else { return }
        guard let id = response["sessionId"]?.stringValue, !id.isEmpty else {
          throw OrcaRpcError.invalidResponse
        }
        session = id
        reused = activeBotChats.contains { $0.sessionID == id } || activeSessionId == id
      } else {
        guard let tree = form.worktree, canStartChat, let shown = navigation.worktree,
          "id:" + shown.id.worktree == tree
        else { return }
        let id = UUID().uuidString.lowercased()
        var fields: [String: JSONValue] = ["worktree": .string(tree), "agent": .string(agent)]
        if let pick, form.useCreateOptions {
          fields["options"] = .object(pick.options)
          if replace { fields["optionsMode"] = "replace-model-selection" }
        }
        let params = OrcaChatMutation.parameters(
          method: "agentSession.create", session: id, fence: nil,
          operation: CanonicalFingerprint.makeOperationId(), fields: fields)
        creationRequested = true
        let response = try await client.call(
          method: "agentSession.create", params: params, timeoutSeconds: 30)
        guard valid(form) else { return }
        guard response["ok"]?.boolValue == true, response["value"]?["sessionId"]?.stringValue == id else {
          throw OrcaRpcError.refused(response)
        }
        reused = false
        session = id
      }

      let row = OrcaBotChatRow(
        id: session, title: "\(agent.capitalized) Chat", lastActivityAt: Date().timeIntervalSince1970 * 1000,
        lastAsked: nil, lastSaid: nil, home: false, closed: false, agent: agent)
      if form.isBot {
        if !reused { activeBotChats.insert(row, at: 0) }
        if let id = selectedBotId {
          outline.install(activeBotChats, botID: id)
          outline.reveal(.bot(id))
        }
      } else if let tree = navigation.worktreeID {
        navigation.currentTabs.append(.init(chat: row))
        outline.install(navigation.currentTabs, tree: tree)
        outline.reveal(.worktree(tree))
      }
      creation = nil
      if session != activeSessionId { await selectChat(sessionId: session) }
      guard form.epoch == connectionID, activeSessionId == session,
        creation == nil, !Task.isCancelled, !workspaceSuspended
      else { return }
      guard pick != nil || form.hasDraft else { return }
      if !activeDraft.text.isEmpty || !activeDraft.textAttachments.isEmpty || activeDraft.attachments.pending
        || activeDraft.models.choice != nil
        || activeDraft.submitting
        || activeDraft.pendingResponse
        || activeDraft.deliveryWarning != nil
        || (reused && (!chatItems.isEmpty || !chatReady || isActiveSessionWorking))
      {
        lastErrorMessage =
          !form.hasDraft
          ? ChatConfigurationError.reused.localizedDescription
          : "Existing chat preserved. Your draft is still in New Chat."
        return
      }
      // Only transfer the draft after confirming the returned session. Never
      // dispatch from Create, and never replace edits made while history loaded.
      if form.hasDraft, let seed = drafts.uncreated[form.destination], seed.text == form.firstMessage,
        seed.images === form.attachments
      {
        activeDraft.text = form.firstMessage
        activeDraft.attachments.replace(form.attachments.items)
        drafts.uncreated[form.destination] = nil
      }
      guard let pick else { return }
      if !form.hasDraft { drafts.uncreated[form.destination] = nil }
      // A Bot may reuse an empty page and has no creation options. Attach the pick only
      // to its first real send. A project creation is checked against saved options.
      if !form.useCreateOptions {
        activeDraft.models.choice = pick
        await loadModels(for: activeDraft)
      } else {
        let draft = activeDraft
        await loadModels(for: draft)
        guard draft === activeDraft, connectionID == form.epoch else { return }
        if draft.models.catalog?.currentModel != pick.model
          || (pick.effort != nil && draft.models.catalog?.currentEffort != pick.effort)
        {
          draft.models.choice = pick
          draft.models.error = "Orca didn’t confirm this configuration. Refresh or choose again."
        }
      }
    } catch {
      guard valid(form) else { return }
      if creationRequested {
        // Only a lost answer may hide a chat that exists.
        let refusal = (error as? OrcaRpcError).flatMap { AgentLaunchClient.isUnknown($0) ? nil : $0 }
        form.error =
          refusal.map { $0.hostMessage ?? "Orca didn’t start the chat." }
          ?? "Couldn’t confirm creation. Refresh the sidebar before retrying."
      } else {
        form.error = ChatConfigurationError.display(error)
      }
    }
  }
}
