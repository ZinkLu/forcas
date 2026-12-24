import Combine
import CryptoKit
import Foundation
import OrcaProtocol

/// Read only the paired E2EE v2 endpoint already chosen by Orca. No pairing, deployment,
/// SSH command, project activation, write-back or endpoint substitution.
struct RegisteredRuntime: Equatable, Sendable {
  let id: String
  let name: String
  let offer: OrcaPairingOffer?
  let identity: Data?

  init(id: String, name: String, offer: OrcaPairingOffer?) {
    self.id = "paired:" + id
    self.name = name
    self.offer = offer
    identity = offer.map { Self.fingerprint($0.publicKeyB64) }
  }

  static func fingerprint(_ publicKey: String) -> Data {
    Data(SHA256.hash(data: Data(publicKey.utf8)))
  }
}

struct RegisteredRuntimeList: Sendable, Equatable {
  let records: [RegisteredRuntime]
  let partial: Bool

  static func parse(_ input: JSONValue, links: JSONValue? = nil) throws -> RegisteredRuntimeList {
    guard input["version"] == nil || input["version"]?.intValue == 1,
      let entries = input["environments"]?.arrayValue
    else { throw OrcaRpcError.invalidResponse }
    var seen = Set<String>()
    var identities = Set<Data>()
    var partial = false
    var records: [RegisteredRuntime] = []
    for entry in entries {
      if entry["source"]?.stringValue == "ephemeral-vm" { continue }
      guard let id = entry["id"]?.stringValue, !id.isEmpty, let name = entry["name"]?.stringValue,
        !name.isEmpty, seen.insert(id).inserted
      else {
        partial = true
        continue
      }
      let endpoints = entry["endpoints"]?.arrayValue ?? []
      let preferred = entry["preferredEndpointId"]?.stringValue
      let endpoint = endpoints.first { $0["id"]?.stringValue == preferred } ?? endpoints.first
      let tunnel = tunnelEndpoint(for: entry, link: links?["entries"]?[id])
      let item = RegisteredRuntime(
        id: id, name: name,
        offer: parseOffer(entry, endpoint: tunnel, dependency: "ssh-tunnel")
          ?? parseOffer(
            entry, endpoint: endpoint, dependency: entry["connectionDependency"]?.stringValue))
      if let identity = item.identity, !identities.insert(identity).inserted { continue }
      if item.offer == nil { partial = true }
      records.append(item)
    }
    return RegisteredRuntimeList(records: records, partial: partial)
  }

  /// Orca keeps SSH access added to an existing server beside the registry, where older builds
  /// cannot lose it. While the link belongs to this exact pairing, Orca connects through its
  /// tunnel, and the registered address may not be reachable from this Mac at all.
  private static func tunnelEndpoint(for entry: JSONValue, link: JSONValue?) -> JSONValue? {
    guard let access = link?["sshAccess"], link?["pendingSshAccessOperation"] == nil,
      let endpoint = access["endpoint"], let id = access["endpointId"]?.stringValue,
      endpoint["id"]?.stringValue == id, let created = entry["createdAt"]?.doubleValue
    else { return nil }
    let revision = entry["pairingRevision"]?.doubleValue ?? created
    let current = [link?["binding"], link?["pendingBinding"]].contains { binding in
      binding?["createdAt"]?.doubleValue == created
        && binding?["pairingRevision"]?.doubleValue == revision
        && binding?["preferredEndpointId"]?.stringValue == entry["preferredEndpointId"]?.stringValue
    }
    return current ? endpoint : nil
  }

  private static func parseOffer(
    _ entry: JSONValue, endpoint: JSONValue?, dependency: String?
  ) -> OrcaPairingOffer? {
    guard entry["kind"] == nil, endpoint?["kind"]?.stringValue == "websocket",
      let address = endpoint?["endpoint"]?.stringValue, let url = URLComponents(string: address),
      let scheme = url.scheme?.lowercased(), scheme == "ws" || scheme == "wss",
      let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil,
      url.fragment == nil, let key = endpoint?["publicKeyB64"]?.stringValue,
      Data(base64Encoded: key)?.count == 32, let token = endpoint?["deviceToken"]?.stringValue,
      !token.isEmpty
    else { return nil }
    if let dependency {
      guard dependency == "ssh-tunnel", ["127.0.0.1", "::1", "[::1]", "localhost"].contains(host) else {
        return nil
      }
    }
    return OrcaPairingOffer(
      endpoint: address, deviceToken: token, publicKeyB64: key,
      pairedDeviceId: entry["pairedDeviceId"]?.stringValue)
  }

  /// Nil without a registry. Orca replaces that file in place and never deletes it, so its absence
  /// does not say that the paired hosts are gone.
  static func read(root: URL) async throws -> RegisteredRuntimeList? {
    let data: Data
    do {
      data = try Data(
        contentsOf: root.appendingPathComponent("orca-environments.json"), options: .mappedIfSafe)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
    try Task.checkCancellation()
    let sidecar = try? Data(contentsOf: root.appendingPathComponent("orca-environment-sidecar.json"))
    return try parse(
      JSONValue.decode(from: data), links: sidecar.flatMap { try? JSONValue.decode(from: $0) })
  }
}

@MainActor
public struct WorkspaceSource: Identifiable {
  public let id: String
  public let label: String
  public let session: ForcasStore
  public let available: Bool
  public let isLocal: Bool
  fileprivate let registration: RegisteredRuntime?

  fileprivate init(
    id: String, label: String, session: ForcasStore, registration: RegisteredRuntime? = nil,
    local: Bool = false
  ) {
    self.id = id
    self.label = label
    self.session = session
    self.registration = registration
    self.isLocal = local
    available = registration == nil || registration?.offer != nil
  }

  var isReachable: Bool { available && session.connectionStatus.isConnected }
  /// Nil for this Mac's own Orca, which is not in its registry.
  var publicKey: String? { registration?.offer?.publicKeyB64 }
  /// What transfers know this host by, also before it has connected.
  var identity: String? { session.transferHost ?? registration?.identity?.base64EncodedString() }
  /// Orca lists this host. Losing its connection does not remove it, so its last known rows stay.
  var isPaired: Bool { available && registration != nil }
  var isOffline: Bool { isPaired && !isReachable }
  var isShown: Bool { isPaired || isReachable }

  /// For a host picker. It lists every host Orca knows, also one that has to be paired again.
  public func availability(for features: [OrcaHostCapabilities.Feature] = []) -> HostAvailability {
    HostAvailability(
      session.connectionStatus, accessRevoked: session.connection.accessRevoked, hasAddress: available,
      capabilities: session.connection.capabilities, needing: features)
  }
}

/// One independent store per authenticated environment. Session, workspace and terminal
/// IDs have meaning only inside their issuing runtime. The root owns the global port inventory.
@MainActor
public final class WorkspaceDirectory: ObservableObject {
  @Published public private(set) var additional: [WorkspaceSource] = []
  @Published public private(set) var selectedID = "primary"
  @Published public private(set) var expandedProjects = Set<WorkspaceProjectGroup.ID>()
  private var lastSource: [WorkspaceNavigation.Sidebar: String] = [:]
  private var observers: [AnyCancellable] = []
  @Published public private(set) var registryIssue: String?
  @Published private var primaryName = "This Mac"
  private weak var primary: ForcasStore?
  private var request = UUID()
  private var loaders: [String: Task<Void, Never>] = [:]
  private var registryTask: Task<Void, Never>?
  private var installed: RegisteredRuntimeList?
  private var installedPrimary: Data?
  private var loaderIDs: [String: UUID] = [:]
  var isVisible: () -> Bool = { true }

  init(primary: ForcasStore) {
    self.primary = primary
    observeSources()
  }

  private func observeSources() {
    observers.removeAll()
    for source in sources {
      let session = source.session
      // Streamed chat rows and PTY frames must not rebuild the merged outline.
      // The landing page needs changes to cached targets even with no status
      // traffic. The lists publish only when their rows change.
      session.outline.$chats.dropFirst().map { _ in () }
        .merge(with: session.outline.$tabs.dropFirst().map { _ in () })
        .sink { [weak self] in self?.objectWillChange.send() }.store(in: &observers)
      session.connection.statusChanged
        .sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &observers)
      session.$navigation.map(\.catalog).removeDuplicates().dropFirst()
        .sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &observers)
      session.roster.botsChanged
        .sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &observers)
    }
  }

  public func toggleProject(_ id: WorkspaceProjectGroup.ID) {
    if !expandedProjects.insert(id).inserted { expandedProjects.remove(id) }
  }

  public var sources: [WorkspaceSource] {
    guard let primary else { return additional }
    let root = WorkspaceSource(
      id: "primary", label: primaryName, session: primary,
      local: primary.remoteIdentity == nil)
    return [root] + additional
  }

  /// Match the public identity of the authenticated runtime. Names, paths and
  /// forwarded port numbers are not unique across paired environments.
  func connectedHostIDs(in snapshot: PortSnapshot) -> Set<String> {
    let keys = Set(
      sources.compactMap { source -> Data? in
        guard case .liveWebSocket = source.session.connectionStatus else { return nil }
        return source.session.remoteIdentity
      })
    return Set(
      snapshot.servers.compactMap { server in
        guard server.kind == .environment, let key = server.identity, keys.contains(key) else { return nil }
        return server.id
      })
  }

  public var active: WorkspaceSource? {
    sources.first { $0.id == selectedID }
  }

  /// Orca can replace the loopback endpoint when a managed tunnel reconnects.
  /// Observe its tiny registry without requesting SSH lifecycle operations.
  public func observe() async {
    while !Task.isCancelled {
      await discover()
      if primary == nil { return }
      let visible = isVisible()
      do {
        try await Task.sleep(
          for: .seconds(visible ? 8 : 30),
          tolerance: .seconds(visible ? 1 : 5))
      } catch { return }
    }
  }

  public func discover() async {
    guard let primary else { return }
    recoverStranded()
    let ticket = UUID()
    request = ticket
    guard let root = await primary.registryRoot(), !Task.isCancelled, ticket == request else { return }
    do {
      let list = try await RegisteredRuntimeList.read(root: root)
      guard !Task.isCancelled, ticket == request else { return }
      install(list ?? installed ?? .init(records: [], partial: false))
    } catch {
      guard ticket == request, !Task.isCancelled else { return }
      registryIssue = "Couldn’t read paired hosts"
    }
  }

  /// Hosts retry by themselves. This catches one whose attempt was lost before it could arrange
  /// that, because an unchanged registry never asks an existing host again.
  private func recoverStranded() {
    for source in additional where source.session.connection.isStranded { load(source) }
  }

  /// Sleep and a hidden window both outlast what a socket or a retry timer can promise. Ask every
  /// offline host now and, after sleep, check that the others still answer.
  func recover(afterSleep: Bool) {
    for source in sources where source.available {
      let session = source.session
      switch session.connectionStatus {
      case .offline:
        session.connection.resetBackoff()
        load(source)
      case .liveUnix, .liveWebSocket:
        if afterSleep { Task { await session.verifyConnection() } }
      case .connecting: break
      }
    }
    registryTask?.cancel()
    registryTask = Task { [weak self] in await self?.discover() }
  }

  func install(_ list: RegisteredRuntimeList) {
    guard let primary else { return }
    var next: [WorkspaceSource] = []
    let remoteID = primary.remoteIdentity
    let issue = list.partial ? "Some hosts need attention" : nil
    if registryIssue != issue { registryIssue = issue }
    guard list != installed || remoteID != installedPrimary else { return }
    installed = list
    installedPrimary = remoteID
    var reconnect = Set<String>()
    primaryName = remoteID == nil ? "This Mac" : "Paired host"
    if remoteID != nil {
      let session = additional.first(where: \.isLocal)?.session ?? primary.makeAdditionalStore(nil)
      next.append(.init(id: "local", label: "This Mac", session: session, local: true))
    }
    var occurrences: [String: Int] = [:]
    for entry in list.records {
      occurrences[entry.name, default: 0] += 1
      let number = occurrences[entry.name] ?? 1
      let label = number > 1 ? "\(entry.name) (\(number))" : entry.name
      if let remoteID, remoteID == entry.identity {
        primaryName = label
        continue
      }
      let previous = additional.first {
        $0.id == entry.id && $0.registration?.identity == entry.identity
      }
      let session = previous?.session ?? primary.makeAdditionalStore(entry)
      if previous != nil, previous?.registration?.offer != entry.offer {
        loaders.removeValue(forKey: entry.id)?.cancel()
        session.replaceRegistration(entry)
        reconnect.insert(entry.id)
      }
      next.append(.init(id: entry.id, label: label, session: session, registration: entry))
    }
    for old in additional where !next.contains(where: { $0.session === old.session }) {
      loaders.removeValue(forKey: old.id)?.cancel()
      loaderIDs[old.id] = nil
      if let host = old.session.remoteIdentity?.base64EncodedString() {
        Task { await RemoteFileCache.shared.removeHost(host) }
      }
      old.session.stop()
      if old.id == selectedID {
        selectedID = "primary"
      }
      lastSource = lastSource.filter { $0.value != old.id }
    }
    let previous = additional
    additional = next
    observeSources()
    for source in next
    where source.available
      && (reconnect.contains(source.id) || !previous.contains(where: { $0.session === source.session }))
    {
      load(source)
    }
  }

  private func load(_ source: WorkspaceSource) {
    guard source.available else { return }
    let session = source.session
    if let loader = loaders[source.id] {
      // Only a loader that can still finish may keep its host from being asked again.
      guard !session.connectionStatus.isConnected, !session.connection.isAttempting else { return }
      loader.cancel()
    }
    let ticket = UUID()
    loaderIDs[source.id] = ticket
    loaders[source.id] = Task { [weak self] in
      defer {
        if self?.loaderIDs[source.id] == ticket {
          self?.loaderIDs[source.id] = nil
          self?.loaders[source.id] = nil
        }
      }
      guard !Task.isCancelled else { return }
      if !session.connectionStatus.isConnected {
        await session.connectBestAvailable()
      } else {
        async let bots: Void = session.refreshBots()
        await session.reloadWorkspaces()
        await bots
      }
      if !Task.isCancelled, !session.drivesSidebar, let mode = self?.active?.session.navigation.sidebar {
        await session.refreshChildren(mode)
      }
    }
  }

  public func refresh(_ source: WorkspaceSource? = nil) {
    if let source {
      load(source)
      return
    }
    registryTask?.cancel()
    registryTask = Task { [weak self] in
      guard let self else { return }
      await self.discover()
      guard !Task.isCancelled else { return }
      for item in self.sources { self.load(item) }
    }
  }

  /// Synchronous retirement before the first await prevents late selection callbacks
  /// from operating on the incoming runtime.
  @discardableResult
  public func activate(_ host: WorkspaceSource) -> Bool {
    guard host.available,
      sources.contains(where: { $0.id == host.id && $0.session === host.session })
    else { return false }
    let previous = active?.session
    if let previous, previous !== host.session {
      previous.suspendWorkspace()
    }
    selectedID = host.id
    return true
  }

  public func open(
    _ bot: OrcaBot, on host: WorkspaceSource, selecting sessionID: String? = nil,
    preferActivity: Bool = false
  ) async {
    guard host.session.connectionStatus.isConnected,
      host.session.bots.contains(where: { $0.id == bot.id && $0.folderWorkspaceId == bot.folderWorkspaceId }),
      sessionID == nil
        || host.session.outline.chats[bot.id]?.contains(where: { $0.sessionID == sessionID }) == true,
      activate(host)
    else { return }
    lastSource[.bots] = host.id
    // A cold outline can be empty while the shared status feed already knows
    // the active session. openBotChat validates it against the bot's live list.
    let lead = preferActivity ? host.session.activeRows.first { $0.id == bot.id }?.activeSessionId : nil
    await host.session.openBotChat(bot, selecting: sessionID ?? lead, reveal: sessionID == nil)
  }

  /// The center worktree picker is an explicit destination. In contrast,
  /// outline disclosures never change selection or reveal a child on refresh.
  public func showTabs(in tree: WorkspaceProjectGroup.Tree) async {
    guard tree.source.session.connectionStatus.isConnected,
      let group = projects.first(where: { group in group.trees.contains(where: { $0.id == tree.id }) }),
      let row = group.trees.first(where: { $0.id == tree.id }),
      tree.source.session === row.source.session, row.project.id == tree.project.id
    else { return }
    expandedProjects.insert(group.id)
    row.source.session.outline.reveal(.worktree(row.workspace.id))
    await open(row.project, worktree: row.workspace, on: row.source)
  }

  public func open(_ project: OrcaProject, worktree: OrcaWorkspace, on host: WorkspaceSource) async {
    guard host.session.connectionStatus.isConnected, activate(host) else { return }
    lastSource[.projects] = host.id
    await host.session.openProject(project, worktree: worktree)
  }

  public func open(_ tab: OrcaWorkspaceTab, in row: WorkspaceProjectGroup.Tree) async {
    let session = row.source.session
    guard session.connectionStatus.isConnected,
      session.outline.tabs[row.workspace.id]?.contains(where: {
        $0.id == tab.id && $0.terminal == tab.terminal && $0.chat?.id == tab.chat?.id
          && $0.isTerminal == tab.isTerminal
      }) == true, activate(row.source)
    else { return }
    lastSource[.projects] = row.source.id
    await session.selectTab(tab, in: row.workspace, project: row.project)
  }

  public func showSidebar(
    _ sidebar: WorkspaceNavigation.Sidebar, in session: ForcasStore
  ) async {
    guard session === active?.session else { return }
    if session.navigation.sidebar == sidebar {
      return
    }
    lastSource[session.navigation.sidebar] = selectedID
    let destination = sources.first { $0.id == lastSource[sidebar] && $0.available }
    if let destination, destination.session !== session, activate(destination) {
      if destination.session.navigation.sidebar == sidebar {
        await destination.session.resumeWorkspace()
      } else {
        destination.session.prepareWorkspaceSelection()
        await destination.session.showSidebar(sidebar)
      }
    } else {
      session.prepareWorkspaceSelection()
      await session.showSidebar(sidebar)
    }
  }

  public func openProjects() async {
    guard let session = active?.session else { return }
    await showSidebar(.projects, in: session)
  }

  public func leave() { active?.session.suspendWorkspace() }

  func stop() {
    request = UUID()
    registryTask?.cancel()
    registryTask = nil
    for task in loaders.values { task.cancel() }
    loaders = [:]
    loaderIDs = [:]
    installed = nil
    installedPrimary = nil
    for source in additional { source.session.stop() }
    additional = []
    lastSource = [:]
    expandedProjects = []
    observeSources()
    selectedID = "primary"
  }
}
