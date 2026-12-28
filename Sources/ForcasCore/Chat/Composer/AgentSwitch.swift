import Foundation
import OrcaProtocol

/// The Agent part of the composer: who else could answer, and what the next Agent runs.
public struct AgentMenu: Equatable, Sendable {
  /// What someone chose on this Mac, until the host publishes the same. Older hosts never do.
  struct Choice: Equatable, Sendable {
    /// Nil goes back to the chat's own Agent.
    let pick: OrcaStagedPick?
    /// The chat's Agent at that time. The choice is used up once the chat moved.
    let from: String
  }

  /// Main Chat decides for the whole Bot, so its switch waits for a yes.
  public struct Question: Equatable, Sendable {
    public let agent: String
    public let title: String
    public let detail: String

    init(bot: String, agent: String) {
      let name = OrcaAgentName.label(agent)
      self.agent = agent
      title = "Switch \(bot) to \(name)?"
      detail = "Main Chat, new chats and automations will use \(name)."
    }
  }

  public internal(set) var question: Question?
  /// Why the last choice did not hold. The chat stays with the Agent that is shown.
  public internal(set) var problem: String?
  /// What the next Agent runs. The chat's own models stay in `ChatDraft.models`.
  public internal(set) var models = ChatModelMenu()
  var choice: Choice?
  /// The Agent that `models` is about.
  var modelsAgent: String?
  /// Agents the host would not move this chat to.
  var refused = Set<String>()
  /// The host turned switching off, for every Agent.
  var isOff = false
  /// The host kept a message for the next Agent although no turn runs.
  var waitsForTask = false
}

/// The Agents of one connection's host. Asking can take ten seconds, so the last answer shows meanwhile.
struct HostAgents {
  let epoch: UUID
  let value: OrcaAgentChoices
}

extension ForcasStore {
  /// The Agent the next message goes to, when it is not the chat's own. Every send names what this says.
  public var nextAgent: OrcaStagedPick? {
    guard drawsAgentMenu, let current = activeSessionStatus?.publishedAgent else { return nil }
    let choice = activeDraft.agentMenu.choice
    let pick = choice?.from == current ? choice?.pick : activeSessionStatus?.stagedPick
    return pick?.target.agent == current ? nil : pick
  }

  /// The model and effort that go with the chat's own Agent. They mean nothing to another one.
  var ownChoice: OrcaChatSelection? { nextAgent == nil ? activeDraft.models.choice : nil }

  /// The menu's model and effort sections.
  public var shownModels: ChatModelMenu {
    nextAgent == nil ? activeDraft.models : activeDraft.agentMenu.models
  }

  /// Another Agent can be picked during a turn too. The message waits for its end.
  public var canSwitchAgent: Bool {
    drawsAgentMenu && activeSessionId != nil && allowsChatActions && chatReady && !activeDraft.submitting
      && activeSessionStatus?.publishedAgent != nil && hostSwitchesAgents
  }

  private var hostSwitchesAgents: Bool {
    connection.capabilities?.has(.switchProvider) == true && !activeDraft.agentMenu.isOff
  }

  /// The rows of the Agent section, the chat's own first when the host no longer lists it.
  public var agentRows: [OrcaAgentChoices.Choice] {
    var rows = hostAgents.flatMap { $0.epoch == connectionID ? $0.value.choices : nil } ?? []
    let current = activeSessionStatus?.publishedAgent
    if let current, !rows.contains(where: { $0.id == current }) {
      rows.insert(.init(id: current, reason: nil), at: 0)
    }
    let refused = activeDraft.agentMenu.refused
    let isLocked = !hostSwitchesAgents
    return rows.map { row in
      if row.id == current { return .init(id: row.id, reason: nil) }
      guard row.isAvailable, isLocked || refused.contains(row.id) else { return row }
      return .init(id: row.id, reason: "refused")
    }
  }

  /// The line under the menu.
  /// - Parameter host: The name of the chat's host.
  public func agentNote(host: String) -> String? {
    if connection.capabilities?.has(.switchProvider) == false {
      return "Update Orca on \(host) to switch Agents"
    }
    if activeDraft.agentMenu.isOff { return OrcaSwitchRefusal.hostDisabled.text }
    guard nextAgent != nil else { return nil }
    if hasUnfinishedTask { return "Starts after this task" }
    return isActiveSessionWorking ? "Starts after this turn" : "Starts with your next message"
  }

  /// Orca moves a chat only when nothing its Agent started is still running.
  private var hasUnfinishedTask: Bool {
    if activeDraft.agentMenu.waitsForTask { return true }
    // The turn of a Worker is the task it was given.
    if guest != nil, isActiveSessionWorking { return true }
    guard let status = activeSessionStatus else { return false }
    let open: Set<BackgroundTask.State> = [.working, .monitoring, .waiting, .blocked]
    return status.backgroundTasks.contains { $0.state.map(open.contains) == true }
      || status.children.contains { $0.membership == .live && open.contains($0.state) }
  }

  /// The Bot whose Main Chat is open. Its next Agent becomes the one of new chats and automations too.
  private var mainChatBot: OrcaBot? {
    activeSessionId.flatMap { id in bots.first { $0.chatSessionId == id } }
  }

  /// Reads what the menu shows. Its rows stay while the host looks again.
  public func loadAgentMenu(for draft: ChatDraft) async {
    guard draft === activeDraft, let client = transport, allowsChatActions else { return }
    let epoch = connectionID
    _ = try? await connection.readCapabilities()
    guard draft === activeDraft, epoch == connectionID, !Task.isCancelled else { return }
    async let models: Void = loadNextModels(for: draft)
    // The host's own look at its Agents may take ten seconds.
    let answer = try? await client.call(method: "bots.agentChoices", timeoutSeconds: 14)
    if let answer, epoch == connectionID {
      hostAgents = HostAgents(epoch: epoch, value: .init(answer))
      draft.agentMenu.refused = []
      draft.agentMenu.isOff = false
    }
    await models
  }

  /// Picks the Agent of the next message. Picking the chat's own again takes the pick back.
  /// In Main Chat it only asks. `confirmAgent` does it.
  public func chooseAgent(_ agent: String, for draft: ChatDraft) async {
    guard draft === activeDraft, canSwitchAgent, let current = activeSessionStatus?.publishedAgent else {
      return
    }
    draft.agentMenu.problem = nil
    draft.agentMenu.question = nil
    guard agent != current else {
      if nextAgent != nil { await stage(nil, for: draft) }
      return
    }
    guard agent != nextAgent?.target.agent, agentRows.contains(where: { $0.id == agent && $0.isAvailable })
    else { return }
    if let bot = mainChatBot {
      draft.agentMenu.question = .init(bot: bot.name, agent: agent)
    } else {
      await move(draft, to: agent)
    }
  }

  public func confirmAgent(for draft: ChatDraft) async {
    guard let question = draft.agentMenu.question else { return }
    draft.agentMenu.question = nil
    guard draft === activeDraft, canSwitchAgent else { return }
    await move(draft, to: question.agent)
  }

  public func dismissAgentQuestion(for draft: ChatDraft) { draft.agentMenu.question = nil }

  /// The model and effort of the next Agent.
  func chooseNextModel(_ selection: OrcaChatSelection?, for draft: ChatDraft) async {
    guard draft === activeDraft, canSwitchAgent, let next = nextAgent,
      draft.agentMenu.modelsAgent == next.target.agent
    else { return }
    let before = draft.agentMenu.models.choice
    draft.agentMenu.models.choose(selection)
    guard draft.agentMenu.models.choice != before else { return }
    draft.agentMenu.problem = nil
    await stage(pick(next.target.agent, from: draft.agentMenu.models), for: draft)
    if draft.agentMenu.models.row?.effortsKnown == false { await loadNextModels(for: draft) }
  }

  private func pick(_ agent: String, from models: ChatModelMenu) -> OrcaStagedPick {
    OrcaStagedPick(
      target: .init(agent: agent, selection: models.choice),
      modelLabel: models.choice.map { _ in models.modelLabel },
      source: .composer)
  }

  /// The Agent goes to the host at once. Its default model follows when the host has listed the models.
  private func move(_ draft: ChatDraft, to agent: String) async {
    if draft.agentMenu.modelsAgent != agent {
      draft.agentMenu.models = ChatModelMenu()
      draft.agentMenu.modelsAgent = agent
    }
    draft.agentMenu.models.choice = draft.agentMenu.models.catalog?.defaultSelection
    guard await stage(pick(agent, from: draft.agentMenu.models), for: draft) else { return }
    await loadNextModels(for: draft)
    guard draft === activeDraft, nextAgent?.target == .init(agent: agent),
      let selection = draft.agentMenu.models.catalog?.defaultSelection
    else { return }
    draft.agentMenu.models.choice = selection
    await stage(pick(agent, from: draft.agentMenu.models), for: draft)
  }

  /// Shows the pick right away and hands it to the host, which shows it to every other client.
  /// A host that can't keep one learns it from the message.
  @discardableResult
  private func stage(_ pick: OrcaStagedPick?, for draft: ChatDraft) async -> Bool {
    guard let session = activeSessionId, let current = activeSessionStatus?.publishedAgent else {
      return false
    }
    let before = draft.agentMenu.choice
    let models = draft.agentMenu.models
    let choice = AgentMenu.Choice(pick: pick, from: current)
    draft.agentMenu.choice = choice
    draft.agentMenu.waitsForTask = false
    guard connection.capabilities?.has(.stagedTarget) == true else {
      await loadCommands(for: draft)
      return true
    }
    let epoch = connectionID
    let task = Task { await write(pick, session: session) }
    draft.staging = task
    let outcome = await task.value
    if draft.staging == task { draft.staging = nil }
    // Somebody chose again meanwhile. That choice is the one to report.
    guard draft.agentMenu.choice == choice else { return false }
    switch epoch == connectionID ? outcome : .failure(.unconfirmed) {
    case .success(let staged):
      // From now on the host's copy counts, also when another client changes it.
      if sessionStatuses[session] != nil {
        sessionStatuses[session]?.stagedPick = staged
        draft.agentMenu.choice = nil
      }
      if draft === activeDraft { await loadCommands(for: draft) }
      return true
    case .failure(let problem):
      draft.agentMenu.choice = before
      draft.agentMenu.models = models
      draft.agentMenu.report(problem, for: pick?.target.agent)
      return false
    }
  }

  private func write(_ pick: OrcaStagedPick?, session: String) async -> Result<OrcaStagedPick?, AgentProblem>
  {
    let method = "agentSession.setTargetSelection"
    let params = OrcaChatMutation.parameters(
      method: method, session: session, fence: currentFence,
      operation: CanonicalFingerprint.makeOperationId(),
      fields: ["targetSelection": pick?.target.json ?? .null])
    do {
      let reply = try await callRPC(method: method, params: params)
      if let refusal = OrcaSwitchRefusal(reply) { return .failure(.refused(refusal)) }
      guard reply["ok"]?.boolValue == true, let staged = reply["value"]?["stagedTargetSelection"] else {
        return .failure(.unconfirmed)
      }
      return .success(OrcaStagedPick(staged))
    } catch {
      return .failure(OrcaSwitchRefusal(error).map(AgentProblem.refused) ?? .unconfirmed)
    }
  }

  /// The models of the next Agent, from the chat's own host.
  private func loadNextModels(for draft: ChatDraft) async {
    guard draft === activeDraft, !isStoppingTurn, let next = nextAgent, let client = transport,
      let session = activeSessionId
    else { return }
    let agent = next.target.agent
    if draft.agentMenu.modelsAgent != agent {
      draft.agentMenu.models = ChatModelMenu()
      draft.agentMenu.modelsAgent = agent
    }
    draft.agentMenu.models.choice = next.target.selection
    let epoch = connectionID
    // Rows that are already there stay usable while the host lists them again.
    let isKnown = draft.agentMenu.models.epoch == epoch && draft.agentMenu.models.canChoose
    let ticket = draft.agentMenu.models.begin(epoch, mode: isKnown ? .quiet : .replace)
    let scope = runtimeScope
    let isCurrent = { [weak self] in
      guard let self else { return false }
      return !Task.isCancelled && draft === activeDraft && scope == runtimeScope && !isStoppingTurn
        && draft.agentMenu.models.request == ticket && nextAgent?.target == next.target
    }
    defer { if draft.agentMenu.models.request == ticket { draft.agentMenu.models.loading = false } }
    do {
      let catalog = try await modelService.models(
        of: agent, in: session, on: client, epoch: epoch, selected: next.target.selection?.model,
        fence: scope.fence)
      guard isCurrent() else { return }
      draft.agentMenu.models.install(catalog, writable: true)
    } catch {
      guard isCurrent(), !(error is CancellationError) else { return }
      if case ChatConfigurationError.superseded = error { return }
      draft.agentMenu.models.error = ChatConfigurationError.display(error)
    }
  }
}

enum AgentProblem: Error, Equatable {
  case refused(OrcaSwitchRefusal)
  case unconfirmed
}

extension AgentMenu {
  /// Keeps what the host said about an Agent, so its row dims.
  mutating func report(_ problem: AgentProblem, for agent: String?) {
    switch problem {
    case .unconfirmed: self.problem = "Couldn’t switch Agents. Try again."
    case .refused(let refusal):
      self.problem = refusal.text
      switch refusal {
      case .pickUnavailable: if let agent { refused.insert(agent) }
      case .hostDisabled: isOff = true
      case .unfinishedWork: waitsForTask = true
      case .dropsApprovals, .missing: break
      }
    }
  }
}
