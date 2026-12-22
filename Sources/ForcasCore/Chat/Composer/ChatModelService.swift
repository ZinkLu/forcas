import Foundation
import OrcaProtocol

private extension String {
  var nonEmptyAgent: String? { isEmpty ? nil : self }
}

enum ChatConfigurationError: LocalizedError {
  case unavailable, permission, readOnly, unsupported, stale, changed, busy, ambiguous, reused, failed,
    loading
  var errorDescription: String? {
    switch self {
    case .unavailable: "No models listed by Orca."
    case .permission: "Orca denied access to model settings."
    case .readOnly: "This chat can’t change models. Start a new chat."
    case .unsupported: "This agent can’t start a GUI chat here."
    case .stale: "The selected model or effort is unavailable. Choose again or use the chat default."
    case .changed: "Chat changed. Check your draft before sending."
    case .busy: "Wait for the current turn to finish."
    case .ambiguous: "Orca couldn’t confirm delivery. Check the chat before retrying."
    case .reused: "Orca reused an existing chat. Its draft and model were kept."
    case .failed: "Couldn’t load models. Try refreshing."
    case .loading: "Orca is still listing models. Try refreshing."
    }
  }

  static func denied(_ error: any Error) -> Bool {
    guard case OrcaRpcError.rpcError(let code, _, _) = error else { return false }
    return code.contains("permission") || code.contains("forbidden") || code.contains("unauthorized")
  }

  static func display(_ error: any Error) -> String {
    if let local = error as? ChatConfigurationError { return local.localizedDescription }
    if denied(error) { return permission.localizedDescription }
    if case OrcaRpcError.rpcError(let code, _, _) = error {
      if code.contains("unsupported") || code.contains("not_found") || code.contains("terminal") {
        return readOnly.localizedDescription
      }
    }
    return failed.localizedDescription
  }
}

/// Selection is scoped to one draft. Reading a catalog never mutates the runtime.
public struct ChatModelMenu: Sendable, Equatable {
  public internal(set) var choice: OrcaChatSelection?
  public internal(set) var catalog: OrcaModelCatalog?
  public internal(set) var loading = false
  public internal(set) var error: String?
  public internal(set) var canChoose = false
  public internal(set) var accepted: OrcaChatSelection?
  public internal(set) var notice: String?
  var request = UUID()
  var epoch: UUID?

  public var current: String? { catalog?.currentModel ?? catalog?.reportedModel }
  public var displayedID: String? { choice?.model ?? current }
  public var row: OrcaModel? { catalog?.model(displayedID) }
  public var modelLabel: String { row?.label ?? displayedID ?? (loading ? "Loading models…" : "Model") }
  public var effort: String? {
    if let choice { return choice.effort }
    return catalog?.currentEffort ?? catalog?.reportedEffort
  }
  public var effortLabel: String {
    row?.efforts.first(where: { $0.id == effort })?.label ?? effort ?? "Default"
  }
  public var invalid: Bool {
    guard let choice else { return false }
    return loading || !canChoose || error != nil || catalog?.accepts(choice) != true
  }

  mutating func begin(_ connection: UUID) -> UUID {
    request = UUID()
    epoch = connection
    loading = true
    error = nil
    canChoose = false
    return request
  }

  mutating func install(_ result: OrcaModelCatalog, writable: Bool) {
    catalog = result
    loading = false
    canChoose = writable && result.listed && !result.models.isEmpty
    if !writable {
      error = ChatConfigurationError.readOnly.localizedDescription
    } else if !result.listed || result.models.isEmpty {
      error = (result.loading ? ChatConfigurationError.loading : .unavailable).localizedDescription
    } else if let choice, !result.accepts(choice) {
      error = ChatConfigurationError.stale.localizedDescription
    } else {
      error = nil
    }
  }

  mutating func choose(_ next: OrcaChatSelection?) {
    guard !loading, next == nil || (canChoose && catalog?.model(next?.model) != nil) else { return }
    if let next, next.effort != nil, catalog?.accepts(next) != true { return }
    choice = next
    notice = nil
    if canChoose { error = nil }
  }
}

struct ModelContext: Sendable {
  let session: String?
  let agent: String?
  let worktree: String?
}

/// Caches capability names, never account-dependent listings. Every read is bound to this
/// connection and either a session or a worktree, never another conversation's saved choices.
actor ChatModelService {
  private var cache: (UUID, OrcaModelCapabilities)?
  private var discovering: (epoch: UUID, ticket: UUID, task: Task<OrcaModelCapabilities, any Error>)?

  func capabilities(_ client: any OrcaUnaryRpcTransport, epoch: UUID) async throws -> OrcaModelCapabilities {
    if let cache, cache.0 == epoch { return cache.1 }
    // The transcript, model menu and follow-up controls can all mount at
    // once. Share just the read for this connection, never a selection RPC.
    if let discovery = discovering, discovery.epoch == epoch {
      let result = try await discovery.task.value
      try Task.checkCancellation()
      return result
    }
    let ticket = UUID()
    let task = Task {
      let status = try await client.call(method: "status.get", timeoutSeconds: 5)
      return OrcaModelCapabilities(status: status)
    }
    discovering = (epoch, ticket, task)
    defer { if discovering?.ticket == ticket { discovering = nil } }
    let result = try await task.value
    if discovering?.ticket == ticket { cache = (epoch, result) }
    try Task.checkCancellation()
    return result
  }

  func read(
    _ client: any OrcaUnaryRpcTransport, epoch: UUID, context: ModelContext,
    model: String?, refresh: Bool = false
  ) async throws -> (OrcaModelCatalog, OrcaModelCapabilities) {
    let flags = try await capabilities(client, epoch: epoch)
    var settings: JSONValue = [:]
    if let session = context.session {
      settings = try await client.call(
        method: "agentSession.options", params: ["sessionId": .string(session)], timeoutSeconds: 7)
      try Task.checkCancellation()
      guard settings["sessionId"]?.stringValue.map({ $0 == session }) != false else {
        throw ChatConfigurationError.changed
      }
      if settings["ok"]?.boolValue == false {
        throw OrcaRpcError.rpcError(
          code: settings["error"]?["code"]?.stringValue ?? "unsupported", message: "")
      }
    }
    let base = OrcaModelCatalog(settings)
    let chosen = model ?? base.currentModel
    let unresolved = base.model(chosen)?.effortsKnown == false
    let needsListing =
      context.session == nil || !base.listed || base.models.isEmpty
      || (flags.coherentCatalog && settings["listedModelIds"] == nil)
      || refresh || unresolved
    guard needsListing, let agent = context.agent, !agent.isEmpty else { return (base, flags) }
    var query: [String: JSONValue] = ["agent": .string(agent)]
    if let session = context.session {
      query["sessionId"] = .string(session)
    } else if let workspace = context.worktree {
      query["worktree"] = .string(workspace)
    }
    if refresh && flags.canRefresh { query["relist"] = true }
    if let chosen, flags.canListEfforts, unresolved || model != nil {
      query["selectedModel"] = .string(chosen)
    }
    var listed = try await client.call(method: "agentSession.modelCatalog", params: query, timeoutSeconds: 8)
    try Task.checkCancellation()
    if listed["listingInProgress"]?.boolValue == true {
      query["relist"] = nil
      query["waitForListing"] = true
      listed = try await client.call(method: "agentSession.modelCatalog", params: query, timeoutSeconds: 14)
      try Task.checkCancellation()
    }
    guard listed["sessionId"]?.stringValue.map({ $0 == context.session }) != false,
      listed["agent"]?.stringValue.map({ $0 == agent }) != false
    else { throw ChatConfigurationError.changed }
    var result = listed.objectValue ?? [:]
    // Catalog and options have different jobs. Even after a relist only session options
    // can describe this chat's saved or reported selection.
    for key in [
      "current", "forkSupport", "conversationCommands", "compactInstructions", "acceptsImages",
      "fastModeSupport", "contextUsage", "threadGoal", "reportedThreadGoal"
    ] {
      result[key] = settings[key]
    }
    if let ids = settings["listedModelIds"], !refresh, base.listed { result["listedModelIds"] = ids }
    return (OrcaModelCatalog(.object(result)), flags)
  }

  func validatedFields(
    _ client: any OrcaUnaryRpcTransport, epoch: UUID, context: ModelContext,
    choice: OrcaChatSelection
  ) async throws -> (String, JSONValue) {
    let (models, flags) = try await read(client, epoch: epoch, context: context, model: choice.model)
    guard let field = flags.sendField else { throw ChatConfigurationError.readOnly }
    guard let values = models.sendOptions(choice) else { throw ChatConfigurationError.stale }
    // Legacy options overlay the saved effort. Never let an old value cross a model change.
    if field == .options, choice.effort == nil, models.currentEffort != nil,
      choice.model != models.currentModel
    {
      throw ChatConfigurationError.readOnly
    }
    return (field.rawValue, .object(values))
  }
}

extension ForcasStore {
  var chatModelContext: ModelContext {
    let rows = navigation.sidebar == .bots ? activeBotChats : navigation.projectChats
    let tab = rows.first { $0.sessionID == activeSessionId }
    let agent = activeSessionStatus?.agent.nonEmptyAgent ?? tab?.agent?.nonEmptyAgent ?? botAgent(for: tab)
    return ModelContext(session: activeSessionId, agent: agent, worktree: nil)
  }

  private func botAgent(for row: OrcaBotChatRow?) -> String? {
    guard navigation.sidebar == .bots, let bot = selectedBot else { return nil }
    guard let id = activeSessionId else { return bot.agent }
    if let key = bot.folderKey,
      let tab = outline.tabs[key]?.first(where: { $0.chat?.sessionID == id }),
      let agent = tab.agent?.nonEmptyAgent
    {
      return agent
    }
    if let verifiedTabAgent, verifiedTabAgent.selection == selectionID,
      verifiedTabAgent.folder == bot.folderKey, verifiedTabAgent.session == id
    {
      return verifiedTabAgent.agent
    }
    if let folder = navigation.catalog?.workspace(for: bot),
      let agent = folder.sessions.first(where: { $0.sessionID == id })?.agent?.nonEmptyAgent
    {
      return agent
    }
    // A side chat can run a completely different provider than the bot's home chat.
    if row?.home == true || bot.chatSessionId == id || bot.chatSessionId == (row?.id ?? id) {
      return bot.agent
    }
    return nil
  }

  func resolveBotTabAgent() async {
    guard navigation.sidebar == .bots, let bot = selectedBot, let key = bot.folderKey,
      let id = activeSessionId,
      activeBotChats.contains(where: { $0.sessionID == id && !$0.closed }),
      chatModelContext.agent == nil, let client = transport
    else { return }
    let selection = selectionID
    guard let tabs = try? await OrcaSidebarIndex.readBotTabs(bot, on: client),
      let agent = tabs.first(where: { $0.sessionID == id })?.agent?.nonEmptyAgent,
      !Task.isCancelled, selection == selectionID, activeSessionId == id,
      selectedBot?.id == bot.id, selectedBot?.folderKey == bot.folderKey
    else { return }
    verifiedTabAgent = (selection, key, id, agent)
  }

  public func loadModels(for draft: ChatDraft, refresh: Bool = false) async {
    guard draft === activeDraft, let client = transport, allowsChatActions,
      let session = activeSessionId, !Task.isCancelled
    else { return }
    let epoch = connectionID
    let context = chatModelContext
    let asked = draft.contextLedger.epoch
    let ticket = draft.models.begin(epoch)
    defer { if draft.models.request == ticket { draft.models.loading = false } }
    do {
      let (catalog, flags) = try await modelService.read(
        client, epoch: epoch, context: context, model: draft.models.choice?.model, refresh: refresh)
      guard !Task.isCancelled, draft === activeDraft, activeSessionId == session, epoch == connectionID,
        draft.models.request == ticket
      else { return }
      draft.models.install(catalog, writable: flags.sendField != nil)
      draft.contextLedger.answer(catalog.options, asked: asked)
    } catch {
      guard !Task.isCancelled, draft === activeDraft, epoch == connectionID,
        draft.models.request == ticket
      else { return }
      draft.models.error = ChatConfigurationError.display(error)
    }
  }

  public func choose(_ choice: OrcaChatSelection?, for draft: ChatDraft) async {
    guard draft === activeDraft, !draft.submitting, !isSendingMessage,
      choice == nil || (canEditModel && draft.models.epoch == connectionID)
    else { return }
    draft.models.choose(choice)
    if choice != nil, draft.models.row?.effortsKnown == false {
      await loadModels(for: draft)
    }
  }
}
