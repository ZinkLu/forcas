import Foundation
import OrcaProtocol

/// Starts one thing on one host, and finds out what became of it when the answer is lost.
@MainActor
final class AgentLauncher {
  struct Problem: Error, Equatable {
    let text: String

    static let lost = Problem(
      text: "The host may have started it. Look in the sidebar before you try again.")
  }

  struct Started {
    var worktree: OrcaCreatedWorktree?
    /// Nil when only the worktree came to be. `problem` then says why.
    var result: AgentLaunchResult?
    var problem: String?
    /// Goes with the chat's first message, because this host takes no model when it creates one.
    var pick: OrcaChatSelection?
  }

  private let store: ForcasStore
  private var client: any OrcaUnaryRpcTransport
  private(set) var capabilities: OrcaHostCapabilities
  private var epoch: UUID
  private let live: Bool
  /// Between two looks at a setup that still runs.
  private let pause: Duration

  private init(
    _ store: ForcasStore, client: any OrcaUnaryRpcTransport, capabilities: OrcaHostCapabilities,
    live: Bool, pause: Duration
  ) {
    self.store = store
    self.client = client
    self.capabilities = capabilities
    self.live = live
    self.pause = pause
    epoch = store.connectionID
  }

  /// - Parameter live: A session that starts can only be shown over a live connection, which this Mac's own
  ///   Orca has to be asked for. A worktree alone needs none.
  static func connect(_ store: ForcasStore, live: Bool = true, pause: Duration) async throws
    -> AgentLauncher
  {
    if live, case .liveUnix = store.connectionStatus {
      await store.upgradeLocalToLiveStream(persist: false)
    }
    guard store.connectionStatus.isConnected, let client = Self.client(of: store, live: live) else {
      throw Problem(text: "Host unavailable")
    }
    let capabilities = try await store.connection.readCapabilities()
    return AgentLauncher(store, client: client, capabilities: capabilities, live: live, pause: pause)
  }

  private static func client(of store: ForcasStore, live: Bool) -> (any OrcaUnaryRpcTransport)? {
    live ? store.wsClient : store.transport
  }

  func start(_ draft: AgentLaunchDraft) async throws -> Started {
    switch AgentLaunchRoute.choose(draft, capabilities: capabilities) {
    case .launch:
      let result = try await settled {
        try await AgentLaunchClient(client, capabilities: capabilities).launch(draft)
      } again: {
        try await AgentLaunchClient(client, capabilities: capabilities).replay(draft)
      }
      return Started(result: result)
    case .hostedTerminal:
      let host = capabilities.runtimeID
      let result = try await settled {
        try await AgentLaunchClient(client, capabilities: capabilities).openHostedTerminal(draft)
      } again: {
        // The host keeps these requests in memory only. After its restart this would start a second Agent.
        guard let host, host == capabilities.runtimeID else { return nil }
        return try await AgentLaunchClient(client, capabilities: capabilities).openHostedTerminal(draft)
      }
      return Started(result: result)
    case .chat: return try await openChat(draft)
    case .worktreeFirst: return try await startAfterWorktree(draft)
    case .needsUpdate(let features):
      throw Problem(
        text: features == [.launchChatOptions]
          ? "Update Orca on this host to start Agents in a Bot’s folder."
          : "Update Orca on this host to start \(OrcaAgentName.label(draft.agent)) in a terminal.")
    }
  }

  func create(_ draft: NewOrcaWorktree) async throws -> OrcaCreatedWorktree {
    guard !draft.repository.isEmpty else { throw Problem(text: "This project has no repository here.") }
    guard !draft.name.isEmpty else { throw Problem(text: "Enter a name.") }
    let host = capabilities.runtimeID
    return try await settled {
      try await WorktreeClient(client, capabilities: capabilities).create(draft)
    } again: {
      guard let host, host == capabilities.runtimeID else { return nil }
      return try await WorktreeClient(client, capabilities: capabilities).repeated(draft)
    }
  }

  private func openChat(_ draft: AgentLaunchDraft) async throws -> Started {
    var draft = draft
    var pick: OrcaChatSelection?
    if !capabilities.chat.canCreateWithModel, draft.permission == nil, let model = draft.model {
      pick = OrcaChatSelection(model: model, effort: draft.effort)
      draft.model = nil
      draft.effort = nil
    }
    // A chat's id is its own proof: no host opens a second chat under it.
    let session = UUID().uuidString.lowercased()
    let request = draft
    let result = try await settled {
      try await AgentLaunchClient(client, capabilities: capabilities).openChat(request, session: session)
    } again: {
      try await AgentLaunchClient(client, capabilities: capabilities).openChat(request, session: session)
    }
    return Started(result: result, pick: pick)
  }

  private func startAfterWorktree(_ draft: AgentLaunchDraft) async throws -> Started {
    guard case .new(var tree) = draft.target else { throw OrcaRpcError.invalidResponse }
    tree.agent = draft.agent
    let created = try await create(tree)
    await waitForSetup(of: created)
    var next = draft
    next.target = .existing(selector: OrcaWorkspace.Key(host: "local", worktree: created.id).selector)
    do {
      var started = try await start(next)
      started.worktree = created
      return started
    } catch {
      // The worktree is there. Saying only that something failed would hide it.
      let reason = (error as? Problem)?.text ?? CompanionStore.words(for: error, else: "Try again there.")
      return Started(
        worktree: created, problem: "The worktree is ready, but the Agent didn’t start. " + reason)
    }
  }

  /// Orca waits by itself when one call makes the worktree and starts the Agent. Between two calls nobody
  /// does. It gives a setup one minute, and so does this.
  private func waitForSetup(of tree: OrcaCreatedWorktree) async {
    guard tree.waitsForSetup, let handle = tree.setupTerminal else { return }
    let rpc = CompanionRPC(client)
    let end = ContinuousClock.now + pause * 60
    var quiet = 0
    // The shell is idle for a moment before the setup is typed into it.
    while quiet < 2, ContinuousClock.now < end, !Task.isCancelled {
      try? await Task.sleep(for: pause)
      guard let list = try? await rpc.terminals(handle: handle) else { continue }
      guard let terminal = list.first(where: \.connected) else { return }
      let reading = try? await rpc.inspect(terminal)
      quiet = reading?.idle == true ? quiet + 1 : 0
    }
  }

  /// Both requests name the same operation, so a host that ran the first one answers with its result.
  private func settled<Value: Sendable>(
    _ first: @MainActor () async throws -> Value, again: @MainActor () async throws -> Value?
  ) async throws -> Value {
    do { return try await first() } catch {
      guard Self.isUnknown(error) else { throw error }
      guard await reconnect() else { throw Problem.lost }
      do {
        if let value = try await again() { return value }
      } catch  where Self.isUnknown(error) {}
      throw Problem.lost
    }
  }

  private static func isUnknown(_ error: any Error) -> Bool {
    error is CancellationError || (error as? OrcaRpcError).map(AgentLaunchClient.isUnknown) == true
  }

  /// Waits for the host after a lost answer. A connection that is still there is used at once.
  private func reconnect() async -> Bool {
    let end = ContinuousClock.now + .seconds(30)
    while !Task.isCancelled {
      // A new connection to this Mac's Orca is a new caller there, whose operations it does not compare.
      if store.connectionID != epoch, store.runtimeIsLocal { return false }
      if store.connectionStatus.isConnected, let next = Self.client(of: store, live: live),
        let known = try? await store.connection.readCapabilities()
      {
        client = next
        capabilities = known
        epoch = store.connectionID
        return true
      }
      guard ContinuousClock.now < end else { return false }
      try? await Task.sleep(for: .milliseconds(200))
    }
    return false
  }
}
