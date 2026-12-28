import Combine
import CoreGraphics
import Foundation
import OrcaProtocol

/// Routes window-independent intents to the owning runtime. A late async result may update its
/// own source, but must never take over a newer selection or clear a newer pending group.
@MainActor
public final class CompanionStore: ObservableObject {
  public let primary: ForcasStore
  public let directory: WorkspaceDirectory
  public let subscriptions: SubscriptionCenter
  public let fleet = FleetWorkerCenter()
  public let files = WorkspaceExplorer()
  /// Uploads and downloads. They go on when another chat, project or file is opened.
  public let transfers: FileTransferStore
  public let forwards: PortForwardCenter
  let preferences: any PreferencesStoring
  @Published public internal(set) var snapshot = CompanionSnapshot()
  @Published public internal(set) var mode: CompanionMode = .bots
  @Published public internal(set) var selection: CompanionTarget?
  @Published public internal(set) var collapsed = Set<CompanionTarget>()
  @Published public internal(set) var retention: GroupRetention
  /// The main window owns these choices even when the notch or the small panel is on screen.
  @Published public internal(set) var minimal: Bool
  @Published public internal(set) var showingFiles = false
  @Published public internal(set) var sidebarWidth: CGFloat
  @Published public internal(set) var drawerWidth: CGFloat
  @Published public internal(set) var busy = false
  @Published public var error: String? {
    didSet { failedLink = nil }
  }
  public internal(set) var failedLink: URL?
  @Published public internal(set) var onlineRevision = 0
  @Published public private(set) var visible = true
  public private(set) var showsPanel = false
  /// The small panel can show a session without displaying either of the window's sidebars.
  public var drawerVisible: Bool { visible && !showsPanel && showingFiles }
  /// The page of the notch's slot that the person turned to.
  @Published public private(set) var slotPage: SlotPage
  /// Where the person put the notch. Nil until it was moved for the first time.
  @Published public private(set) var notchPlace: DockPlacement?
  /// The panel's content size, independent of the main window and the current display.
  public private(set) var panelSize = DockMetrics.panelSize
  private static let panelSizeKey = "notch.panelSize"
  /// The host whose chat or terminal is on screen. For a Worker that can be another one than its parent's.
  public var session: ForcasStore { directory.active?.session ?? primary }
  /// A Worker in place of the selected chat. `selection` stays on that chat.
  @Published public internal(set) var workerView: WorkerView?
  /// The Worker being found or resumed. The chat stays on screen meanwhile.
  @Published public internal(set) var openingWorker: WorkerLink?
  /// Set for six seconds after something was closed.
  @Published public internal(set) var closedChat: ClosedChat?
  var noticeTime: Duration = .seconds(6)
  var setupPause: Duration = .seconds(1)
  var noticeTask: Task<Void, Never>?
  /// Clones that run, failed, or lost their answer. They outlast the form that started them.
  @Published public internal(set) var clones: [ProjectClone] = []
  /// Something new is being started. The rest of the app stays usable, because a worktree can take minutes.
  @Published public internal(set) var isStarting = false
  @Published public internal(set) var workerClosing: WorkerClosingFeed?
  @Published var parentWorkers: WorkerRosterFeed?
  var workerRequest: UUID?
  public var group: CompanionGroup? { selection.flatMap(snapshot.parent) }
  public var selected: CompanionRow? { snapshot.row(selection) }
  public var source: WorkspaceSource? { directory.active }
  public var hosts: [CompanionHost] { snapshot.hosts }
  public var groups: [CompanionGroup] { snapshot.groups(mode) }
  public var retainedContext: CompanionTarget? {
    guard let selection, !selection.isLeaf, let key = selection.groupKey, retention.retained == key
    else { return nil }
    return selection
  }
  var previous: [CompanionMode: CompanionTarget] = [:]
  var catalogBranches: [CompanionTarget: [CompanionBranch]] = [:]
  var order: SidebarOrder
  var reads = ReadMarkers()
  public internal(set) var stickyMemory = StickyDockMemory()
  var latestBotSignals: [StickyDockMemory.BotGroupSignal] = []
  var aliases: [SSHHost] = []
  var directAliases: [SSHHost] = []
  var targets: [String: [OrcaHostSummary]] = [:]
  var inventories: [String: [OrcaTerminal]] = [:]
  var commandInfo: [String: TerminalForeground] = [:]
  var sshSessions: [String: String] = [:]
  var sshMonitors: [String: SSHForegroundMonitor] = [:]
  var prepareSSHControl: @Sendable (String) async -> TerminalSSHControl? = SSHForegroundProbe.prepare
  var readSSHForeground: SSHForegroundMonitor.Reader = SSHForegroundProbe.read
  let sshLinks: SSHSessionLinks
  /// Who has which project. Asking every host's catalog again for each line of a form would take too long.
  var projectHosts: [WorkspaceProjectGroup.ID: [LaunchHost]] = [:]
  let launches: LaunchMemory
  let launchCache = LaunchCache()
  var tabTask: Task<Void, Never>?
  var validationTask: Task<Bool, Never>?
  var routeID = UUID() {
    didSet {
      tabTask?.cancel()
      tabTask = nil
      validationTask?.cancel()
      validationTask = nil
    }
  }
  var inventoryEpochs: [String: UUID] = [:]
  var inventoryTickets: [String: UUID] = [:]
  @Published var terminalSelection: OrcaTerminal?
  let scheduler = CompanionScheduler()
  private var sourceObservers: [AnyCancellable] = []
  private var observers: [AnyCancellable] = []
  private var observedSources: [String: ObjectIdentifier] = [:]
  private var observedEpochs: [String: UUID] = [:]
  private var pending: Task<Void, Never>?
  private var indexTasks: [String: Task<Void, Never>] = [:]
  private var visibilityTask: Task<Void, Never>?
  var opening: UUID?
  var lastInventory: [String: ContinuousClock.Instant] = [:]
  public var windowMode: CompanionWindowMode {
    showingFiles ? .withFileDrawer : (minimal ? .minimal : .standard)
  }
  @Published public internal(set) var previewReturn: CompanionTarget?
  public var detailTarget: CompanionTarget? { visible && files.document == nil ? selection : nil }
  /// What the middle column shows. A Worker comes before the selected row.
  public var showsTerminal: Bool { workerView.map { $0.terminal != nil } ?? (selection?.isTerminal == true) }
  public var shownSession: String? { workerView.map(\.session) ?? selection?.session }
  var shownTerminal: OrcaTerminal? { workerView.map(\.terminal) ?? terminalSelection }
  /// Light or dark, as the window is drawn. The terminal on screen and every new one follow it.
  public var terminalMode = TerminalPalette.Mode.dark {
    didSet { if terminalMode != oldValue { recolorTerminal() } }
  }
  private var subscriptionTask: Task<Void, Never>?
  private(set) var running = false
  private let preview: Bool

  public init(
    primary: ForcasStore = .init(), preferences: any PreferencesStoring = UserDefaults.standard,
    preview: CompanionSnapshot? = nil, mode: CompanionMode = .bots, selected: CompanionTarget? = nil,
    initialUsage: [HostQuotas] = []
  ) {
    self.primary = primary
    forwards = PortForwardCenter(primary.ports)
    self.preferences = preferences
    sshLinks = SSHSessionLinks(preferences)
    launches = LaunchMemory(preferences)
    directory = primary.directory
    transfers = FileTransferStore(preferences: preferences)
    subscriptions = SubscriptionCenter(preferences: preferences, initial: initialUsage)
    minimal = preferences.bool(forKey: "companion.minimal")
    sidebarWidth =
      preferences.double(forKey: CompanionColumnSizing.sidebarWidthKey)
      .map { CompanionColumnSizing.clampSidebar(CGFloat($0)) } ?? CompanionColumnSizing.sidebarDefault
    drawerWidth =
      preferences.double(forKey: CompanionColumnSizing.drawerWidthKey)
      .map { CompanionColumnSizing.clampDrawer(CGFloat($0)) } ?? CompanionColumnSizing.drawerDefault
    slotPage = preferences.bool(forKey: "notch.usage") ? .usage : .workers
    notchPlace = preferences.stringArray(forKey: DockPlacement.key).flatMap(DockPlacement.init(stored:))
    if let saved = preferences.stringArray(forKey: Self.panelSizeKey), saved.count == 2,
      let width = Double(saved[0]), let height = Double(saved[1]),
      width.isFinite, height.isFinite, width > 0, height > 0
    {
      panelSize = CGSize(width: width, height: height)
    }
    var order = SidebarOrder(preferences)
    order.adoptPins(from: preferences)
    self.order = order
    retention = GroupRetention()
    directAliases = order.ids(.hosts).compactMap { key in
      guard key.hasPrefix("alias:") else { return nil }
      let name = String(key.dropFirst(6))
      return name.contains("@") && SSHHost.isSafeAlias(name) ? SSHHost(alias: name) : nil
    }
    self.preview = preview != nil
    files.onPreviewChange = { [weak self] showing in self?.previewChanged(showing) }
    transfers.onArrival = { [weak self] place in self?.uploadArrived(in: place) }
    if let preview {
      snapshot = preview
      self.mode = mode
      selection = selected
    }
  }

  public func start() {
    guard !running, !preview else { return }
    running = true
    for source in directory.sources { source.session.drivesSidebar = true }
    directory.isVisible = { [weak self] in self?.visible ?? false }
    directory.objectWillChange.sink { [weak self] in self?.scheduleRebuild() }.store(in: &observers)
    installObservers()
    primary.start()
    scheduler.start(
      isVisible: { [weak self] in self?.visible == true },
      isFastTerminalMode: { [weak self] in
        self?.mode == .term || self?.selection?.isTerminal == true
      },
      shouldRefreshSubscriptions: { [weak self] in
        self?.showsUsage == true
      },
      loadInitialDirectory: { [weak self, directory] in
        // Paired hosts do not depend on ~/.ssh/config, so a slow include must not hold them back.
        let config = Task { [weak self] in
          let parsed = await Task.detached(priority: .utility) { SSHConfig().read() }.value
          guard !Task.isCancelled else { return }
          self?.aliases = parsed
          self?.scheduleRebuild()
        }
        await directory.observe()
        config.cancel()
      },
      refreshOutlines: { [weak self] in await self?.refreshOutlines() },
      refreshTerminals: { [weak self] in await self?.refreshTerminals() },
      refreshSubscriptions: { [weak self] in
        guard let self else { return }
        await self.subscriptions.refresh(self.directory)
      }
    )
  }

  private var showsUsage: Bool { visible || subscriptions.showInPill }

  public var notch: NotchContent {
    NotchContent(
      avatars: snapshot.indicator.avatars, workers: fleet.running, usage: subscriptions.entries,
      showsUsage: subscriptions.showInPill, preferred: slotPage)
  }

  /// Remembered until the person turns back. A slot with one page does not turn.
  public func turnSlot() {
    guard notch.canTurn else { return }
    slotPage = slotPage.other
    preferences.save(slotPage == .usage, key: "notch.usage")
  }

  public func keepNotch(at place: DockPlacement) {
    guard place != notchPlace else { return }
    notchPlace = place
    preferences.save(place.stored, key: DockPlacement.key)
  }

  /// A drag on a smaller display must not save a temporary constraint on the untouched axis.
  public func keepPanelSize(from initial: CGSize, to final: CGSize) {
    var size = panelSize
    if initial.width != final.width { size.width = final.width }
    if initial.height != final.height { size.height = final.height }
    guard size != panelSize else { return }
    panelSize = size
    preferences.save([String(Double(size.width)), String(Double(size.height))], key: Self.panelSizeKey)
  }

  public func stop() {
    running = false
    scheduler.stop()
    for monitor in sshMonitors.values { monitor.stop() }
    sshMonitors.removeAll()
    visibilityTask?.cancel()
    indexTasks.values.forEach { $0.cancel() }
    indexTasks = [:]
    files.cancelLoading()
    routeID = UUID()
    opening = nil
    leaveWorker()
    dismissClosedChat()
    subscriptionTask?.cancel()
    pending?.cancel()
    pending = nil
    observers.removeAll()
    sourceObservers.removeAll()
    observedSources = [:]
    observedEpochs = [:]
    subscriptions.stop()
    fleet.stop()
    forwards.stop()
    transfers.stop()
    primary.stop()
  }

  public func didEnterNotch() {
    let connected = Set(directory.sources.filter { $0.isReachable }.map(\.id))
    let hadPromoted = !stickyMemory.promotedBots.isEmpty
    stickyMemory.enterNotch(
      currentPage: selection, bots: latestBotSignals, connectedSources: connected)
    if hadPromoted { rebuild() }
    setVisible(false)
  }

  /// Only a new selection needs opening. Otherwise resume the existing chat and its draft.
  @discardableResult
  public func didLeaveNotch(inPanel: Bool = false, opening target: CompanionTarget? = nil)
    -> CompanionTarget?
  {
    let next = target == selection ? nil : target
    let hadPromoted = !stickyMemory.promotedBots.isEmpty
    stickyMemory.leaveNotch(currentPage: target ?? selection)
    if hadPromoted { rebuild() }
    setVisible(true, inPanel: inPanel, resume: next == nil)
    return next
  }

  public func setVisible(_ shown: Bool, inPanel: Bool = false, resume: Bool = true) {
    let wasVisible = visible
    let panel = shown && inPanel
    guard wasVisible != shown || showsPanel != panel else { return }
    showsPanel = panel
    visible = shown
    followItems()
    // Expanding the small panel keeps the chat live. Only the drawer needs to resume.
    if wasVisible && shown {
      if drawerVisible, opening == nil {
        Task { [weak self, routeID] in
          guard let self, self.routeID == routeID, files.document == nil else { return }
          await refreshDrawerFiles()
        }
      }
      return
    }
    visibilityTask?.cancel()
    if !shown {
      for monitor in sshMonitors.values { monitor.stop() }
      routeID = UUID()
      opening = nil
      directory.leave()
      files.cancelLoading()
      if !showsUsage { subscriptions.pause() }
    } else {
      if resume { resumeDetail() }
      if running {
        directory.recover(afterSleep: false)
        refreshUsage()
      }
    }
    scheduleRebuild()
  }

  /// Runs even while folded. The notch counts paired hosts too, and nothing else tells them that
  /// this Mac was away.
  public func systemDidWake() {
    if running { directory.recover(afterSleep: true) }
  }

  private func resumeDetail() {
    let route = routeID
    let inPanel = showsPanel
    visibilityTask?.cancel()
    visibilityTask = Task { [weak self] in
      guard let self, visible, routeID == route, !Task.isCancelled else { return }
      if files.document == nil, let workerView {
        if workerView.terminal == nil {
          await session.resumeWorkspace()
        } else {
          session.prepareWorkspaceSelection()
        }
      } else if files.document == nil, let selection, selection.isLeaf {
        if selection.isTerminal {
          session.prepareWorkspaceSelection()
        } else if selection.session == session.activeSessionId {
          await session.resumeWorkspace()
        } else if !isOffline(selection) {
          await select(selection, sidebar: false)
        }
      }
      guard visible, routeID == route, !Task.isCancelled else { return }
      observeProjectTabs()
      if !inPanel, files.document == nil { await refreshDrawerFiles() }
      if running { await refreshTerminals() }
      rebuild()
    }
  }

  /// A file replaces the detail pane but leaves the selected row and its draft in place.
  /// Moving between files keeps the same return target. Explicit navigation consumes it.
  private func previewChanged(_ showing: Bool) {
    if showing {
      guard previewReturn == nil else { return }
      previewReturn = selection
      tabTask?.cancel()
      tabTask = nil
      visibilityTask?.cancel()
      session.suspendWorkspace()
    } else if let previous = previewReturn {
      previewReturn = nil
      if previous == selection, visible, opening == nil { resumeDetail() }
    }
    scheduleRebuild()
  }

  public func dismissPreview() {
    guard canNavigate else { return }
    files.close()
  }

  private func installObservers() {
    let sources = directory.sources
    let owners = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, ObjectIdentifier($0.session)) })
    if owners != observedSources {
      for (id, session) in observedSources where owners[id] != session { forgetTerminals(on: id) }
      observedSources = owners
      transfers.keep(only: Set(sources.compactMap(\.identity)))
      sourceObservers.removeAll()
      for source in sources {
        let store = source.session
        store.chatRedirects.sink { [weak self, weak store] redirect in
          guard let self, let store, store === self.session, self.opening == nil else { return }
          if self.workerView?.session == redirect.from {
            self.workerView?.content = .chat(session: redirect.to)
            return
          }
          guard self.workerView == nil, self.detailTarget?.session == redirect.from else { return }
          switch self.selection {
          case .bot(let id, let bot, _) where store.selectedBotId == bot:
            self.selection = .bot(source: id, bot: bot, chat: redirect.to)
          case .worktree(let id, let key, _) where store.navigation.worktreeID == key:
            self.selection = .worktree(source: id, key: key, tab: .chat(redirect.to))
          default: return
          }
          self.previous[self.mode] = self.selection
          self.stickyMemory.recordVisibleSelection(self.selection)
          self.scheduleRebuild()
        }.store(in: &sourceObservers)
        store.chat.chatReadyChanged.map { _ in () }
          .merge(
            with: store.chat.activeSessionChanged.map { _ in () },
            store.roster.sidebarChanged,
            store.connection.connectionIDChanged.map { _ in () },
            store.$repoIcons.dropFirst().map { _ in () },
            store.$verifiedTabAgent.dropFirst().map { _ in () }
          )
          .sink { [weak self] in self?.scheduleRebuild() }.store(in: &sourceObservers)
        store.workersChanged.sink { [weak self, id = source.id] session in
          self?.fleet.changed(on: id)
          if let session, self?.parentWorkers?.session == session { self?.parentWorkers?.refresh() }
        }.store(in: &sourceObservers)
        store.repositoriesChanged.sink { [weak self, id = source.id] in
          Task { await self?.followClones(on: id) }
        }.store(in: &sourceObservers)
      }
    }
    let epochs = Dictionary(
      uniqueKeysWithValues: sources.filter { $0.available && $0.session.connectionStatus.isConnected }
        .map { ($0.id, $0.session.connectionID) })
    if epochs != observedEpochs {
      let changed = epochs.keys.filter { observedEpochs[$0] != epochs[$0] }
      let paired = Set(sources.filter { $0.isPaired }.map(\.id))
      observedEpochs = epochs
      onlineRevision &+= 1
      for id in Array(inventoryEpochs.keys) where inventoryEpochs[id] != epochs[id] {
        if source?.id == id {
          tabTask?.cancel()
          tabTask = nil
        }
        lastInventory[id] = nil
        inventoryEpochs[id] = nil
        inventoryTickets[id] = nil
        // Without an epoch, a paired host's terminals are only labels until it lists them again.
        if !paired.contains(id) { forgetTerminals(on: id) }
      }
      refreshUsage()
      fleet.follow(sources)
      for id in indexTasks.keys where epochs[id] == nil { indexTasks.removeValue(forKey: id)?.cancel() }
      for item in sources where changed.contains(item.id) {
        indexTasks[item.id]?.cancel()
        indexTasks[item.id] = Task { [weak self] in
          guard let self, !Task.isCancelled else { return }
          async let inventory: Void = refreshTerminals(on: item, includeHosts: true)
          await item.session.reloadWorkspaces()
          await inventory
          await followClones(on: item.id)
          await cleanTransfers(on: item.session)
          if self.source?.id == item.id, self.opening == nil, self.tabTask == nil {
            self.observeProjectTabs()
          }
        }
      }
    }
  }

  /// Hosts that nobody looks at are asked for what they already have.
  private func refreshUsage() {
    subscriptionTask?.cancel()
    subscriptionTask = Task { [subscriptions, directory, summaryOnly = !showsUsage] in
      await subscriptions.refresh(directory, summaryOnly: summaryOnly)
    }
  }

  private func forgetTerminals(on id: String) {
    for tty in inventories[id] ?? [] {
      let key = terminalKey(tty, source: id)
      sshSessions[key] = nil
      sshMonitors.removeValue(forKey: key)?.stop()
      commandInfo[key] = nil
    }
    inventories[id] = nil
    targets[id] = nil
  }

  func scheduleRebuild() {
    guard pending == nil, running else { return }
    pending = Task { [weak self] in
      await Task.yield()
      guard let self, !Task.isCancelled else { return }
      pending = nil
      installObservers()
      rebuild()
      reconcileRoute()
    }
  }

  private func refreshOutlines() async {
    await withTaskGroup(of: Void.self) { jobs in
      for source in directory.sources where source.available && source.session.connectionStatus.isConnected {
        let store = source.session
        jobs.addTask { [weak self] in await self?.reconcileIndex(store) }
      }
    }
  }

  private func reconcileIndex(_ store: ForcasStore) async {
    guard !Task.isCancelled else { return }
    async let projects: Void = store.reloadWorkspaces()
    if store.wsClient != nil { await store.refreshBots() }
    await projects
    if !store.workspaceSuspended, session === store, case .worktree(_, let key, _)? = detailTarget,
      let tree = store.navigation.catalog?.workspaces.first(where: { $0.id == key })
    {
      _ = await store.loadProjectTabs(tree)
    }
  }

  /// Quick Jump searches the same summary index as the sidebar. Never enumerate
  /// every worktree's tabs just because the search palette opened.
  public func prefetchAll() async {
    for item in directory.sources where item.available && item.session.connectionStatus.isConnected {
      guard !Task.isCancelled else { return }
      let store = item.session
      let missing = Set(store.bots.filter { store.outline.chats[$0.id] == nil }.map(\.id))
      if !missing.isEmpty { await store.refreshBotIndex(ids: missing) }
      if lastInventory[item.id].map({ $0.duration(to: .now) < .seconds(4) }) != true {
        await refreshTerminals(on: item, includeHosts: true)
      }
    }
  }

  func source(_ id: String) -> WorkspaceSource? { directory.sources.first { $0.id == id } }
  /// A worktree that can be acted on now. An offline host still shows its rows, but none resolve here.
  func tree(_ id: String, _ key: OrcaWorkspace.Key) -> WorkspaceProjectGroup.Tree? {
    directory.projects.lazy.flatMap(\.trees).first {
      $0.source.id == id && $0.workspace.id == key && $0.source.isReachable
    }
  }

  /// The project of a worktree or of a row in it. The sidebar leaves out a worktree where nothing runs, but
  /// it can still be open, or have a panel beside it.
  func project(of target: CompanionTarget) -> CompanionGroup? {
    if let group = snapshot.projects.first(where: { $0.id == target }) { return group }
    guard let key = target.groupKey,
      let owner = catalogBranches.first(where: { $0.value.contains { $0.id.groupKey == key } })?.key
    else { return nil }
    return snapshot.projects.first { $0.id == owner }
  }

  /// Every worktree of a project, also those that the sidebar leaves out.
  public func worktrees(for target: CompanionTarget) -> [CompanionBranch] {
    guard let group = project(of: target) else { return [] }
    return catalogBranches[group.id] ?? group.branches
  }

  /// Where a new session can start.
  public func destinations(for target: CompanionTarget) -> [CompanionBranch] {
    let away = Set(directory.sources.filter(\.isOffline).map(\.id))
    return worktrees(for: target).filter { !away.contains($0.id.owner) }
  }

  /// The hosts that keep `target` from opening. A project opens while any one of its hosts answers.
  private func offlineHosts(for target: CompanionTarget) -> [WorkspaceSource] {
    var owners: Set = [target.owner]
    if case .project = target {
      let branches = worktrees(for: target)
      if !branches.isEmpty { owners = Set(branches.map(\.id.owner)) }
    }
    let hosts = directory.sources.filter { owners.contains($0.id) }
    return hosts.allSatisfy { $0.isOffline } ? hosts : []
  }

  func isOffline(_ target: CompanionTarget) -> Bool { !offlineHosts(for: target).isEmpty }

  /// Nothing opens or starts on an offline host. Say so, and ask it again ahead of its retry.
  func refuses(_ target: CompanionTarget) -> Bool {
    let hosts = offlineHosts(for: target)
    guard !hosts.isEmpty else { return false }
    for host in hosts { directory.refresh(host) }
    error = "Host unavailable"
    return true
  }

  public func setMinimal(_ value: Bool) {
    sidebarAction()
    minimal = value
    preferences.save(value, key: "companion.minimal")
  }

  public func setSidebarWidth(_ value: CGFloat) {
    let clamped = CompanionColumnSizing.clampSidebar(value)
    guard clamped != sidebarWidth else { return }
    sidebarWidth = clamped
    preferences.save(Double(clamped), key: CompanionColumnSizing.sidebarWidthKey)
  }

  public func setDrawerWidth(_ value: CGFloat) {
    let clamped = CompanionColumnSizing.clampDrawer(value)
    guard clamped != drawerWidth else { return }
    drawerWidth = clamped
    preferences.save(Double(clamped), key: CompanionColumnSizing.drawerWidthKey)
  }

  /// Synchronously closes the right drawer without changing its remembered width.
  public func closeFilesDrawer() {
    guard showingFiles else { return }
    showingFiles = false
    followItems()
    files.cancelLoading()
  }

  public func toggleFiles() async {
    showingFiles.toggle()
    followItems()
    if showingFiles {
      if let drawer = drawerBot { await drawer.source.session.botItems.prepare() }
      if showingFiles, files.document == nil { await bindFiles() }
    } else {
      files.cancelLoading()
    }
  }

  public func sidebarAction() {
    let prior = retention.retained
    retention.sidebarAction()
    if let prior {
      if selection?.groupKey == prior, selection?.isLeaf == false { selection = nil }
      rebuild()
    }
  }
}
