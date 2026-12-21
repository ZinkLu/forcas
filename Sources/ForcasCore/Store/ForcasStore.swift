import Combine
import Foundation
import OrcaProtocol

public enum OrcaConnectionStatus: Equatable, Sendable {
  case connecting(String)
  case liveWebSocket(endpoint: String)
  case liveUnix(runtimeId: String)
  case offline(String)

  public var isConnected: Bool {
    switch self {
    case .liveWebSocket, .liveUnix: return true
    case .connecting, .offline: return false
    }
  }

  public var badgeText: String {
    switch self {
    case .connecting(let msg): return msg
    case .liveWebSocket: return "Live E2EE"
    case .liveUnix: return "Local Orca"
    case .offline: return "Offline"
    }
  }

  public var detailSummary: String {
    switch self {
    case .liveWebSocket(let endpoint):
      let address = URL(string: endpoint)?.host ?? "paired host"
      return "Encrypted E2EE v2 stream · \(address)"
    case .liveUnix(let id): return "Direct local Unix RPC · \(id.prefix(12))…"
    case .connecting(let msg): return msg
    case .offline(let reason): return reason
    }
  }
}

/// Manages Orca runtime discovery, Keychain credentials, Unix Socket + E2EE v2 WebSocket
/// transports, live bot activity statuses, and streaming bot conversations.
@MainActor
public final class ForcasStore: ObservableObject {
  @Published public var connectionStatus: OrcaConnectionStatus = .connecting("Discovering Orca…")
  public let outline = WorkspaceOutline()
  @Published public var bots: [OrcaBot] = []
  @Published public var botAvatarData: [String: Data] = [:]
  @Published public var needsYouCounts: [String: Int] = [:]
  @Published public var sessionStatuses: [String: OrcaSessionStatus] = [:] {
    didSet {
      var next = completions
      next.observe(bots: bots, statuses: sessionStatuses, infer: !usesCompletionFeed)
      if next != completions { completions = next }
    }
  }
  @Published public private(set) var completions = BotCompletionOrder()
  @Published public var navigation = WorkspaceNavigation()
  @Published public private(set) var hasSavedPairingCredential = false
  @Published public private(set) var connectionID = UUID()
  public let ports: PortOverview
  public let terminal = TerminalSession()
  public let avatarScope = UUID().uuidString
  @Published public private(set) var botsError: String?
  private var ownedDirectory: WorkspaceDirectory?
  private var registration: RegisteredRuntime?
  private var isAdditional = false
  private(set) var remoteIdentity: Data?
  public var directory: WorkspaceDirectory {
    if let ownedDirectory { return ownedDirectory }
    let directory = WorkspaceDirectory(primary: self)
    ownedDirectory = directory
    ports.directory = directory
    return directory
  }

  func makeAdditionalStore(_ registration: RegisteredRuntime?) -> ForcasStore {
    let child = ForcasStore(
      credentialStore: SessionCredentials(), runtimeDiscoverer: runtimeDiscoverer,
      transportFactory: transportFactory)
    child.registration = registration
    child.isAdditional = true
    child.drivesSidebar = drivesSidebar
    child.workspaceSuspended = true
    return child
  }

  func replaceRegistration(_ next: RegisteredRuntime) {
    guard isAdditional, let current = registration, current.id == next.id,
      current.identity == next.identity, next.offer != nil
    else { return }
    _ = beginConnection()
    invalidateTransport()
    registration = next
    connectionStatus = .connecting("Connecting…")
  }

  func registryRoot() async -> URL? {
    if let path = await Self.discover(using: runtimeDiscoverer)?.userDataPath { return path }
    guard runtimeDiscoverer is SystemLocalRuntimeDiscoverer else { return nil }
    return OrcaRuntimeMetadata.defaultUserDataPaths().first
  }

  func prepareWorkspaceSelection() { workspaceSuspended = false }
  var workspaceGate: ChatRestriction? {
    if let issue = navigation.routeRestriction { return issue }
    if navigation.sidebar == .bots, let bot = selectedBot, bot.hostId != "local" {
      return .foreignBot
    }
    if selectedBot?.paused == true { return .pausedBot }
    if navigation.sidebar == .bots, selectedBotId != nil, botsError != nil {
      return .botStatusUnavailable
    }
    return nil
  }
  public var workspaceRestriction: String? { workspaceGate?.message }
  /// The chat shows the host's read-only `agent.read` projection. Only hosts without structured
  /// history for it get here, and every refresh probes structured history again first.
  @Published public private(set) var transcriptOnly = false
  @Published public private(set) var transcriptLimited = false
  /// Background refreshes may re-read the chat. A definitive refusal stops them until Retry.
  private var historyRetries = true
  /// Cache a missing method only for this selection, until explicit Retry or reconnect.
  private var legacyHistory = false
  var lastChatFailure: String?
  var liveRetry = ChatLiveRetry()
  private var connectedOffer: OrcaPairingOffer?
  func portTunnel(onFailure: @escaping @Sendable () -> Void) -> PairedPortTunnel? {
    guard !runtimeIsLocal, let connectedOffer, wsClient != nil else { return nil }
    return PairedPortTunnel(offer: connectedOffer, onFailure: onFailure)
  }

  var chatRestriction: ChatRestriction? { workspaceGate ?? (transcriptOnly ? .transcript : nil) }
  public var readOnlyReason: String? { chatRestriction?.message }
  public var canRetryHistory: Bool {
    switch workspaceGate {
    case .botStatusUnavailable: true
    case nil: historyProblem != nil || transcriptOnly
    default: false
    }
  }
  var allowsWorkspaceActions: Bool {
    !workspaceSuspended && workspaceRestriction == nil && connectionStatus.isConnected
  }
  var allowsChatActions: Bool { allowsWorkspaceActions && readOnlyReason == nil && historyProblem == nil }
  public private(set) var runtimeIsLocal = false
  var localRuntimeID: String? { runtimeIsLocal ? currentRuntimeId : nil }
  var catalogRequest = UUID()
  var catalogIndex = WorktreeIndex()
  var projectMetadata: JSONValue?
  var repoMetadata: JSONValue?
  var drivesSidebar = false
  var catalogRefresh: Task<Void, Never>?
  var artworkTask: Task<Void, Never>?
  var repoArtworkTask: Task<Void, Never>?
  @Published var repoIcons: [String: OrcaProjectIcon] = [:]
  private var historyTask: Task<Void, Never>?
  var olderTask: Task<JSONValue, any Error>?
  private var pendingBots: Set<String> = []
  private var allBotsChanged = false
  private var countsAt: Double = 0
  private var expiryTask: Task<Void, Never>?
  private var attemptID = UUID()
  private(set) var selectionID = UUID()
  @Published private(set) var workspaceSuspended = false
  private var pendingSubscription: UUID?
  private var historyID = UUID()
  private var refreshID = UUID()
  private var candidate: (any OrcaStreamingRpcTransport)?
  private var startupTask: Task<Void, Never>?
  private var botRefreshTask: Task<Void, Never>?
  private(set) var currentIdentity: String?
  private var subscriptionTask: Task<Void, Never>?
  public var avatarRows: [BotIslandRow] { completions.avatars(botRows) }

  @Published public var selectedBotId: String?
  @Published public internal(set) var creation: ChatCreation? {
    didSet {
      if let previous = oldValue, previous !== creation {
        let empty =
          previous.firstMessage.isEmpty && !previous.attachments.pending && previous.models.choice == nil
        drafts.uncreated[previous.destination] =
          empty
          ? nil
          : .init(
            text: previous.firstMessage, images: previous.attachments, agent: previous.agent,
            choice: previous.models.choice)
      }
    }
  }
  let modelService = ChatModelService()
  var drafts = ChatDraftCache()
  public var activeDraft: ChatDraft { drafts.active }
  public var canEditModel: Bool {
    activeSessionId != nil && allowsChatActions && !isLoadingChat && !isSendingMessage
      && activeDraft.action == nil && !isActiveSessionWorking && !activeDraft.submitting
      && !activeDraft.pendingResponse
      && !waitingForAction && !activeDraft.stopping && !activeDraft.awaitingDispatch
      && chatReady
  }
  public var canSubmitDraft: Bool {
    replyActions.primary.map(canSubmit) ?? false
  }
  /// Only explicit forks and host-confirmed successors may redirect the companion selection.
  let chatRedirects = PassthroughSubject<(from: String, to: String), Never>()
  @Published public var activeSessionId: String? {
    didSet {
      if activeSessionId != oldValue {
        lastInstalledPage = nil
        drafts.select(activeSessionId)
      }
    }
  }
  @Published public var activeBotChats: [OrcaBotChatRow] = []
  @Published var verifiedTabAgent:
    (selection: UUID, folder: OrcaWorkspace.Key, session: String, agent: String)?
  @Published public var chatItems: [OrcaChatItem] = [] {
    didSet {
      if !installingChatPage { lastInstalledPage = nil }
      schedulePresentedRowsUpdate()
    }
  }
  public private(set) var presentedRows: [ChatPresentation.Row] = []
  var lastInstalledPage: ChatPageFingerprint?
  var installingChatPage = false
  private var deferringPresentation = false
  private var needsPresentation = false
  var presentationRecomputeCount = 0

  func withBatchedPresentation(_ body: () -> Void) {
    let wasDeferring = deferringPresentation
    deferringPresentation = true
    defer {
      deferringPresentation = wasDeferring
      if !wasDeferring && needsPresentation {
        needsPresentation = false
        updatePresentedRows()
      }
    }
    body()
  }

  func schedulePresentedRowsUpdate() {
    if deferringPresentation {
      needsPresentation = true
    } else {
      updatePresentedRows()
    }
  }

  func updatePresentedRows() {
    ForcasSignposts.measure("chat.present") {
      presentationRecomputeCount &+= 1
      if !promptLocks.isEmpty, let session = activeSessionId {
        let stale = promptLocks.filter { key in
          guard key.session == session, let item = chatItems.last(where: { $0.id == key.id }) else {
            return false
          }
          return key.fence != currentFence || item.revision > key.revision
            || (item.revision == key.revision && !item.isPendingPrompt)
        }
        if !stale.isEmpty { promptLocks.subtract(stale) }
      }
      let hidden = activeDraft.queue.hidden.union(activeDraft.submissions.hidden)
      let visible = hidden.isEmpty ? chatItems : chatItems.filter { !hidden.contains($0.id) }
      presentedRows = ChatPresentation.rows(
        requests.overlay(visible), working: liveTurn.working, bot: selectedBotId != nil,
        aliases: activeDraft.submissions.aliases)
    }
  }
  @Published public internal(set) var liveTurn = ChatLiveTurn() {
    didSet {
      if oldValue.working != liveTurn.working {
        schedulePresentedRowsUpdate()
      }
    }
  }
  @Published public internal(set) var submissionProblems: [String: String] = [:]
  var batchWindow = ChatBatchWindow()
  @Published var promptLocks: Set<PromptKey> = []
  var seenUnavailable: UUID?
  var seenInFlight: Set<String> = []
  var requestsTask: Task<Void, Never>?
  @Published var requests = ChatRequests() {
    didSet { if oldValue.rows != requests.rows { schedulePresentedRowsUpdate() } }
  }
  @Published public internal(set) var chatReady = false
  @Published public internal(set) var historyProblem: String?
  @Published public var isLoadingChat: Bool = false
  @Published public var isSendingMessage: Bool = false
  @Published public var lastErrorMessage: String?
  @Published public var isStartingServe: Bool = false

  private let credentialStore: any CredentialStoring
  private let runtimeDiscoverer: any LocalRuntimeDiscovering
  private let transportFactory: any OrcaTransportCreating
  private let serveManager: any ServeProcessManaging
  private var reconnectBackoff: ReconnectBackoff

  private var unixClient: (any OrcaUnaryRpcTransport)?
  private(set) var wsClient: (any OrcaStreamingRpcTransport)?
  var transport: (any OrcaUnaryRpcTransport)? {
    if let wsClient { return wsClient }
    return unixClient
  }
  private var currentRuntimeId: String?
  private(set) var currentFence: Int = 1

  private enum LiveFeed: String, Sendable, CaseIterable {
    case completions = "agentSession.subscribeTurnCompletions"
    case status = "agentSession.subscribeStatus"
    case events = "runtime.clientEvents.subscribe"
  }

  private(set) var usesCompletionFeed = false
  private var pendingCompletions: [OrcaTurnCompletion] = []
  private var liveFeedTask: Task<Void, Never>?
  private var completionTask: Task<Void, Never>?
  private var chatStreamId: String?

  private var pollingTask: Task<Void, Never>?
  private var reconnectTask: Task<Void, Never>?

  public init(
    credentialStore: any CredentialStoring = KeychainCredentialStore(),
    runtimeDiscoverer: any LocalRuntimeDiscovering = SystemLocalRuntimeDiscoverer(),
    transportFactory: any OrcaTransportCreating = LiveOrcaTransportFactory(),
    serveManager: any ServeProcessManaging = ServeProcessManager(),
    portInventory: (any PortInventoryReading)? = nil,
    reconnectBackoff: ReconnectBackoff = ReconnectBackoff()
  ) {
    self.credentialStore = credentialStore
    self.runtimeDiscoverer = runtimeDiscoverer
    self.transportFactory = transportFactory
    self.serveManager = serveManager
    self.reconnectBackoff = reconnectBackoff
    self.ports = PortOverview(
      reader: portInventory ?? LocalPortInventory(discoverer: runtimeDiscoverer, factory: transportFactory))
  }

  // MARK: - Computed Views

  public var selectedBot: OrcaBot? {
    guard let id = selectedBotId else { return nil }
    return bots.first(where: { $0.id == id })
  }

  public var botRows: [BotIslandRow] {
    let owners = BotStatusOwners(bots)
    var statuses = sessionStatuses.filter { _, status in
      guard let id = owners.id(for: status) else { return false }
      return !drivesSidebar && outline.chats[id] == nil
    }
    for bot in bots where bot.hostId == "local" {
      for row in outline.chats[bot.id] ?? [] where !row.closed {
        statuses[row.sessionID] = sidebarStatus(row, workspace: bot.folderWorkspaceId)
      }
    }
    return BotStatusReducer.rankBotRows(bots: bots, sessionStatuses: statuses, needsYouCounts: needsYouCounts)
  }

  public var activeRows: [BotIslandRow] { botRows.filter(\.isActive) }
  public var attentionRows: [BotIslandRow] { botRows.filter { $0.status == .attention } }
  public var workingRows: [BotIslandRow] { botRows.filter { $0.status == .working } }
  public var leadRow: BotIslandRow? { activeRows.first ?? botRows.first }

  public var activeSessionStatus: OrcaSessionStatus? {
    guard let id = activeSessionId else { return nil }
    return sessionStatuses[id]
  }

  public var isActiveSessionWorking: Bool {
    activeSessionStatus?.status == .working || liveTurn.working
  }

  // MARK: - Lifecycle & Connection

  public func start() {
    startupTask?.cancel()
    startupTask = Task { [weak self] in await self?.connectBestAvailable() }
  }

  public func observeTerminals() async {
    guard allowsWorkspaceActions, creation == nil, navigation.terminalIssue == nil,
      let target = navigation.terminalTab?.terminal, target.connected,
      let workspace = focusedWorkspace, workspace.id == target.workspace, let client = transport,
      let runtime = currentIdentity
    else { return }
    await terminal.bind(workspace: workspace.id, runtime: runtime, client: client, target: target)
  }

  func observeStandalone(_ target: OrcaTerminal) async {
    guard !workspaceSuspended, target.connected, let client = transport, let runtime = currentIdentity else {
      return
    }
    await terminal.bind(workspace: target.workspace, runtime: runtime, client: client, target: target)
  }

  private func invalidateTransport() {
    creation = nil
    outline.invalidate()
    releaseTranscript()
    connectedOffer = nil
    lastInstalledPage = nil
    batchWindow.reset()
    chatReady = false
    liveTurn = ChatLiveTurn()
    if !activeDraft.submitting { activeDraft.releaseDispatch() }
    activeDraft.followUps = nil
    activeDraft.followUpEpoch = nil
    activeDraft.pendingResponse = false
    ports.setLocalSession(nil)
    terminal.unbind()
    connectionID = UUID()
    selectionID = UUID()
    resetRequests()
    historyID = UUID()
    refreshID = UUID()
    catalogRequest = UUID()
    catalogIndex = WorktreeIndex()
    projectMetadata = nil
    repoMetadata = nil
    catalogRefresh?.cancel()
    catalogRefresh = nil
    artworkTask?.cancel()
    repoArtworkTask?.cancel()
    artworkTask = nil
    repoArtworkTask = nil
    expiryTask?.cancel()
    historyTask?.cancel()
    olderTask?.cancel()
    countsAt = 0
    pendingBots = []
    allBotsChanged = false
    sessionStatuses = [:]
    pollingTask?.cancel()
    botRefreshTask?.cancel()
    subscriptionTask?.cancel()
    pollingTask = nil
    botRefreshTask = nil
    subscriptionTask = nil
    isSendingMessage = false
    isLoadingChat = false
    navigation.loading = false
    runtimeIsLocal = false
    liveFeedTask?.cancel()
    liveFeedTask = nil
    completionTask?.cancel()
    completionTask = nil
    pendingCompletions = []
    usesCompletionFeed = false
    completions.resetBaseline()
    chatStreamId = nil
    pendingSubscription = nil
    currentRuntimeId = nil
    unixClient = nil
    if let old = wsClient {
      wsClient = nil
      Task { await old.disconnect() }
    }
  }

  private func beginConnection() -> UUID {
    attemptID = UUID()
    if let old = candidate {
      candidate = nil
      Task { await old.disconnect() }
    }
    reconnectTask?.cancel()
    reconnectTask = nil
    lastErrorMessage = nil
    return attemptID
  }

  private func adopt(identity: String) {
    if currentIdentity != identity {
      closeChatView()
      drafts = ChatDraftCache()
      outline.invalidate(reset: true)
      navigation = WorkspaceNavigation()
      bots = []
      botAvatarData = [:]
      repoIcons = [:]
      needsYouCounts = [:]
      sessionStatuses = [:]
      completions = BotCompletionOrder()
    }
    currentIdentity = identity
  }

  public func stop() {
    ownedDirectory?.stop()
    startupTask?.cancel()
    startupTask = nil
    _ = beginConnection()
    invalidateTransport()
    closeChatView()
    drafts = ChatDraftCache()
    // A runtime launched from Settings may now own other clients and jobs.
    // Closing this client must never terminate the shared Orca process.
    AppLogger.store.info("ForcasStore stopped")
  }

  private nonisolated static func discover(using discoverer: any LocalRuntimeDiscovering) async
    -> DiscoveredLocalRuntime?
  {
    discoverer.discoverLocal()
  }

  public func connectBestAvailable() async {
    let attempt = beginConnection()
    invalidateTransport()
    if let registration {
      connectionStatus = .connecting("Connecting…")
      do {
        guard let offer = registration.offer else { throw OrcaRpcError.invalidResponse }
        try await connectWebSocket(offer: offer, persist: false, attempt: attempt)
      } catch {
        guard attemptID == attempt, !Task.isCancelled else { return }
        connectionStatus = .offline("Paired host unavailable")
        scheduleDiscoveryRetry()
      }
      // A paired endpoint must never resolve through this Mac’s credentials or Unix socket.
      return
    }
    connectionStatus = .connecting("Discovering Orca…")
    let credentials = credentialStore
    let savedOffer = await Task.detached { credentials.loadPairingOffer() }.value
    guard attempt == attemptID, !Task.isCancelled else { return }
    hasSavedPairingCredential = savedOffer != nil
    if let savedOffer {
      do {
        try await connectWebSocket(offer: savedOffer, persist: false, attempt: attempt)
        return
      } catch {
        guard attempt == attemptID, !Task.isCancelled else { return }
        AppLogger.transport.warning("Saved pairing unavailable. Trying local discovery.")
      }
    }
    let discovered = await Self.discover(using: runtimeDiscoverer)
    guard attempt == attemptID, !Task.isCancelled else { return }
    if let local = discovered,
      let sock = local.metadata.unixSocketPath,
      let token = local.metadata.authToken
    {
      let client = transportFactory.makeUnixClient(socketPath: sock, authToken: token)
      do {
        _ = try await client.call(method: "status.get", params: ["probe": .bool(true)], timeoutSeconds: 4)
        guard attempt == attemptID, !Task.isCancelled else { return }
        adopt(identity: "local:\(local.metadata.runtimeId)")
        unixClient = client
        currentRuntimeId = local.metadata.runtimeId
        runtimeIsLocal = true
        remoteIdentity = nil
        connectionStatus = .liveUnix(runtimeId: local.metadata.runtimeId)
        reconnectBackoff.reset()
        await refreshBots()
        guard attempt == attemptID, wsClient == nil, unixClient != nil else { return }
        startAdaptiveUnixPolling()
        if isAdditional && !drivesSidebar { await reloadWorkspaces() }
        if !workspaceSuspended, let sid = activeSessionId, attempt == attemptID {
          await reloadActiveChatHistory(sessionId: sid)
        }
        return
      } catch {
        guard attempt == attemptID, !Task.isCancelled else { return }
        lastErrorMessage = error.localizedDescription
      }
    }
    connectionStatus = .offline("No running Orca or `orca serve` found")
    scheduleDiscoveryRetry()
  }

  public nonisolated static func pairingURLString(from urls: [URL]) -> String? {
    urls.first { url in
      guard let scheme = url.scheme?.lowercased(),
        scheme == "forcas" || scheme == "orca",
        url.host?.lowercased() == "pair"
      else { return false }
      return true
    }?.absoluteString
  }

  @discardableResult
  public func handleIncomingURL(_ url: URL) async -> Bool {
    guard let raw = Self.pairingURLString(from: [url]) else {
      return false
    }
    let scheme = url.scheme?.lowercased() ?? "forcas"
    AppLogger.app.info("Handling deep-link pairing URL (\(scheme)://pair)")
    await connectWithPairingURL(raw)
    return true
  }

  public func connectWithPairingURL(_ rawInput: String) async {
    lastErrorMessage = nil
    do {
      let offer = try OrcaPairingParser.parse(rawInput)
      let attempt = beginConnection()
      try await connectWebSocket(offer: offer, persist: true, attempt: attempt)
    } catch {
      AppLogger.transport.error("Pairing failed")
      lastErrorMessage = error.localizedDescription
    }
  }

  public func upgradeLocalToLiveStream(persist: Bool = true) async {
    guard let unix = unixClient else {
      lastErrorMessage = "Local Orca socket not connected"
      return
    }
    let attempt = beginConnection()
    do {
      let res = try await unix.call(
        method: "pairing.createOffer",
        params: ["scope": .string("runtime"), "address": .string("127.0.0.1")]
      )
      guard res["available"]?.boolValue == true,
        let pairingUrl = res["pairingUrl"]?.stringValue
      else {
        let guidance = res["guidance"]?.stringValue ?? "Pairing unavailable"
        throw OrcaRpcError.rpcError(code: "pairing_unavailable", message: guidance)
      }
      let offer = try OrcaPairingParser.parse(pairingUrl)
      try await connectWebSocket(offer: offer, persist: persist, attempt: attempt)
    } catch {
      guard attempt == attemptID else { return }
      AppLogger.transport.warning("E2EE upgrade failed")
      lastErrorMessage = error.localizedDescription
      if let id = currentRuntimeId {
        connectionStatus = .liveUnix(runtimeId: id)
      }
    }
  }

  public func launchLocalOrcaServe() async {
    guard !isStartingServe else { return }
    isStartingServe = true
    lastErrorMessage = nil
    connectionStatus = .connecting("Starting orca serve…")
    defer { isStartingServe = false }

    do {
      try await serveManager.launchAndAwaitReadiness(
        discoverer: runtimeDiscoverer,
        maxWaitSeconds: 12
      )
      await connectBestAvailable()
    } catch {
      AppLogger.process.error("launchLocalOrcaServe failed")
      lastErrorMessage = error.localizedDescription
      connectionStatus = .offline(error.localizedDescription)
    }
  }

  public func clearSavedPairingAndReconnect() async {
    let priorHost = remoteIdentity?.base64EncodedString()
    let credentials = credentialStore
    await Task.detached { credentials.clearPairingOffer() }.value
    if let priorHost {
      await RemoteFileCache.shared.removeHost(priorHost)
    }
    hasSavedPairingCredential = false
    AppLogger.credentials.info("Cleared saved Keychain pairing credential")
    if let ws = wsClient {
      await ws.disconnect()
      wsClient = nil
    }
    await connectBestAvailable()
  }

  public func exportDiagnosticsReport() -> String {
    AppLogger.buffer.exportReport(connectionSummary: connectionStatus.detailSummary)
  }

  // MARK: - WebSocket Setup & Subscriptions

  private func connectWebSocket(offer: OrcaPairingOffer, persist: Bool, attempt: UUID) async throws {
    let local = registration == nil ? await Self.discover(using: runtimeDiscoverer) : nil
    guard attempt == attemptID, !Task.isCancelled else { throw CancellationError() }
    let client = transportFactory.makeWebSocketClient(offer: offer)
    let epoch = UUID()
    candidate = client
    await client.setStateHandler { [weak self] state in
      Task { @MainActor [weak self] in
        guard let self, epoch == self.connectionID, case .failed = state else { return }
        // Clear the failed socket *before* discovery. Otherwise callRPC and the poll loop
        // keep choosing it after a failed WS retry, even if the Unix probe succeeded.
        self.invalidateTransport()
        self.connectionStatus = .offline("Orca disconnected")
        self.scheduleDiscoveryRetry()
      }
    }
    let status: JSONValue
    do {
      try await client.connect()
      status = try await client.call(method: "status.get", params: ["probe": .bool(true)], timeoutSeconds: 5)
      guard attempt == attemptID, !Task.isCancelled else { throw CancellationError() }
    } catch {
      if attempt == attemptID { candidate = nil }
      await client.disconnect()
      throw error
    }
    candidate = nil
    invalidateTransport()
    connectionID = epoch
    if let local, let sock = local.metadata.unixSocketPath, let token = local.metadata.authToken {
      unixClient = transportFactory.makeUnixClient(socketPath: sock, authToken: token)
      currentRuntimeId = local.metadata.runtimeId
      runtimeIsLocal = status["runtimeId"]?.stringValue == local.metadata.runtimeId
    }
    let identity = runtimeIsLocal ? "local:\(currentRuntimeId ?? "")" : "paired:\(offer.publicKeyB64)"
    remoteIdentity = runtimeIsLocal ? nil : RegisteredRuntime.fingerprint(offer.publicKeyB64)
    adopt(identity: identity)
    wsClient = client
    connectedOffer = offer
    if runtimeIsLocal, let currentRuntimeId {
      ports.setLocalSession(.init(runtimeID: currentRuntimeId, client: client))
    }
    connectionStatus = .liveWebSocket(endpoint: offer.endpoint)
    reconnectBackoff.reset()

    if persist {
      do {
        let credentials = credentialStore
        try await Task.detached { try credentials.savePairingOffer(offer) }.value
        guard connectionID == epoch else { return }
        hasSavedPairingCredential = true
      } catch {
        guard connectionID == epoch else { return }
        lastErrorMessage = "Connected, but couldn’t save pairing."
      }
    }
    async let feeds: Void = subscribeLiveFeeds()
    await refreshBots()
    await feeds
    guard connectionID == epoch else { return }
    if isAdditional && !drivesSidebar { await reloadWorkspaces() }
    guard connectionID == epoch else { return }
    if !workspaceSuspended, let sessionId = activeSessionId, chatStreamId == nil {
      let selection = selectionID
      await reloadActiveChatHistory(sessionId: sessionId)
      guard selection == selectionID else { return }
      await subscribeActiveChat(sessionId: sessionId)
    }
  }

  private func subscribeLiveFeeds() async {
    guard let ws = wsClient else { return }
    let epoch = connectionID
    liveFeedTask?.cancel()
    let (frames, sink) = AsyncStream.makeStream(
      of: (LiveFeed, OrcaRpcStreamFrame).self, bufferingPolicy: .bufferingOldest(256)
    )
    liveFeedTask = Task { [weak self] in
      for await (feed, frame) in frames {
        guard let self, self.connectionID == epoch, !Task.isCancelled else { return }
        switch feed {
        case .completions: self.handleCompletionFrame(frame)
        case .status: self.handleStatusStreamFrame(frame)
        case .events: self.handleClientEventFrame(frame)
        }
      }
      guard let self, self.connectionID == epoch, !Task.isCancelled else { return }
      // A dropped delta invalidates a snapshot. Re-establish the feeds with a fresh baseline.
      self.invalidateTransport()
      self.connectionStatus = .offline("Orca stream interrupted")
      self.scheduleDiscoveryRetry()
    }
    usesCompletionFeed = true
    for feed in LiveFeed.allCases {
      guard epoch == connectionID, !Task.isCancelled else { return }
      do {
        _ = try await ws.subscribe(method: feed.rawValue, params: [:]) { frame in
          if case .dropped = sink.yield((feed, frame)) { sink.finish() }
        }
      } catch {
        guard epoch == connectionID else { return }
        if feed == .completions { usesCompletionFeed = false }
        AppLogger.transport.warning("Could not subscribe to \(feed.rawValue)")
      }
    }
  }

  private func handleCompletionFrame(_ frame: OrcaRpcStreamFrame) {
    guard frame.ok, frame.result?["type"]?.stringValue != "end" else {
      usesCompletionFeed = false
      return
    }
    guard frame.result?["type"]?.stringValue == "completion", let raw = frame.result?["completion"],
      let edge = OrcaTurnCompletion(raw)
    else { return }
    pendingCompletions.append(edge)
    if pendingCompletions.count >= 128 {
      completionTask?.cancel()
      publishCompletions()
    } else if completionTask == nil {
      completionTask = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
        self?.publishCompletions()
      }
    }
  }

  private func publishCompletions() {
    completionTask = nil
    var next = completions
    next.record(bots: bots, edges: pendingCompletions)
    pendingCompletions.removeAll(keepingCapacity: true)
    if completions != next { completions = next }
  }

  private func handleStatusStreamFrame(_ frame: OrcaRpcStreamFrame) {
    guard frame.ok, let result = frame.result, let type = result["type"]?.stringValue else {
      if !frame.ok {
        AppLogger.transport.warning(
          "Status stream unavailable"
        )
      }
      return
    }

    switch type {
    case "snapshot":
      guard let sessions = result["sessions"]?.arrayValue else { return }
      var next: [String: OrcaSessionStatus] = [:]
      for raw in sessions {
        if let parsed = OrcaSessionStatus.parse(raw) {
          next[parsed.sessionId] = parsed
        }
      }
      for (id, existing) in sessionStatuses {
        if let incoming = next[id], existing.updatedAt > incoming.updatedAt { next[id] = existing }
      }
      if sessionStatuses != next { sessionStatuses = next }

    case "status":
      if let raw = result["session"], let parsed = OrcaSessionStatus.parse(raw),
        parsed != sessionStatuses[parsed.sessionId],
        sessionStatuses[parsed.sessionId].map({ $0.updatedAt <= parsed.updatedAt }) ?? true
      {
        sessionStatuses[parsed.sessionId] = parsed
      }

    case "removed":
      let ids = Set(result["sessionIds"]?.stringArrayValue ?? [])
      if !ids.isEmpty {
        sessionStatuses = sessionStatuses.filter { !ids.contains($0.key) }
        if drivesSidebar {
          let affected = outline.chats.compactMap { key, rows in
            rows.contains { ids.contains($0.sessionID) } ? key : nil
          }
          if !affected.isEmpty { scheduleBotRefresh(ids: affected) }
          scheduleCatalogRefresh(metadata: false)
        }
      }

    default:
      break
    }
  }

  private func handleClientEventFrame(_ frame: OrcaRpcStreamFrame) {
    guard frame.ok, let type = frame.result?["type"]?.stringValue else { return }
    if runtimeIsLocal {
      switch type {
      case "ready" where frame.result?["snapshot"]?["sshStates"]?.arrayValue != nil,
        "sshStateChanged", "relayHostsChanged":
        ports.sourceChanged()
      default: break
      }
    }
    if type == "botsChanged" || type == "botItemsChanged" {
      if let counts = frame.result?["needsYou"] { applyCounts(counts) }
      scheduleBotRefresh(ids: frame.result?["botIds"]?.stringArrayValue)
    } else if drivesSidebar {
      switch type {
      case "reposChanged", "worktreesChanged", "workspaceViewChanged", "workspaceMetadataSet":
        scheduleCatalogRefresh(metadata: true)
      case "worktreeRowsChanged", "agentListChanged", "worktreeTerminalSleepState":
        scheduleCatalogRefresh(metadata: false)
      default: break
      }
    }
  }

  private func scheduleBotRefresh(ids: [String]?) {
    if let ids { pendingBots.formUnion(ids) } else { allBotsChanged = true }
    guard botRefreshTask == nil else { return }
    botRefreshTask = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
      guard let self else { return }
      let changed = allBotsChanged ? nil : pendingBots
      pendingBots = []
      allBotsChanged = false
      botRefreshTask = nil
      await refreshBots(changed: changed)
    }
  }

  private func applyCounts(_ value: JSONValue) {
    guard let data = value["counts"]?.objectValue else { return }
    let stamp = value["at"]?.doubleValue ?? 0
    guard stamp >= countsAt else { return }
    countsAt = stamp
    let next = data.compactMapValues { $0.intValue }.filter { $0.value > 0 }
    if needsYouCounts != next { needsYouCounts = next }
    expiryTask?.cancel()
    if let delay = value["staleInMs"]?.intValue, delay > 0 {
      expiryTask = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(max(250, delay))) } catch { return }
        await self?.refreshBots(changed: [])
      }
    }
  }

  // MARK: - Bot & Chat RPC Actions

  public func refreshBots() async { await refreshBots(changed: nil) }

  private func refreshBots(changed: Set<String>?) async {
    guard let client = transport else { return }
    let id = UUID()
    refreshID = id
    do {
      let raw = try await client.call(method: "bots.list", timeoutSeconds: 6)
      guard refreshID == id, !Task.isCancelled else { return }
      guard raw["bots"]?.arrayValue != nil else { throw OrcaRpcError.invalidResponse }
      applyBots(raw)
      if drivesSidebar {
        let missing = bots.lazy.filter { self.outline.chats[$0.id] == nil }.map(\.id)
        await refreshBotIndex(ids: changed?.union(missing))
      } else if wsClient == nil {
        await pollUnixBotStatuses()
      }
    } catch {
      guard refreshID == id, !Task.isCancelled else { return }
      botsError = "Couldn’t load bots"
      if selectedBotId != nil { logChatFailure(.bots, error) }
    }
  }

  private func applyBots(_ raw: JSONValue) {
    let snap = OrcaBotListSnapshot.parse(raw)
    applyCounts([
      "counts": raw["needsYou"] ?? .null, "at": raw["needsYouAt"] ?? .null,
      "staleInMs": raw["needsYouStaleInMs"] ?? .null
    ])
    if botsError != nil { botsError = nil }
    let previous = selectedBot
    if bots != snap.bots {
      let previousBots = Dictionary(bots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
      for bot in snap.bots
      where previousBots[bot.id]?.avatar != bot.avatar
        || previousBots[bot.id]?.avatarRevision != bot.avatarRevision
      {
        botAvatarData[bot.id] = nil
      }
      bots = snap.bots
      let live = Set(bots.map(\.id))
      for id in botAvatarData.keys where !live.contains(id) { botAvatarData[id] = nil }
      outline.reconcile(bots: bots)
    }
    if let previous, let current = selectedBot, previous.hostId != current.hostId {
      closeChatView()
    }
    if selectedBot?.paused == true {
      if creation != nil { creation = nil }
      if navigation.surface == .terminal { terminal.unbind() }
    }
    if bots.isEmpty, !needsYouCounts.isEmpty { needsYouCounts = [:] }
    resolveBotArtwork()
    if selectedBotId != nil, selectedBot == nil { closeChatView() }
  }

  @discardableResult
  func focusBot(_ bot: OrcaBot) -> Bool {
    guard connectionStatus.isConnected,
      bots.contains(where: {
        $0.id == bot.id && $0.hostId == bot.hostId && $0.folderWorkspaceId == bot.folderWorkspaceId
      })
    else { return false }
    prepareWorkspaceSelection()
    closeChatView()
    navigation.sidebar = .bots
    navigation.lastBot = bot.id
    selectedBotId = bot.id
    activeBotChats = outline.chats[bot.id] ?? []
    return true
  }

  /// Island shortcuts may jump straight to a chat. Outline disclosures
  /// only request lists, and never call this method.
  public func openBotChat(_ bot: OrcaBot, selecting requested: String? = nil, reveal: Bool = true) async {
    if reveal { outline.reveal(.bot(bot.id)) }
    if !workspaceSuspended, let current = activeSessionId, selectedBotId == bot.id,
      requested == nil || requested == current, creation == nil,
      navigation.sidebar == .bots
    {
      return
    }
    guard focusBot(bot), bot.hostId == "local" else { return }
    let selection = selectionID
    isLoadingChat = true
    defer { if selection == selectionID { isLoadingChat = false } }
    if (requested == nil && activeBotChats.isEmpty)
      || (requested != nil && !activeBotChats.contains(where: { $0.sessionID == requested }))
    {
      let rows = await loadBotChats(bot, replacing: true)
      guard selection == selectionID, !Task.isCancelled else { return }
      guard let rows else {
        lastErrorMessage = outline.issues[.bot(bot.id)] ?? "Chat list unavailable"
        return
      }
      activeBotChats = rows
    }
    if let requested {
      guard activeBotChats.contains(where: { $0.sessionID == requested }) else {
        lastErrorMessage = "Chat no longer available"
        return
      }
      await selectChat(sessionId: requested)
      return
    }
    let remembered = navigation.botSession[bot.id]
    let working = botRows.first { $0.bot.id == bot.id && $0.isActive }?.activeSessionId
    let preferred =
      activeBotChats.first { $0.sessionID == remembered }?.sessionID
      ?? activeBotChats.first { $0.sessionID == working }?.sessionID
      ?? activeBotChats.first(where: \.home)?.sessionID
      ?? activeBotChats.first { $0.id == bot.chatSessionId }?.sessionID ?? activeBotChats.first?.sessionID
    if let preferred { await selectChat(sessionId: preferred) }
  }

  private static func unsubscribe(_ ws: any OrcaStreamingRpcTransport, session: String, stream: String) async
  {
    await ws.cancelLocalStream(requestId: stream)
    _ = try? await ws.call(
      method: "agentSession.unsubscribe",
      params: ["sessionId": .string(session), "subscriptionId": .string(stream)], timeoutSeconds: 3
    )
  }

  public func suspendWorkspace() {
    workspaceSuspended = true
    terminal.unbind()
    stopChatObservation()
  }

  public func resumeWorkspace() async {
    guard workspaceSuspended else { return }
    workspaceSuspended = false
    guard connectionStatus.isConnected else { return }
    if let sid = activeSessionId {
      let selection = selectionID
      await reloadActiveChatHistory(sessionId: sid)
      if selection == selectionID, !Task.isCancelled { await subscribeActiveChat(sessionId: sid) }
    } else if let bot = selectedBot, !isLoadingChat {
      await openBotChat(bot)
    }
  }

  private func stopChatObservation() {
    releaseTranscript()
    creation = nil
    lastInstalledPage = nil
    batchWindow.reset()
    chatReady = false
    liveTurn = ChatLiveTurn()
    if !activeDraft.submitting { activeDraft.releaseDispatch() }
    activeDraft.followUps = nil
    activeDraft.followUpEpoch = nil
    activeDraft.pendingResponse = false
    pendingSubscription = nil
    selectionID = UUID()
    resetRequests()
    historyID = UUID()
    historyTask?.cancel()
    historyTask = nil
    olderTask?.cancel()
    olderTask = nil
    subscriptionTask?.cancel()
    subscriptionTask = nil
    if let stream = chatStreamId, let session = activeSessionId, let ws = wsClient {
      Task { await Self.unsubscribe(ws, session: session, stream: stream) }
    }
    chatStreamId = nil
    isLoadingChat = false
    isSendingMessage = false
  }

  private func retireChat() {
    stopChatObservation()
    if activeDraft.readingOffset != nil, activeDraft.history.head != nil {
      // Bound inactive chat memory. A page beyond this limit is available again on demand.
      activeDraft.history.saved = Array(chatItems.suffix(240))
      if chatItems.count > 240 {
        activeDraft.history = ChatHistoryWindow()
        activeDraft.readingOffset = nil
      }
    }
    activeSessionId = nil
    if !submissionProblems.isEmpty { submissionProblems.removeAll() }
    currentFence = 1
    chatItems = []
    lastErrorMessage = nil
  }

  public func closeChatView() {
    terminal.unbind()
    navigation.currentTabs = []
    navigation.terminalTab = nil
    navigation.terminalIssue = nil
    navigation.sessionIssue = nil
    retireChat()
    selectedBotId = nil
    activeBotChats = []
  }

  public func switchChat(sessionId: String) async {
    await selectChat(sessionId: sessionId)
  }

  func selectChat(sessionId: String) async {
    if navigation.sidebar == .projects {
      guard navigation.projectChats.contains(where: { $0.id == sessionId }) else { return }
    } else {
      guard selectedBot?.hostId == "local",
        activeBotChats.contains(where: { $0.sessionID == sessionId && !$0.closed })
      else { return }
    }
    terminal.unbind()
    navigation.terminalTab = nil
    navigation.terminalIssue = nil
    retireChat()
    let selection = selectionID
    rememberSession(sessionId)
    activeSessionId = sessionId
    isLoadingChat = true
    defer { if selection == selectionID { isLoadingChat = false } }
    await reloadActiveChatHistory(sessionId: sessionId)
    guard selection == selectionID, !Task.isCancelled else { return }
    if wsClient != nil { await subscribeActiveChat(sessionId: sessionId) }
  }

  public func startNewChatForSelectedBot() async {
    guard allowsWorkspaceActions, let bot = selectedBot else { return }
    let selection = selectionID

    do {
      let res = try await callRPC(method: "bots.session.start", params: ["botId": .string(bot.id)])
      guard selection == selectionID else { return }
      if let sid = res["sessionId"]?.stringValue {
        _ = await loadBotChats(bot, replacing: true)
        guard selection == selectionID else { return }
        if !activeBotChats.contains(where: { $0.sessionID == sid }) {
          activeBotChats.insert(
            .init(
              id: sid, title: "New Chat", lastActivityAt: 0, lastAsked: nil,
              lastSaid: nil, home: false, closed: false), at: 0)
        }
        outline.install(activeBotChats.filter { !$0.closed }, botID: bot.id)
        await selectChat(sessionId: sid)
      }
    } catch {
      guard selection == selectionID else { return }
      AppLogger.store.warning("startNewChatForSelectedBot failed")
      lastErrorMessage = error.localizedDescription
    }
  }

  private func blockStaleChat(_ issue: String) {
    if chatReady { chatReady = false }
    if historyProblem != issue { historyProblem = issue }
  }

  public func retryHistory(for draft: ChatDraft) async {
    guard canRetryHistory, draft === activeDraft, let session = activeSessionId,
      connectionStatus.isConnected, !workspaceSuspended, !isLoadingChat
    else { return }
    let selection = selectionID
    isLoadingChat = true
    defer { if selection == selectionID { isLoadingChat = false } }
    if workspaceGate == .botStatusUnavailable {
      await refreshBots()
      guard selection == selectionID, draft === activeDraft, allowsWorkspaceActions, !Task.isCancelled
      else { return }
    }
    legacyHistory = false
    historyRetries = true
    liveRetry.succeeded()
    await reloadActiveChatHistory(sessionId: session)
    guard selection == selectionID, !Task.isCancelled, historyProblem == nil, wsClient != nil,
      chatStreamId == nil
    else { return }
    await subscribeActiveChat(sessionId: session)
  }

  func reloadActiveChatHistory(sessionId: String) async {
    guard activeSessionId == sessionId, !workspaceSuspended, !Task.isCancelled else { return }
    historyTask?.cancel()
    let request = UUID()
    historyID = request
    let read = Task { [weak self] in
      guard let self, historyID == request, !Task.isCancelled else { return }
      await readActiveTail(sessionId: sessionId, request: request)
    }
    historyTask = read
    await withTaskCancellationHandler {
      await read.value
    } onCancel: {
      read.cancel()
    }
    if historyID == request { historyTask = nil }
  }

  private func readActiveTail(sessionId: String, request: UUID) async {
    if legacyHistory {
      await loadTranscript(sessionId: sessionId, request: request)
      return
    }
    do {
      let res = try await ForcasSignposts.measureAsync("history.read") {
        try await callRPC(
          method: "agentSession.history",
          params: [
            "sessionId": .string(sessionId),
            "direction": .string("tail"),
            "limit": .int(60)
          ]
        )
      }
      guard historyID == request, !Task.isCancelled else { return }
      guard let pageVal = res["page"],
        pageVal["sessionId"]?.stringValue == nil || pageVal["sessionId"]?.stringValue == sessionId
      else { throw OrcaRpcError.invalidResponse }
      let fallbackFence = currentFence
      let (page, items) = await Task.detached(priority: .userInitiated) {
        ForcasSignposts.measure("history.parse") {
          let parsed = OrcaHistoryPage.parse(pageVal, fallbackFence: fallbackFence)
          return (parsed, BotStatusReducer.sortChatItems(parsed.items))
        }
      }.value
      guard historyID == request, !Task.isCancelled else { return }
      currentFence = page.fence
      lastChatFailure = nil
      // Structured history is back. The chat leaves the read-only projection and can reply again.
      if transcriptOnly { transcriptOnly = false }
      if transcriptLimited { transcriptLimited = false }
      installChatPage(pageVal, items: items, polling: !isLoadingChat)
      if wsClient == nil {
        let status = BotStatusReducer.deriveStatusFromPage(
          sessionId: sessionId,
          workspaceId: selectedBot?.folderWorkspaceId ?? navigation.worktreeID?.worktree ?? "",
          agent: chatModelContext.agent ?? "", page: pageVal, items: items
        )
        if sessionStatuses[sessionId] != status,
          status.updatedAt >= (sessionStatuses[sessionId]?.updatedAt ?? 0) || !drivesSidebar
        {
          sessionStatuses[sessionId] = status
        }
      }
    } catch {
      guard historyID == request, !Task.isCancelled else { return }
      // Judge the typed refusal, never the generic code: a structured chat that is merely
      // unavailable must not pose as a read-only transcript. Never switch hosts or create a journal.
      let failure = ChatHistoryFailure(error)
      logChatFailure(.history, error)
      if failure.readsTranscript, chatStreamId == nil {
        legacyHistory = failure == .legacyMethod
        await loadTranscript(sessionId: sessionId, request: request)
        return
      }
      // A healthy live stream stays authoritative through one failed read. It ends if the link does.
      if failure == .transient, chatStreamId != nil, chatReady { return }
      if !failure.retries { historyRetries = false }
      blockStaleChat(failure.problem)
    }
  }

  private func releaseTranscript() {
    legacyHistory = false
    lastChatFailure = nil
    if historyProblem != nil { historyProblem = nil }
    historyRetries = true
    liveRetry.succeeded()
    if transcriptOnly { transcriptOnly = false }
    if transcriptLimited { transcriptLimited = false }
  }

  /// Reads the host's text projection over the interactive channel, which advertises the same
  /// audience Orca checks for `agent.read`.
  private func loadTranscript(sessionId: String, request: UUID) async {
    guard historyRetries, let client = transport else { return }
    do {
      let raw = try await client.call(
        method: "agent.read",
        params: [
          "id": .string("orca_session_id:" + sessionId), "limit": 60
        ], timeoutSeconds: 7)
      let page = try OrcaTranscript(raw, session: sessionId, expectingTerminal: false)
      guard historyID == request, !Task.isCancelled, activeSessionId == sessionId else { return }
      if !transcriptOnly { transcriptOnly = true }
      if transcriptLimited != page.limited { transcriptLimited = page.limited }
      installChatPage(["working": false, "actionablePromptIds": []], items: page.items, polling: false)
    } catch {
      guard historyID == request, !Task.isCancelled else { return }
      // Orca gates a chat's text projection exactly like its structured history.
      logChatFailure(.transcript, error)
      let failure = ChatHistoryFailure(error)
      let gone = ["agent_no_transcript", "agent_unknown"].contains((error as? OrcaRpcError)?.situation ?? "")
      if failure == .legacyMethod || !failure.retries || gone { historyRetries = false }
      if case .legacyHost = failure {
        blockStaleChat(failure.problem)
      } else {
        blockStaleChat("History unavailable. Check access in Orca.")
      }
    }
  }

  private func subscribeActiveChat(sessionId: String, wholeOnly: Bool = false) async {
    guard let ws = wsClient, activeSessionId == sessionId, chatStreamId == nil, !workspaceSuspended,
      pendingSubscription == nil
    else { return }
    if transcriptOnly {
      // The host has no live structured stream for this chat. Refreshes probe for one.
      pollChatFallback(sessionId: sessionId)
      return
    }
    let token = UUID()
    pendingSubscription = token
    defer { if pendingSubscription == token { pendingSubscription = nil } }
    let selection = selectionID
    let flags = wholeOnly ? nil : try? await modelService.capabilities(ws, epoch: connectionID)
    guard selectionID == selection, pendingSubscription == token, !Task.isCancelled else { return }
    var params: [String: JSONValue] = ["sessionId": .string(sessionId)]
    if let cursor = batchWindow.cursor, !cursor.epoch.isEmpty, cursor.sequence >= 0, !batchWindow.catchingUp {
      params["cursor"] = ["epoch": .string(cursor.epoch), "sequence": .int(Int64(cursor.sequence))]
    }
    if flags?.appends == true {
      params["capabilities"] =
        flags?.toolAppends == true ? ["textAppend": 1, "toolOutputAppend": 1] : ["textAppend": 1]
    }
    let (frames, sink) = AsyncStream.makeStream(
      of: OrcaRpcStreamFrame.self, bufferingPolicy: .bufferingOldest(128))
    do {
      let stream = try await ws.subscribe(
        method: "agentSession.subscribe", params: params
      ) { frame in
        if case .dropped = sink.yield(frame) { sink.finish() }
        if !frame.ok || frame.result?["type"]?.stringValue == "end" { sink.finish() }
      }
      guard selection == selectionID, chatStreamId == nil, !Task.isCancelled else {
        sink.finish()
        await Self.unsubscribe(ws, session: sessionId, stream: stream)
        return
      }
      chatStreamId = stream
      // A live stream replaces any refresh loop that was waiting for it.
      subscriptionTask?.cancel()
      subscriptionTask = Task { [weak self] in
        let opened = ContinuousClock.now
        var reader = OrcaLiveAppend(tools: flags?.toolAppends == true)
        var received = false
        var invalid = false
        for await frame in frames {
          guard let self, self.selectionID == selection, !Task.isCancelled else { return }
          if !frame.ok {
            self.logChatFailure(
              .subscribe,
              OrcaRpcError.rpcError(
                code: frame.errorCode ?? "unknown", message: "", refusal: frame.refusal))
          }
          guard frame.ok, let event = frame.result,
            event["sessionId"]?.stringValue.map({ $0 == sessionId }) != false,
            event["batch"]?["sessionId"]?.stringValue.map({ $0 == sessionId }) != false,
            event["page"]?["sessionId"]?.stringValue.map({ $0 == sessionId }) != false
          else { break }
          do {
            let result = try reader.read(event)
            self.handleChatStreamFrame(result, expectedSessionId: sessionId)
            received = true
          } catch {
            invalid = true
            break
          }
        }
        sink.finish()
        guard let self, self.selectionID == selection, !Task.isCancelled else { return }
        self.chatStreamId = nil
        await Self.unsubscribe(ws, session: sessionId, stream: stream)
        guard self.selectionID == selection, !Task.isCancelled else { return }
        if !wholeOnly, invalid || (!received && flags?.appends == true) {
          // The base is invalid, or an older endpoint rejected its own advertised
          // parameters. Start a new stream without deltas, once.
          self.batchWindow.reset()
          await self.subscribeActiveChat(sessionId: sessionId, wholeOnly: true)
        } else {
          // A stream that stayed up retries promptly. One that keeps ending backs off.
          if opened.duration(to: .now) > .seconds(30) { self.liveRetry.succeeded() }
          self.liveRetry.failed()
          await self.reloadActiveChatHistory(sessionId: sessionId)
          if self.selectionID == selection { self.pollChatFallback(sessionId: sessionId) }
        }
      }
    } catch {
      guard selection == selectionID, !Task.isCancelled else { return }
      logChatFailure(.subscribe, error)
      if !wholeOnly, flags?.appends == true {
        pendingSubscription = nil
        await subscribeActiveChat(sessionId: sessionId, wholeOnly: true)
      } else {
        liveRetry.failed()
        pollChatFallback(sessionId: sessionId)
      }
    }
  }

  /// Refreshes the chat while it has no live stream, and resumes the stream once structured
  /// history reads again. Nothing here is sticky: each tick probes structured history first.
  private func pollChatFallback(sessionId: String) {
    let selection = selectionID
    subscriptionTask?.cancel()
    subscriptionTask = Task { [weak self] in
      while !Task.isCancelled {
        let interval = self?.fallbackInterval ?? 1_500
        do {
          try await Task.sleep(
            for: .milliseconds(interval),
            tolerance: .milliseconds(max(25, interval / 8)))
        } catch { return }
        guard let self, self.selectionID == selection, self.historyRetries else { return }
        if self.isLoadingChat { continue }
        await self.reloadActiveChatHistory(sessionId: sessionId)
        guard self.selectionID == selection, !Task.isCancelled else { return }
        if self.canResumeLiveChat(sessionId), self.liveRetry.due() {
          await self.subscribeActiveChat(sessionId: sessionId)
          return
        }
      }
    }
  }

  private var fallbackInterval: Int {
    if transcriptOnly { return selectedBot?.paused == true ? 12_000 : 2_000 }
    if historyProblem != nil { return 5_000 }
    return isActiveSessionWorking || activeDraft.pendingResponse ? 220 : 1_500
  }

  private func canResumeLiveChat(_ sessionId: String) -> Bool {
    wsClient != nil && activeSessionId == sessionId && chatStreamId == nil && pendingSubscription == nil
      && !workspaceSuspended && !transcriptOnly && historyProblem == nil && chatReady
  }

  private func handleChatStreamFrame(_ result: JSONValue, expectedSessionId: String) {
    guard activeSessionId == expectedSessionId,
      result["sessionId"]?.stringValue == nil || result["sessionId"]?.stringValue == expectedSessionId,
      let type = result["type"]?.stringValue
    else { return }

    switch type {
    case "snapshot", "reset":
      if let fence = result["fence"]?.intValue { self.currentFence = fence }
      if let pageVal = result["page"],
        pageVal["sessionId"]?.stringValue == nil || pageVal["sessionId"]?.stringValue == expectedSessionId
      {
        let page = OrcaHistoryPage.parse(pageVal, fallbackFence: currentFence)
        currentFence = page.fence
        historyTask?.cancel()
        historyID = UUID()
        var snapshot = pageVal.objectValue ?? [:]
        for key in [
          "queuedMessages", "queuePause", "nextQueuedMessageId", "activity", "working", "actionablePromptIds",
          "latestTurn", "currentRequests"
        ] {
          if let field = result[key] { snapshot[key] = field }
        }
        installChatPage(.object(snapshot), items: BotStatusReducer.sortChatItems(page.items), polling: false)
      }

    case "batch":
      guard let batch = result["batch"],
        batch["sessionId"]?.stringValue.map({ $0 == expectedSessionId }) != false
      else { return }
      if let fence = result["fence"]?.intValue { self.currentFence = max(currentFence, fence) }
      // A live publication supersedes concurrent, older tail reads.
      historyTask?.cancel()
      historyID = UUID()
      stageBatch(result, batch: batch)

    default:
      break
    }
  }

  public func stopActiveTurn() async {
    let draft = activeDraft
    guard allowsChatActions, let sessionId = activeSessionId, !draft.stopping else { return }
    draft.stopping = true
    defer { draft.stopping = false }
    let epoch = connectionID
    completions.requestedStop(sessionId)

    let selection = selectionID
    let fingerprint = CanonicalFingerprint.payloadFingerprint(
      method: "agentSession.cancel",
      sessionId: sessionId,
      fields: [:]
    )
    let params: [String: JSONValue] = [
      "envelope": .object([
        "sessionId": .string(sessionId),
        "clientOperationId": .string(CanonicalFingerprint.makeOperationId()),
        "expectedRuntimeFence": .int(Int64(currentFence)),
        "payloadFingerprint": .string(fingerprint)
      ])
    ]
    do {
      _ = try await callRPC(method: "agentSession.cancel", params: params)
    } catch {
      if connectionID == epoch { completions.stopRefused(sessionId) }
      guard selection == selectionID else { return }
      AppLogger.store.warning("stopActiveTurn failed")
      lastErrorMessage = error.localizedDescription
    }
  }

  // MARK: - Transport Dispatch & Adaptive Polling

  func callRPC(
    method: String,
    params: [String: JSONValue]? = nil
  ) async throws -> JSONValue {
    guard let client = transport else { throw OrcaRpcError.closed }
    let result = try await client.call(method: method, params: params)
    if result["ok"]?.boolValue == false {
      // Turn outcomes carry a typed refusal beside `ok: false`. Keep it with the error.
      let error = result["error"]
      throw OrcaRpcError.rpcError(
        code: error?["code"]?.stringValue ?? "not_accepted",
        message: error?["message"]?.stringValue ?? "Orca rejected the operation.",
        refusal: OrcaRefusal(error: error) ?? OrcaRefusal(result["refusal"])
      )
    }
    return result
  }

  private func startAdaptiveUnixPolling() {
    pollingTask?.cancel()
    pollingTask = Task { [weak self] in
      var lastFullPoll = ContinuousClock.now
      var unchangedPolls = 0
      while !Task.isCancelled {
        let intervalMs: UInt64 = {
          guard let self else { return 2500 }
          if !self.workspaceSuspended, self.activeSessionId != nil {
            if self.isActiveSessionWorking || self.activeDraft.pendingResponse {
              // Stay responsive during active output, but ease off slightly when consecutive polls are identical.
              return unchangedPolls >= 4 ? 500 : (unchangedPolls >= 2 ? 340 : 220)
            }
            return 900
          }
          if !self.activeRows.isEmpty { return 1400 }
          return 3000
        }()
        try? await Task.sleep(
          for: .milliseconds(intervalMs),
          tolerance: .milliseconds(max(20, intervalMs / 8)))
        guard !Task.isCancelled, let self, self.wsClient == nil else { break }
        let beforeRecomputes = self.presentationRecomputeCount
        if lastFullPoll.duration(to: .now) < .seconds(3),
          !self.workspaceSuspended, let session = self.activeSessionId, !self.isLoadingChat,
          !self.isSendingMessage
        {
          await self.reloadActiveChatHistory(sessionId: session)
        } else {
          lastFullPoll = .now
          await self.pollUnixTick()
        }
        if self.presentationRecomputeCount == beforeRecomputes {
          unchangedPolls = min(unchangedPolls + 1, 8)
        } else {
          unchangedPolls = 0
        }
      }
    }
  }

  func pollUnixTick() async {
    guard let client = unixClient, wsClient == nil else { return }
    let epoch = connectionID
    do {
      let raw = try await client.call(method: "bots.list", timeoutSeconds: 5)
      guard connectionID == epoch, !Task.isCancelled else { return }
      guard raw["bots"]?.arrayValue != nil else { return }
      applyBots(raw)
      guard connectionID == epoch else { return }
      async let statuses: Void = pollUnixBotStatuses()
      if !workspaceSuspended, let sid = activeSessionId, !isLoadingChat, !isSendingMessage {
        await reloadActiveChatHistory(sessionId: sid)
      }
      await statuses
    } catch {
      guard connectionID == epoch, !Task.isCancelled else { return }
      invalidateTransport()
      connectionStatus = .offline("Lost connection to local Orca")
      scheduleDiscoveryRetry()
    }
  }

  private func pollUnixBotStatuses() async {
    guard let unix = unixClient, wsClient == nil else { return }
    let epoch = connectionID
    if drivesSidebar {
      async let projects: Void = reloadWorkspaces(metadata: false)
      await refreshBotIndex()
      await projects
      return
    }
    guard let listing = try? await unix.call(method: "agent.list", params: [:], timeoutSeconds: 5),
      let snapshot = OrcaAgentCatalog.statuses(in: listing),
      epoch == connectionID, !Task.isCancelled
    else { return }
    // agent.list is the complete set of open agent summaries. Missing rows are never
    // an invitation to fetch an unselected journal.
    var next = snapshot
    if !workspaceSuspended, let sid = activeSessionId, let detail = sessionStatuses[sid],
      detail.updatedAt >= (next[sid]?.updatedAt ?? 0)
    {
      next[sid] = detail
    }
    if sessionStatuses != next { sessionStatuses = next }
  }

  private func scheduleDiscoveryRetry() {
    reconnectTask?.cancel()
    let delay = reconnectBackoff.nextDelaySeconds()
    AppLogger.transport.info(
      "Scheduling reconnect attempt #\(reconnectBackoff.attempt) in \(String(format: "%.1f", delay))s"
    )
    reconnectTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(delay))
      guard !Task.isCancelled, let self else { return }
      if case .offline = self.connectionStatus {
        self.reconnectTask = nil
        await self.connectBestAvailable()
      }
    }
  }
}
