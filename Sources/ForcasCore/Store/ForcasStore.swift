import Combine
import Foundation
import OrcaProtocol
import os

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
}

/// Composition root coordinating `HostConnection`, `BotRoster`, `ChatSession`,
/// workspace navigation/outlines, port discovery, and terminal sessions.
@MainActor
public final class ForcasStore: ObservableObject {
  public let connection: HostConnection
  public let roster = BotRoster()
  public let chat = ChatSession()
  public let outline = WorkspaceOutline()
  /// The items of this host's Bots. Read only while something shows them.
  public private(set) lazy var botItems = BotItemsStore { [weak self] in await self?.itemsLink() }
  public let ports: PortOverview
  public let terminal = TerminalSession()
  public let avatarScope = UUID().uuidString

  public var connectionStatus: OrcaConnectionStatus {
    get { connection.status }
    set { connection.status = newValue }
  }
  public var bots: [OrcaBot] {
    get { roster.bots }
    set { roster.bots = newValue }
  }
  public var botAvatarData: [String: Data] {
    get { roster.botAvatarData }
    set { roster.botAvatarData = newValue }
  }
  public var needsYouCounts: [String: Int] {
    get { roster.needsYouCounts }
    set { roster.needsYouCounts = newValue }
  }
  public var sessionStatuses: [String: OrcaSessionStatus] {
    get { roster.sessionStatuses }
    set { roster.sessionStatuses = newValue }
  }
  public var completions: BotCompletionOrder {
    get { roster.completions }
    set { roster.completions = newValue }
  }
  @Published public var navigation = WorkspaceNavigation()
  public var hasSavedPairingCredential: Bool {
    get { connection.hasSavedPairingCredential }
    set { connection.hasSavedPairingCredential = newValue }
  }
  public var connectionID: UUID {
    get { connection.connectionID }
    set { connection.connectionID = newValue }
  }
  public var botsError: String? {
    get { roster.botsError }
    set { roster.botsError = newValue }
  }
  private var ownedDirectory: WorkspaceDirectory?
  private var registration: RegisteredRuntime?
  private var isAdditional = false
  var remoteIdentity: Data? {
    get { connection.remoteIdentity }
    set { connection.remoteIdentity = newValue }
  }
  public var directory: WorkspaceDirectory {
    if let ownedDirectory { return ownedDirectory }
    let directory = WorkspaceDirectory(primary: self)
    ownedDirectory = directory
    ports.directory = directory
    return directory
  }

  func makeAdditionalStore(_ registration: RegisteredRuntime?) -> ForcasStore {
    var backoff = connection.reconnectBackoff
    backoff.reset()
    let child = ForcasStore(
      credentialStore: SessionCredentials(), runtimeDiscoverer: runtimeDiscoverer,
      transportFactory: transportFactory, reconnectBackoff: backoff)
    child.connection.attemptLimit = connection.attemptLimit
    child.registration = registration
    child.isAdditional = true
    child.drivesSidebar = drivesSidebar
    child.drawsPastChats = drawsPastChats
    child.drawsAgentMenu = drawsAgentMenu
    child.workspaceSuspended = true
    return child
  }

  func replaceRegistration(_ next: RegisteredRuntime) {
    guard isAdditional, let current = registration, current.id == next.id,
      current.identity == next.identity, next.offer != nil
    else { return }
    connection.abandonAttempt()
    invalidateTransport()
    registration = next
    connection.accessRevoked = false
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
  public var transcriptOnly: Bool {
    get { chat.transcriptOnly }
    set { chat.transcriptOnly = newValue }
  }
  public var transcriptLimited: Bool {
    get { chat.transcriptLimited }
    set { chat.transcriptLimited = newValue }
  }
  private var historyRetries: Bool {
    get { chat.historyRetries }
    set { chat.historyRetries = newValue }
  }
  private var legacyHistory: Bool {
    get { chat.legacyHistory }
    set { chat.legacyHistory = newValue }
  }
  var lastChatFailure: String? {
    get { chat.lastChatFailure }
    set { chat.lastChatFailure = newValue }
  }
  var liveRetry: ChatLiveRetry {
    get { chat.liveRetry }
    set { chat.liveRetry = newValue }
  }
  private var connectedOffer: OrcaPairingOffer? {
    get { connection.connectedOffer }
    set { connection.connectedOffer = newValue }
  }
  func portTunnel(onFailure: @escaping @Sendable () -> Void) -> PairedPortTunnel? {
    connection.portTunnel(onFailure: onFailure)
  }
  func transferDial() -> (@MainActor () -> any OrcaStreamingRpcTransport)? {
    connection.transferDial(transportFactory)
  }
  /// What transfers and cached files know this host by. Nil for this Mac.
  var transferHost: String? { remoteIdentity?.base64EncodedString() }

  var chatRestriction: ChatRestriction? {
    workspaceGate ?? (guest?.record != nil ? .closedWorker : transcriptOnly ? .transcript : nil)
  }
  public var readOnlyReason: String? { chatRestriction?.message }
  public var canRetryHistory: Bool {
    switch workspaceGate {
    case .botStatusUnavailable: true
    case nil: (historyProblem != nil || transcriptOnly) && guest?.record == nil
    default: false
    }
  }
  var allowsWorkspaceActions: Bool {
    !workspaceSuspended && workspaceRestriction == nil && connectionStatus.isConnected
  }
  var allowsChatActions: Bool { allowsWorkspaceActions && readOnlyReason == nil && historyProblem == nil }
  public var runtimeIsLocal: Bool {
    get { connection.runtimeIsLocal }
    set { connection.runtimeIsLocal = newValue }
  }
  var localRuntimeID: String? { connection.localRuntimeID }
  var catalogRequest = UUID()
  var catalogIndex = WorktreeIndex()
  var projectMetadata: JSONValue?
  var repoMetadata: JSONValue?
  var drivesSidebar = false
  var catalogRefresh: Task<Void, Never>?
  var artwork = SidebarArtwork.shared
  var artworkTask: Task<Void, Never>?
  var repoArtworkTask: Task<Void, Never>?
  @Published var repoIcons: [String: OrcaProjectIcon] = [:]
  private var historyTask: Task<Void, Never>? {
    get { chat.historyTask }
    set { chat.historyTask = newValue }
  }
  var olderTask: Task<JSONValue, any Error>? {
    get { chat.olderTask }
    set { chat.olderTask = newValue }
  }
  private var attemptID: UUID {
    get { connection.attemptID }
    set { connection.attemptID = newValue }
  }
  private(set) var selectionID = UUID()
  @Published private(set) var workspaceSuspended = false
  private var pendingSubscription: UUID? {
    get { chat.pendingSubscription }
    set { chat.pendingSubscription = newValue }
  }
  private var historyID: UUID {
    get { chat.historyID }
    set { chat.historyID = newValue }
  }
  private var refreshID = UUID()
  private var candidate: (any OrcaStreamingRpcTransport)? {
    get { connection.candidate }
    set { connection.candidate = newValue }
  }
  private var startupTask: Task<Void, Never>? {
    get { connection.startupTask }
    set { connection.startupTask = newValue }
  }
  var currentIdentity: String? {
    get { connection.currentIdentity }
    set { connection.currentIdentity = newValue }
  }
  private var subscriptionTask: Task<Void, Never>? {
    get { chat.subscriptionTask }
    set { chat.subscriptionTask = newValue }
  }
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
  let modelService: ChatModelService
  var drafts: ChatDraftCache {
    get { chat.drafts }
    set { chat.drafts = newValue }
  }
  public var activeDraft: ChatDraft { chat.activeDraft }
  public var canEditModel: Bool {
    activeSessionId != nil && allowsChatActions && !isLoadingChat && !isSendingMessage
      && activeDraft.action == nil && !isActiveSessionWorking && !activeDraft.submitting
      && !activeDraft.pendingResponse && !waitingForAction && !activeDraft.stopping && chatReady
  }
  public var canSubmitDraft: Bool {
    replyActions.primary.map(canSubmit) ?? false
  }
  /// Only explicit forks, resumes and host-confirmed successors may redirect the companion selection.
  let chatRedirects = PassthroughSubject<(from: String, to: String), Never>()
  /// Something about the Workers of this host changed. It names the chat that dispatched them, if one did.
  let workersChanged = PassthroughSubject<String?, Never>()
  /// The host's list of projects changed. It does not say how, or whose clone it was.
  let repositoriesChanged = PassthroughSubject<Void, Never>()
  /// Set while a Worker's chat is on screen. It has no row, so no list can say that it is gone.
  @Published private(set) var guest: GuestChat?
  /// Set once the window can draw the panel of `/resume`. Until then no menu offers it.
  public var drawsPastChats = false
  /// Set once the composer shows which Agent comes next. Until then every message names the chat's own
  /// Agent, whatever another client staged.
  public var drawsAgentMenu = false
  @Published var hostAgents: HostAgents?
  var pastChatScans = PastChatScans()
  public var activeSessionId: String? {
    get { chat.activeSessionId }
    set { chat.activeSessionId = newValue }
  }
  @Published public var activeBotChats: [OrcaBotChatRow] = []
  @Published var verifiedTabAgent:
    (selection: UUID, folder: OrcaWorkspace.Key, session: String, agent: String)?
  public var chatItems: [OrcaChatItem] {
    get { chat.chatItems }
    set { chat.chatItems = newValue }
  }
  public var presentedRows: [ChatPresentation.Row] { chat.presentedRows }
  public var segments: [ActivitySegment] { chat.segments(compacting: compacting) }
  var lastInstalledPage: ChatPageFingerprint? {
    get { chat.lastInstalledPage }
    set { chat.lastInstalledPage = newValue }
  }
  var installingChatPage: Bool {
    get { chat.installingChatPage }
    set { chat.installingChatPage = newValue }
  }
  var presentationRecomputeCount: Int { chat.presentationRecomputeCount }

  func withBatchedPresentation(_ body: () -> Void) {
    chat.withBatchedPresentation(body)
  }

  func schedulePresentedRowsUpdate() {
    chat.schedulePresentedRowsUpdate()
  }

  func updatePresentedRows() {
    chat.updatePresentedRows()
  }

  public var liveTurn: ChatLiveTurn {
    get { chat.liveTurn }
    set { chat.liveTurn = newValue }
  }
  public var submissionProblems: [String: String] {
    get { chat.submissionProblems }
    set { chat.submissionProblems = newValue }
  }
  var batchWindow: ChatBatchWindow {
    get { chat.batchWindow }
    set { chat.batchWindow = newValue }
  }
  var promptLocks: Set<PromptKey> {
    get { chat.promptLocks }
    set { chat.promptLocks = newValue }
  }
  var seenUnavailable: UUID? {
    get { chat.seenUnavailable }
    set { chat.seenUnavailable = newValue }
  }
  var seenInFlight: Set<String> {
    get { chat.seenInFlight }
    set { chat.seenInFlight = newValue }
  }
  var requestsTask: Task<Void, Never>? {
    get { chat.requestsTask }
    set { chat.requestsTask = newValue }
  }
  var requests: ChatRequests {
    get { chat.requests }
    set { chat.requests = newValue }
  }
  public var chatReady: Bool {
    get { chat.chatReady }
    set { chat.chatReady = newValue }
  }
  public var historyProblem: String? {
    get { chat.historyProblem }
    set { chat.historyProblem = newValue }
  }
  public var isLoadingChat: Bool {
    get { chat.isLoadingChat }
    set { chat.isLoadingChat = newValue }
  }
  public var isSendingMessage: Bool {
    get { chat.isSendingMessage }
    set { chat.isSendingMessage = newValue }
  }
  public var lastErrorMessage: String? {
    get { activeDraft.sendError ?? connection.lastErrorMessage }
    set {
      activeDraft.sendError = nil
      connection.lastErrorMessage = newValue
    }
  }
  public var isStartingServe: Bool {
    get { connection.isStartingServe }
    set { connection.isStartingServe = newValue }
  }

  private let credentialStore: any CredentialStoring
  private let runtimeDiscoverer: any LocalRuntimeDiscovering
  private let transportFactory: any OrcaTransportCreating
  private let serveManager: any ServeProcessManaging

  private var unixClient: (any OrcaUnaryRpcTransport)? {
    get { connection.unixClient }
    set { connection.unixClient = newValue }
  }
  var wsClient: (any OrcaStreamingRpcTransport)? {
    get { connection.wsClient }
    set { connection.wsClient = newValue }
  }
  var transport: (any OrcaUnaryRpcTransport)? { connection.transport }
  private var currentRuntimeId: String? {
    get { connection.currentRuntimeId }
    set { connection.currentRuntimeId = newValue }
  }
  var currentFence: Int {
    get { connection.currentFence }
    set {
      if newValue != connection.currentFence, chatReady, let id = activeSessionId {
        activeDraft.runtimeRevision &+= 1
        if sessionStatuses[id]?.runtime?.fence != newValue { sessionStatuses[id]?.runtime = nil }
      }
      connection.currentFence = newValue
    }
  }

  private enum LiveFeed: String, Sendable, CaseIterable {
    case completions = "agentSession.subscribeTurnCompletions"
    case status = "agentSession.subscribeStatus"
    case events = "runtime.clientEvents.subscribe"
  }

  var usesCompletionFeed: Bool {
    get { roster.usesCompletionFeed }
    set { roster.usesCompletionFeed = newValue }
  }
  private var liveFeedTask: Task<Void, Never>? {
    get { connection.liveFeedTask }
    set { connection.liveFeedTask = newValue }
  }
  private var chatStreamId: String? {
    get { chat.chatStreamId }
    set { chat.chatStreamId = newValue }
  }
  private var pollingTask: Task<Void, Never>? {
    get { connection.pollingTask }
    set { connection.pollingTask = newValue }
  }

  public init(
    credentialStore: any CredentialStoring = FileCredentialStore(),
    runtimeDiscoverer: any LocalRuntimeDiscovering = SystemLocalRuntimeDiscoverer(),
    transportFactory: any OrcaTransportCreating = LiveOrcaTransportFactory(),
    serveManager: any ServeProcessManaging = ServeProcessManager(),
    portInventory: (any PortInventoryReading)? = nil,
    reconnectBackoff: ReconnectBackoff = ReconnectBackoff()
  ) {
    let connection = HostConnection(reconnectBackoff: reconnectBackoff)
    self.connection = connection
    self.modelService = ChatModelService(hosts: connection.capabilityCache)
    self.credentialStore = credentialStore
    self.runtimeDiscoverer = runtimeDiscoverer
    self.transportFactory = transportFactory
    self.serveManager = serveManager
    self.ports = PortOverview(
      reader: portInventory ?? LocalPortInventory(discoverer: runtimeDiscoverer, factory: transportFactory))
    self.chat.presentationContext = { [weak self] in
      guard let self else { return (1, false) }
      return (self.connection.currentFence, self.selectedBotId != nil)
    }
  }

  // MARK: - Computed Views

  public var selectedBot: OrcaBot? {
    guard let id = selectedBotId else { return nil }
    return bots.first(where: { $0.id == id })
  }

  public var botRows: [BotIslandRow] {
    roster.rankedRows(
      outline: outline,
      drivesSidebar: drivesSidebar,
      sidebarStatus: { [weak self] row, workspace in
        self?.sidebarStatus(row, workspace: workspace)
          ?? OrcaSessionStatus(
            sessionId: row.sessionID, workspaceId: workspace, agent: "", status: .idle,
            updatedAt: row.lastActivityAt)
      }
    )
  }

  public var activeRows: [BotIslandRow] { botRows.filter(\.isActive) }
  public var workingRows: [BotIslandRow] { botRows.filter { $0.status == .working } }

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
    outline.invalidate(keepingRows: registration != nil)
    chat.clearTransientForDisconnect()
    ports.setLocalSession(nil)
    terminal.unbind()
    connection.invalidateTransports()
    selectionID = UUID()
    resetRequests()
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
    roster.invalidateTransient()
    botItems.disconnected()
    navigation.loading = false
  }

  /// Orca takes whoever uses its local socket for an Agent, and an Agent may not read the owner's items.
  private func itemsLink() async -> BotItemsStore.Link? {
    guard let client = wsClient else { return nil }
    let epoch = connectionID
    guard let capabilities = try? await connection.readCapabilities(), epoch == connectionID else {
      return nil
    }
    return .init(
      client: client, access: BotItemAccess(capabilities, paired: true),
      supportsBotScope: capabilities.has(.sharedBotWorkspaces))
  }

  private func beginConnection() -> UUID {
    connection.beginAttempt()
  }

  private func adopt(identity: String) {
    if currentIdentity != identity {
      closeChatView()
      chat.resetDrafts()
      outline.invalidate(reset: true)
      navigation = WorkspaceNavigation()
      repoIcons = [:]
      roster.resetForIdentityChange()
      botItems.forget()
    }
    currentIdentity = identity
  }

  public func stop() {
    ownedDirectory?.stop()
    connection.stopAll()
    invalidateTransport()
    closeChatView()
    chat.resetDrafts()
    // A runtime launched from Settings may now own other clients and jobs.
    // Closing this client must never terminate the shared Orca process.
    AppLogger.store.info("ForcasStore stopped")
  }

  private nonisolated static func discover(using discoverer: any LocalRuntimeDiscovering) async
    -> DiscoveredLocalRuntime?
  {
    discoverer.discoverLocal()
  }

  public func connectBestAvailable() async { await connect(automatic: false) }

  private func connect(automatic: Bool) async {
    // A task cancelled before it ran must not drop a live session or revive a stopped store.
    guard !Task.isCancelled else { return }
    let attempt = connection.beginAttempt(automatic: automatic)
    defer { settle(attempt) }
    invalidateTransport()
    if let registration {
      connectionStatus = .connecting("Connecting…")
      do {
        guard let offer = registration.offer else { throw OrcaRpcError.invalidResponse }
        try await connectWebSocket(offer: offer, persist: false, attempt: attempt)
      } catch {
        if attempt == attemptID {
          AppLogger.transport.warning("Paired host unavailable (\(Self.failureKind(error)))")
        }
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
        connection.resetBackoff()
        lastErrorMessage = nil
        // Reconnecting to the same runtime keeps the Bot selection without going through select().
        // Restore its temporary owner connection before the transcript can request items again.
        if selectedBotId != nil {
          await upgradeLocalToLiveStream(client, persist: false, attempt: attempt)
          guard attempt == attemptID, wsClient == nil, !Task.isCancelled else { return }
          await botItems.prepare()
        }
        await refreshBots()
        guard attempt == attemptID, wsClient == nil, unixClient != nil else { return }
        await readFollowUpPreferences(on: client)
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
  }

  /// Every attempt that is still current ends either live, or offline with a retry on its timer.
  /// Cancelling the task that ran it is no exception: nobody else would ask this host again.
  private func settle(_ attempt: UUID) {
    guard connection.endAttempt(attempt), !connectionStatus.isConnected else { return }
    if case .connecting = connectionStatus {
      connectionStatus = .offline(
        registration == nil ? "No running Orca or `orca serve` found" : "Paired host unavailable")
    }
    if connection.reconnectTask == nil { scheduleDiscoveryRetry() }
  }

  /// Enough to tell a dead tunnel from a refused pairing, without the address, token or reply.
  private static func failureKind(_ error: any Error) -> String {
    switch error {
    case is CancellationError: return "cancelled"
    case OrcaRpcError.timeout: return "timeout"
    case OrcaRpcError.closed: return "closed"
    case OrcaRpcError.notSent: return "not_sent"
    case OrcaRpcError.rpcError(let code, _, _): return code
    case let error as URLError: return "network \(error.code.rawValue)"
    default: return String(describing: type(of: error))
    }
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
      defer { settle(attempt) }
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
    defer { settle(attempt) }
    await upgradeLocalToLiveStream(unix, persist: persist, attempt: attempt)
  }

  private func upgradeLocalToLiveStream(
    _ unix: any OrcaUnaryRpcTransport, persist: Bool, attempt: UUID
  ) async {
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
      if connection.reconnectTask == nil { scheduleDiscoveryRetry() }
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
    AppLogger.credentials.info("Cleared saved pairing credential")
    if let ws = wsClient {
      await ws.disconnect()
      wsClient = nil
    }
    await connectBestAvailable()
  }

  // MARK: - WebSocket Setup & Subscriptions

  private func connectWebSocket(offer: OrcaPairingOffer, persist: Bool, attempt: UUID) async throws {
    let local = registration == nil ? await Self.discover(using: runtimeDiscoverer) : nil
    guard attempt == attemptID, !Task.isCancelled else { throw CancellationError() }
    let client = transportFactory.makeWebSocketClient(offer: offer)
    let epoch = UUID()
    let failed = OSAllocatedUnfairLock(initialState: false)
    candidate = client
    await client.setStateHandler { [weak self] state in
      guard case .failed = state else { return }
      failed.withLock { $0 = true }
      Task { @MainActor [weak self] in
        guard let self, epoch == self.connectionID else { return }
        self.dropTransport("Orca disconnected")
      }
    }
    let status: JSONValue
    do {
      try await client.connect()
      status = try await client.call(method: "status.get", params: ["probe": .bool(true)], timeoutSeconds: 5)
      guard attempt == attemptID, !Task.isCancelled else { throw CancellationError() }
      // The handler ignores a socket that is not current yet, so ask before it becomes current.
      guard !failed.withLock({ $0 }) else { throw OrcaRpcError.closed }
    } catch {
      if attempt == attemptID {
        candidate = nil
        connection.accessRevoked = HostAvailability.isRevoked(error)
      }
      await client.disconnect()
      throw error
    }
    candidate = nil
    connection.accessRevoked = false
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
    connection.resetBackoff()
    lastErrorMessage = nil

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
    async let preferences: Void = readFollowUpPreferences(on: client)
    async let feeds: Void = subscribeLiveFeeds()
    await refreshBots()
    _ = await (feeds, preferences)
    guard connectionID == epoch else { return }
    // Notices arrive from here on, so nothing falls between this read and the next one.
    botItems.connected()
    if isAdditional && !drivesSidebar { await reloadWorkspaces() }
    guard connectionID == epoch else { return }
    if !workspaceSuspended, let sessionId = activeSessionId, chatStreamId == nil {
      let selection = selectionID
      await reloadActiveChatHistory(sessionId: sessionId)
      guard selection == selectionID else { return }
      await subscribeActiveChat(sessionId: sessionId)
    }
  }

  /// Clear the failed transport *before* discovery. Otherwise callRPC and the poll loop keep
  /// choosing it after a failed retry, even if the Unix probe succeeded.
  private func dropTransport(_ reason: String) {
    invalidateTransport()
    connectionStatus = .offline(reason)
    scheduleDiscoveryRetry()
  }

  /// A socket can outlive its peer while this Mac sleeps. Any answer proves the host is there.
  /// Silence drops the socket now instead of when its heartbeat gives up.
  func verifyConnection() async {
    guard let client = wsClient else { return }
    let epoch = connectionID
    do {
      _ = try await client.call(method: "status.get", params: ["probe": .bool(true)], timeoutSeconds: 5)
    } catch {
      if case OrcaRpcError.rpcError = error { return }
      guard epoch == connectionID, !Task.isCancelled else { return }
      dropTransport("Orca disconnected")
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
      self.dropTransport("Orca stream interrupted")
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
    roster.handleCompletionFrame(frame)
  }

  private func handleStatusStreamFrame(_ frame: OrcaRpcStreamFrame) {
    let previous = activeSessionStatus
    let outcome = roster.applyStatusFrame(
      frame, outline: outline, drivesSidebar: drivesSidebar,
      active: chatReady ? activeSessionId.map { ($0, currentFence) } : nil)
    updateNavigationNames(outcome.conversationNames)
    runtimeChanged(from: previous)
    if outcome.removedSessions {
      if !outcome.affectedBotIDs.isEmpty { scheduleBotRefresh(ids: outcome.affectedBotIDs) }
      if drivesSidebar { scheduleCatalogRefresh(metadata: false) }
    }
  }

  /// Treat the confirmed write like a name push, including on a Unix-only connection.
  func applyConversationNames(_ names: [String: String]) {
    for (id, name) in names where sessionStatuses[id] != nil && sessionStatuses[id]?.conversationName != name
    {
      sessionStatuses[id]?.conversationName = name
    }
    outline.applyConversationNames(names)
    updateNavigationNames(names)
  }

  private func updateNavigationNames(_ names: [String: String]) {
    guard !names.isEmpty else { return }
    let chats = WorkspaceTitles.applying(names, to: activeBotChats)
    if chats != activeBotChats { activeBotChats = chats }
    var updated = navigation
    updated.currentTabs = WorkspaceTitles.applying(names, to: navigation.currentTabs)
    updated.catalog?.applyConversationNames(names)
    if let previous = navigation.catalog, updated.catalog != previous {
      outline.rememberSummaryNames(names, in: previous)
      scheduleCatalogRefresh(metadata: false)
    }
    if navigation != updated { navigation = updated }
  }

  private func handleClientEventFrame(_ frame: OrcaRpcStreamFrame) {
    guard frame.ok, let type = frame.result?["type"]?.stringValue else { return }
    if let event = frame.result { connection.followUpPreferences.receive(event) }
    if runtimeIsLocal {
      switch type {
      case "ready" where frame.result?["snapshot"]?["sshStates"]?.arrayValue != nil,
        "sshStateChanged", "relayHostsChanged":
        ports.sourceChanged()
      default: break
      }
    }
    if type == "reposChanged" { repositoriesChanged.send() }
    if type == "agentOrchestrationChanged" || type == "orchestrationSessionWorkersChanged" {
      workersChanged.send(frame.result?["sessionId"]?.stringValue)
    }
    if type == "orchestrationSessionWorkersChanged", let session = frame.result?["sessionId"]?.stringValue {
      if session == activeSessionId { chat.workerFeeds?.sessionWorkers.refresh() }
      var affected = Set(
        outline.chats.compactMap { bot, rows in
          rows.contains(where: { $0.sessionID == session }) ? bot : nil
        })
      if let bot = selectedBotId, activeBotChats.contains(where: { $0.sessionID == session }) {
        affected.insert(bot)
      }
      if !affected.isEmpty { scheduleBotRefresh(ids: Array(affected)) }
    } else if type == "botsChanged" || type == "botItemsChanged" {
      if let event = frame.result {
        let change = OrcaBotChange(event)
        chat.workerFeeds?.questions.changed(change)
        botItems.changed(change)
      }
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
    roster.scheduleRefresh(ids: ids) { [weak self] changed in
      await self?.refreshBots(changed: changed)
    }
  }

  private func applyCounts(_ value: JSONValue) {
    roster.applyCounts(value) { [weak self] in
      await self?.refreshBots(changed: [])
    }
  }

  // MARK: - Bot & Chat RPC Actions

  public func refreshBots() async { await refreshBots(changed: nil) }

  /// A list request started before this write must not bring back the previous picture or Bot.
  func installBotPicture(_ bot: OrcaBot, data: Data?) {
    guard
      let index = bots.firstIndex(where: {
        $0.id == bot.id && $0.hostId == bot.hostId && $0.folderWorkspaceId == bot.folderWorkspaceId
      })
    else { return }
    refreshID = UUID()
    bots[index] = bot
    botAvatarData[bot.id] = data
    if data == nil { resolveBotArtwork() }
  }

  func forgetBot(_ bot: OrcaBot, sessions: Set<String>) {
    refreshID = UUID()
    if selectedBotId == bot.id { closeChatView() }
    drafts.forget(bot: bot.id, sessions: sessions)
    navigation.botSession[bot.id] = nil
    botItems.forget(bot: bot.id)
    bots.removeAll { $0.id == bot.id }
    botAvatarData[bot.id] = nil
    needsYouCounts[bot.id] = nil
    sessionStatuses = sessionStatuses.filter { !sessions.contains($0.key) }
    outline.reconcile(bots: bots)
    scheduleCatalogRefresh(metadata: false)
  }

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
    let previous = selectedBot
    roster.applyBotListSnapshot(raw, outline: outline) { [weak self] in
      await self?.refreshBots(changed: [])
    }
    if let previous, let current = selectedBot, previous.hostId != current.hostId {
      closeChatView()
    }
    if selectedBot?.paused == true {
      if creation != nil { creation = nil }
      if navigation.surface == .terminal { terminal.unbind() }
    }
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
    creation = nil
    selectionID = UUID()
    resetRequests()
    let ws = wsClient
    chat.stopObservation { session, stream in
      guard let ws else { return }
      Task { await Self.unsubscribe(ws, session: session, stream: stream) }
    }
  }

  private func retireChat(replacingWith next: String? = nil) {
    stopChatObservation()
    guest = nil
    chat.retire(replacingWith: next) { [weak self] in self?.currentFence = 1 }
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

  func selectChat(sessionId: String, tail: ChatTail? = nil) async {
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
    retireChat(replacingWith: tail == nil ? nil : sessionId)
    rememberSession(sessionId)
    await showChat(sessionId, tail: tail)
  }

  /// Opens a Worker's chat, or what is left of it. The chat that dispatched it keeps its draft.
  func visit(_ chat: GuestChat, tail: ChatTail? = nil) async {
    prepareWorkspaceSelection()
    closeChatView()
    guest = chat
    await showChat(chat.session, tail: tail)
  }

  private func showChat(_ sessionId: String, tail: ChatTail?) async {
    let selection = selectionID
    activeSessionId = sessionId
    isLoadingChat = true
    defer { if selection == selectionID { isLoadingChat = false } }
    if let tail {
      currentFence = tail.fence
      installChatPage(tail.raw, items: tail.items, polling: false)
      settleLostAnswer(in: sessionId)
    } else {
      await reloadActiveChatHistory(sessionId: sessionId)
    }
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
    chat.blockStale(issue)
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

  struct ChatTail: Sendable {
    let raw: JSONValue
    let fence: Int
    let items: [OrcaChatItem]
  }

  /// A resume can read the new chat before retiring the current chat and its live stream.
  func readChatTail(_ sessionId: String) async throws -> ChatTail {
    let res = try await ForcasSignposts.measureAsync("history.read") {
      try await callRPC(
        method: "agentSession.history",
        params: ["sessionId": .string(sessionId), "direction": "tail", "limit": 60])
    }
    try Task.checkCancellation()
    guard res["ok"] != false, let raw = res["page"], raw.objectValue != nil,
      raw["sessionId"] == nil || raw["sessionId"] == .string(sessionId)
    else { throw OrcaRpcError.invalidResponse }
    // A live update may have advanced this chat's fence during the read. Never carry it to another chat.
    let fallbackFence = activeSessionId == sessionId ? currentFence : 1
    return await Task.detached(priority: .userInitiated) {
      ForcasSignposts.measure("history.parse") {
        let page = OrcaHistoryPage.parse(raw, fallbackFence: fallbackFence)
        return ChatTail(raw: raw, fence: page.fence, items: BotStatusReducer.sortChatItems(page.items))
      }
    }.value
  }

  private func readActiveTail(sessionId: String, request: UUID) async {
    if let record = guest?.record {
      transcriptOnly = true
      installChatPage(["working": false, "actionablePromptIds": []], items: record, polling: false)
      return
    }
    if legacyHistory {
      await loadTranscript(sessionId: sessionId, request: request)
      return
    }
    do {
      let tail = try await readChatTail(sessionId)
      guard historyID == request, !Task.isCancelled else { return }
      let pageVal = tail.raw
      let items = tail.items
      currentFence = tail.fence
      lastChatFailure = nil
      // Structured history is back. The chat leaves the read-only projection and can reply again.
      if transcriptOnly { transcriptOnly = false }
      if transcriptLimited { transcriptLimited = false }
      installChatPage(pageVal, items: items, polling: !isLoadingChat)
      settleLostAnswer(in: sessionId)
      if wsClient == nil {
        var status = BotStatusReducer.deriveStatusFromPage(
          sessionId: sessionId,
          workspaceId: selectedBot?.folderWorkspaceId ?? navigation.worktreeID?.worktree ?? "",
          agent: chatModelContext.agent ?? "", page: pageVal, items: items
        )
        // The page names no Agent. Keep what the host's own listing said about this chat.
        status.publishedAgent = sessionStatuses[sessionId]?.publishedAgent
        status.stagedPick = sessionStatuses[sessionId]?.stagedPick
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
      pendingSubscription == nil, guest?.record == nil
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
      activeDraft.contextLedger.withdraw()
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
    return expectsReply ? 220 : 1_500
  }

  private func canResumeLiveChat(_ sessionId: String) -> Bool {
    wsClient != nil && activeSessionId == sessionId && chatStreamId == nil && pendingSubscription == nil
      && !workspaceSuspended && !transcriptOnly && historyProblem == nil && chatReady
  }

  func handleChatStreamFrame(_ result: JSONValue, expectedSessionId: String) {
    guard activeSessionId == expectedSessionId,
      result["sessionId"]?.stringValue == nil || result["sessionId"]?.stringValue == expectedSessionId,
      let type = result["type"]?.stringValue
    else { return }
    applyCommands(result)

    switch type {
    case "snapshot", "reset":
      if let fence = result["fence"]?.intValue { self.currentFence = fence }
      if type == "reset" { activeDraft.contextLedger.withdraw() }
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
          "latestTurn", "currentRequests", "backgroundTasks", "subagentRoster"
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
    // Invalidate reads even if cancel finishes before a new fence is published.
    draft.runtimeRevision &+= 1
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
    try await connection.callRPC(method: method, params: params)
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
            if self.expectsReply {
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
      dropTransport("Lost connection to local Orca")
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
    roster.applyUnixAgentStatuses(
      snapshot, activeSessionId: activeSessionId, suspended: workspaceSuspended)
  }

  private func scheduleDiscoveryRetry() {
    connection.scheduleReconnect { [weak self] in
      await self?.connect(automatic: true)
    }
  }
}
