import Foundation
import OrcaProtocol

private extension String {
  var nonEmptyAgent: String? {
    let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }
}

enum ChatConfigurationError: LocalizedError {
  case unavailable, permission, readOnly, unsupported, stale, changed, busy, compacting, ambiguous, reused,
    failed, loading, unverified, superseded
  var errorDescription: String? {
    switch self {
    case .unavailable: "No models listed by Orca."
    case .permission: "Orca denied access to model settings."
    case .readOnly: "This chat can’t change models. Start a new chat."
    case .unsupported: "This agent can’t start a GUI chat here."
    case .stale: "The selected model or effort is unavailable. Choose again or use the chat default."
    case .changed: "Chat changed. Check your draft before sending."
    case .unverified, .superseded: "Couldn’t verify chat options."
    case .busy: "Wait for the current turn to finish."
    case .compacting: "The agent is compacting this chat. Queue your message or send it again shortly."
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
  private var installed: OrcaModelCatalog?
  /// Session actions are available before the directory arrives. A discarded read drops this preview.
  var pendingOptions: OrcaModelCatalog?
  public internal(set) var catalog: OrcaModelCatalog? {
    get { pendingOptions ?? installed }
    set {
      installed = newValue
      pendingOptions = nil
    }
  }
  public internal(set) var loading = false
  public internal(set) var error: String?
  private var selectable = false
  public var canChoose: Bool { selectable && !loading }
  public internal(set) var accepted: OrcaChatSelection?
  public internal(set) var notice: String?
  var request = UUID()
  var epoch: UUID?
  /// The Agent the choice was made for.
  private(set) var agent: String?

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
    return !canChoose || error != nil || catalog?.accepts(choice) != true
  }

  enum ReadMode {
    case replace, refresh, quiet
  }

  /// A refresh temporarily locks the menu. Discarding its answer leaves the last verified choice usable.
  mutating func begin(_ connection: UUID, mode: ReadMode = .replace) -> UUID {
    request = UUID()
    pendingOptions = nil
    if epoch != connection { catalog = nil }
    if epoch != connection || mode == .replace {
      error = nil
      selectable = false
    }
    epoch = connection
    loading = mode != .quiet
    return request
  }

  mutating func fail(_ issue: any Error) {
    if let pendingOptions { catalog = pendingOptions }
    selectable = false
    error = ChatConfigurationError.display(issue)
  }

  /// A model of one Agent means nothing to the next.
  mutating func adopt(_ next: String?) {
    guard let next, next != agent else { return }
    if agent != nil { self = ChatModelMenu() }
    agent = next
  }

  mutating func install(_ result: OrcaModelCatalog, writable: Bool) {
    catalog = result
    loading = false
    selectable = writable && result.listed && !result.models.isEmpty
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

struct ModelContext: Equatable, Sendable {
  let session: String?
  let agent: String?
  let worktree: String?
  var fence: Int?

  func matches(_ reply: JSONValue) -> Bool { (try? validate(reply)) != nil }

  /// Older hosts omit some or all of these fields. Never accept an explicit contradiction.
  func validate(_ reply: JSONValue) throws {
    try Task.checkCancellation()
    if let fence, let reported = reply["fence"]?.intValue, reported != fence {
      throw ChatConfigurationError.superseded
    }
    guard reply["sessionId"]?.stringValue.map({ $0 == session }) != false,
      agent == nil || reply["agent"]?.stringValue.map({ $0 == agent }) != false
    else { throw ChatConfigurationError.unverified }
  }
}

/// Account-dependent listings are never cached. Every read is bound to this connection and either a
/// session or a worktree, never another conversation's saved choices.
actor ChatModelService {
  private let hosts: HostCapabilityCache

  init(hosts: HostCapabilityCache = HostCapabilityCache()) { self.hosts = hosts }

  func capabilities(_ client: any OrcaUnaryRpcTransport, epoch: UUID) async throws -> OrcaModelCapabilities {
    try await hosts.read(client, epoch: epoch).chat
  }

  func read(
    _ client: any OrcaUnaryRpcTransport, epoch: UUID, context: ModelContext,
    model: String?, refresh: Bool = false,
    onOptions: (@MainActor @Sendable (OrcaModelCatalog) throws -> Void)? = nil
  ) async throws -> (OrcaModelCatalog, OrcaModelCapabilities) {
    let flags = try await capabilities(client, epoch: epoch)
    var settings: JSONValue = [:]
    if let session = context.session {
      settings = try await client.call(
        method: "agentSession.options", params: ["sessionId": .string(session)], timeoutSeconds: 7)
      try context.validate(settings)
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
    // A model inventory can take seconds or fail. Publish session options exactly once.
    try await onOptions?(base)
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
    let listed = try await list(query, context: context, on: client)
    return (OrcaModelCatalog(settings, listing: listed, refresh: refresh || !base.listed), flags)
  }

  /// What another Agent could run, in a chat or in a new one. It says nothing about a chat's own settings.
  func models(
    of agent: String, in session: String?, on client: any OrcaUnaryRpcTransport, epoch: UUID,
    selected: String?, fence: Int? = nil
  ) async throws -> OrcaModelCatalog {
    let flags = try await capabilities(client, epoch: epoch)
    var query: [String: JSONValue] = ["agent": .string(agent)]
    if let session { query["sessionId"] = .string(session) }
    if let selected, flags.canListEfforts { query["selectedModel"] = .string(selected) }
    let context = ModelContext(session: session, agent: agent, worktree: nil, fence: fence)
    return OrcaModelCatalog(try await list(query, context: context, on: client))
  }

  /// Waits once for a host that still lists its models.
  private func list(
    _ query: [String: JSONValue], context: ModelContext, on client: any OrcaUnaryRpcTransport
  ) async throws -> JSONValue {
    let method = "agentSession.modelCatalog"
    var listed = try await client.call(method: method, params: query, timeoutSeconds: 8)
    try context.validate(listed)
    if listed["listingInProgress"]?.boolValue == true {
      var again = query
      again["relist"] = nil
      again["waitForListing"] = true
      listed = try await client.call(method: method, params: again, timeoutSeconds: 14)
      try context.validate(listed)
    }
    return listed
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
    let agent =
      activeSessionStatus?.publishedAgent?.nonEmptyAgent ?? guest?.agent?.nonEmptyAgent
      ?? tab?.agent?.nonEmptyAgent ?? botAgent(for: tab)
    return ModelContext(session: activeSessionId, agent: agent, worktree: nil, fence: currentFence)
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
      activeSessionId != nil, !isStoppingTurn, !Task.isCancelled
    else { return }
    let epoch = connectionID
    let context = chatModelContext
    let asked = draft.contextLedger.epoch
    let scope = runtimeScope
    draft.models.adopt(context.agent)
    let ticket = draft.models.begin(epoch, mode: .refresh)
    @MainActor func isCurrent() -> Bool {
      !Task.isCancelled && draft === activeDraft && draft.models.request == ticket
        && runtimeScope == scope && !isStoppingTurn && allowsChatActions
    }
    defer {
      if draft.models.request == ticket {
        draft.models.pendingOptions = nil
        draft.models.loading = false
      }
    }
    // A host can still be replacing the runtime when its new fence arrives. Read both answers
    // afresh once, and only while this request still owns the same chat and runtime.
    for attempt in 0...1 {
      do {
        let (catalog, flags) = try await modelService.read(
          client, epoch: epoch, context: context, model: draft.models.choice?.model, refresh: refresh
        ) { options in
          guard isCurrent() else { throw CancellationError() }
          self.acceptRuntimeOptions(options.options, scope: scope)
          draft.models.pendingOptions = options
        }
        guard isCurrent() else { return }
        draft.models.install(catalog, writable: flags.sendField != nil)
        draft.contextLedger.answer(catalog.options, asked: asked)
        return
      } catch {
        guard isCurrent(), !(error is CancellationError) else { return }
        if case ChatConfigurationError.superseded = error { return }
        if case ChatConfigurationError.unverified = error, attempt == 0 { continue }
        draft.models.fail(error)
        return
      }
    }
  }

  public func choose(_ choice: OrcaChatSelection?, for draft: ChatDraft) async {
    if nextAgent != nil {
      await chooseNextModel(choice, for: draft)
      return
    }
    guard draft === activeDraft, !draft.submitting, !isSendingMessage,
      choice == nil || (canEditModel && draft.models.epoch == connectionID)
    else { return }
    draft.models.choose(choice)
    if choice != nil, draft.models.row?.effortsKnown == false {
      await loadModels(for: draft)
    }
  }
}
