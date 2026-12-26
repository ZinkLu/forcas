import CryptoKit
import Foundation
import OrcaProtocol

/// Where a Worker can be read, as one host tells it.
enum WorkerPlace: Equatable, Sendable {
  case chat(session: String, worktree: String)
  case terminal(OrcaTerminal)
  /// Another server runs it. The handle is known only for an ordinary terminal there.
  case elsewhere(OrcaPairedPeer, handle: String?)
  case gone
}

extension ForcasStore {
  /// Finds a Worker on this host and resumes one whose terminal Orca closed. That starts a process, so call
  /// this only when a person opens the Worker. It never moves Orca's own window.
  /// - Parameter known: Its terminal, if another host already told.
  func findWorker(_ link: WorkerLink, handle known: String? = nil) async throws -> WorkerPlace {
    guard let client = transport, connectionStatus.isConnected else { throw OrcaRpcError.closed }
    let epoch = connectionID
    func check() throws {
      try Task.checkCancellation()
      guard connectionID == epoch else { throw OrcaRpcError.closed }
    }
    let workers = WorkerClient(client)
    var place = try await workers.location(link)
    try check()
    switch place {
    // A handle can outlive its terminal, and only this call tells. It answers a live one unchanged.
    case .terminal(_, environment: nil), .lost(kind: "terminal", pairedServer: nil):
      do {
        place = try await workers.reopen(link)
      } catch  where !(error is CancellationError) {
        // Its agent can't resume here, or the host is older than this call.
      }
      try check()
    default: break
    }
    let handle: String?
    switch place {
    case .chat(let session, let worktree): return .chat(session: session, worktree: worktree)
    case .terminal(let handle, let peer?): return .elsewhere(peer, handle: handle)
    case .lost(_, let peer?): return .elsewhere(peer, handle: nil)
    case .terminal(let found, environment: nil): handle = found
    case .lost(_, pairedServer: nil): handle = known
    }
    guard let handle else { return .gone }
    let terminal = try await CompanionRPC(client).terminals(handle: handle).first
    try check()
    return terminal.map(WorkerPlace.terminal) ?? .gone
  }
}

extension WorkspaceSource {
  /// How Orca names this server to every other one.
  var peerFingerprint: String? {
    guard let key = publicKey.flatMap({ Data(base64Encoded: $0) }) else {
      return session.connection.capabilities?.peerFingerprint
    }
    return Data(SHA256.hash(data: key)).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}

extension CompanionStore {
  /// The Workers of the selected chat, also while one of them is on screen.
  public var workers: ChatWorkerRoster {
    guard workerView != nil else { return session.chat.workerFeeds?.roster ?? .empty }
    return parentWorkers?.roster ?? .empty
  }

  /// Shows a Worker in place of the chat that dispatched it: its chat, its terminal, or what is left of it.
  /// Orca stays where it is, on every host.
  /// - Parameter id: The host the link came from.
  public func openWorker(_ link: WorkerLink, source id: String) async {
    guard canNavigate, let asked = source(id) else { return }
    guard asked.isReachable else {
      directory.refresh(asked)
      error = "Host unavailable"
      return
    }
    let request = UUID()
    let route = routeID
    workerRequest = request
    openingWorker = link
    error = nil
    defer { if workerRequest == request { openingWorker = nil } }
    func isCurrent() -> Bool {
      !Task.isCancelled && visible && workerRequest == request && routeID == route
        && source(id)?.session === asked.session
    }
    let row = workers.workers.first { $0.dispatchId == link.dispatchId }
    do {
      let (host, place) = try await locate(link, row: row, from: asked)
      guard isCurrent() else { return }
      let content: WorkerView.Content
      let workspace: OrcaWorkspace.Key?
      switch place {
      case .chat(let session, let worktree):
        content = .chat(session: session)
        workspace = .init(host: "local", worktree: worktree)
      case .terminal(let terminal):
        if case .liveUnix = host.session.connectionStatus {
          await host.session.upgradeLocalToLiveStream(persist: false)
          guard isCurrent() else { return }
        }
        guard host.session.wsClient != nil else {
          error = "Live terminal connection unavailable"
          return
        }
        content = .terminal(terminal)
        workspace = terminal.workspace
      case .elsewhere, .gone:
        // The host that dispatched it can also read the output of one that ran on another server.
        guard let dispatch = link.dispatchId, let client = asked.session.transport else {
          throw OrcaRpcError.invalidResponse
        }
        content = .record(try await WorkerClient(client).record(dispatch))
        guard isCurrent() else { return }
        workspace =
          row?.environmentId == nil ? row?.worktreeId.map { .init(host: "local", worktree: $0) } : nil
      }
      await show(
        WorkerView(
          link: link, content: content, worker: row, source: host.id,
          host: host.isLocal ? "Local" : host.label, workspace: workspace), on: host)
    } catch {
      guard isCurrent() else { return }
      self.error = (error as? OrcaRpcError)?.hostMessage ?? "Worker unavailable"
    }
  }

  /// Back to the chat it was opened from, with its draft and its place in the history.
  public func closeWorker() async {
    guard workerView != nil, canNavigate else { return }
    if let selection {
      await select(selection, sidebar: false)
    }
    if workerView != nil {
      leaveWorker()
      session.closeChatView()
    }
  }

  /// Tries again to show what the middle column is meant to show.
  public func reopenShown() async {
    if let workerView {
      await openWorker(workerView.link, source: workerView.source)
    } else if let selection {
      await select(selection, sidebar: false)
    }
  }

  private func locate(
    _ link: WorkerLink, row: OrcaChatWorker?, from asked: WorkspaceSource
  ) async throws -> (WorkspaceSource, WorkerPlace) {
    if let row, row.environmentId == nil, let session = row.chatSessionId, let worktree = row.worktreeId {
      return (asked, .chat(session: session, worktree: worktree))
    }
    let place = try await asked.session.findWorker(link)
    guard case .elsewhere(let peer, let handle) = place, let host = await host(peer, named: asked) else {
      return (asked, place)
    }
    // Only the server that runs it can say where. When that fails, its record is still here.
    switch try? await host.session.findWorker(link, handle: handle) {
    case .chat(let session, let worktree): return (host, .chat(session: session, worktree: worktree))
    case .terminal(let terminal): return (host, .terminal(terminal))
    case .elsewhere, .gone, nil: return (asked, place)
    }
  }

  /// The connected host that another one means.
  private func host(_ peer: OrcaPairedPeer, named asked: WorkspaceSource) async -> WorkspaceSource? {
    let others = directory.sources.filter { $0.id != asked.id && $0.isReachable }
    if let fingerprint = peer.fingerprint {
      // This Mac is not in its own registry, so it has to be asked who it is.
      for host in others where host.publicKey == nil {
        _ = try? await host.session.connection.readCapabilities()
      }
      return others.first { $0.peerFingerprint == fingerprint }
    }
    return asked.isLocal ? others.first { $0.id == "paired:" + peer.id } : nil
  }

  private func show(_ view: WorkerView, on host: WorkspaceSource) async {
    let request = UUID()
    // Its own feeds stop with the chat, and the next Worker is still chosen from them.
    if workerView == nil, let feeds = session.chat.workerFeeds, let client = session.transport {
      parentWorkers = WorkerRosterFeed(feeds, client: client)
    }
    leaveWorker(keepingRoster: true)
    routeID = request
    opening = request
    defer {
      if opening == request {
        opening = nil
        reconcileRoute()
      }
    }
    session.cancelCreation()
    session.suspendWorkspace()
    previewReturn = nil
    files.unbind()
    terminalSelection = nil
    guard directory.activate(host) else {
      error = "Host unavailable"
      return
    }
    workerView = view
    if let subject = view.subject, let client = host.session.transport {
      let feed = WorkerClosingFeed(subject, client: client)
      workerClosing = feed
      feed.start()
    }
    let store = host.session
    if let session = view.session {
      var chat = GuestChat(session: session, workspace: view.workspace, agent: view.worker?.agent)
      if case .record(let record) = view.content { chat.record = record.items }
      await store.visit(chat)
    } else {
      store.prepareWorkspaceSelection()
      store.closeChatView()
    }
    guard routeID == request, !Task.isCancelled else { return }
    rebuild()
    if drawerVisible { await bindFiles() }
  }

  /// The view ends. Whoever calls this decides what takes its place.
  func leaveWorker(keepingRoster: Bool = false) {
    workerClosing?.stop()
    workerClosing = nil
    if !keepingRoster {
      parentWorkers?.stop()
      parentWorkers = nil
    }
    guard let view = workerView else { return }
    workerView = nil
    if let store = source(view.source)?.session, store.guest != nil { store.closeChatView() }
  }
}
