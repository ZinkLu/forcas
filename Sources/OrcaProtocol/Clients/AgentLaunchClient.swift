import Foundation

/// Starts Agents in terminals and chats. `AgentLaunchRoute` picks the call.
public struct AgentLaunchClient: Sendable {
  private let client: any OrcaUnaryRpcTransport
  private let capabilities: OrcaHostCapabilities

  public init(_ client: any OrcaUnaryRpcTransport, capabilities: OrcaHostCapabilities) {
    self.client = client
    self.capabilities = capabilities
  }

  public func launch(_ draft: AgentLaunchDraft) async throws -> AgentLaunchResult {
    try await send(draft, method: "agent.launch")
  }

  /// Asks what became of a launch whose answer was lost. It starts nothing new when the first try ran.
  /// - Returns: Nil when this host can't tell. Then only the person may start again.
  public func replay(_ draft: AgentLaunchDraft) async throws -> AgentLaunchResult? {
    guard capabilities.has(.launchReplay) else { return nil }
    do { return try await send(draft, method: "agent.launchReplay") } catch let error as OrcaRpcError
      where Self.isUnknown(error) || Self.saysNothingOfAReplay.contains(error.code)
    { return nil }
  }

  /// The first try may have run, whatever this error says.
  public static func isUnknown(_ error: OrcaRpcError) -> Bool {
    error.leavesOutcomeUnknown
      || ["agent_session_operation_unknown", "operation_unknown", "agent_session_operation_expired"].contains(
        error.code)
  }

  /// Refusals of the question itself, or of a pane or chat that the first try may hold.
  private static let saysNothingOfAReplay: Set<String?> = [
    "method_not_found", "forbidden", "agent_launch_replay_unsupported", "invalid_argument",
    "agent_launch_pane_already_live", "agent_launch_session_already_exists"
  ]

  private func send(_ draft: AgentLaunchDraft, method: String) async throws -> AgentLaunchResult {
    var params: [String: JSONValue] = [
      "agent": .string(draft.agent), "operationId": .string(draft.operation),
      "surface": .string(draft.surface.rawValue)
    ]
    switch draft.target {
    case .existing(let selector):
      params["target"] = ["kind": "existing", "worktree": .string(selector)]
    case .new(var tree):
      tree.agent = draft.agent
      params["target"] = ["kind": "create-worktree", "create": .object(try tree.fields(capabilities))]
    }
    // One field holds everything. Orca never merges the two: a chat reads only `chatOptions`, and a
    // terminal ignores `chatOptions` as soon as `sessionOptions` is there.
    let options = draft.launchOptions(capabilities)
    if !options.isEmpty {
      params[draft.permission == nil ? "sessionOptions" : "chatOptions"] = Self.json(options)
    }
    let result = try await client.call(
      method: method, params: params,
      timeoutSeconds: draft.isNew ? OrcaRpcTimeout.createWorktree : OrcaRpcTimeout.launch)
    guard let launched = AgentLaunchResult(result) else { throw OrcaRpcError.invalidResponse }
    return launched
  }

  /// Starts a terminal Agent on a host without a surface choice. The host refuses unknown fields here.
  public func openHostedTerminal(_ draft: AgentLaunchDraft) async throws -> AgentLaunchResult {
    guard case .existing(let selector) = draft.target, draft.surface == .terminal else {
      throw OrcaRpcError.invalidResponse
    }
    var options = draft.options(capabilities)
    if let mode = options.removeValue(forKey: "permissionMode") { options["mode"] = mode }
    var params: [String: JSONValue] = [
      "clientOperationId": .string(draft.operation), "worktree": .string(selector),
      "agent": .string(draft.agent)
    ]
    if !options.isEmpty { params["launchPreferences"] = Self.json(options) }
    let result = try await client.call(
      method: "terminal.createAgentSession", params: params, timeoutSeconds: OrcaRpcTimeout.launch)
    guard let handle = result["terminal"]?.nonemptyString("handle") else {
      throw OrcaRpcError.invalidResponse
    }
    return AgentLaunchResult(
      outcome: .terminal(handle: handle, pane: result["terminal"]?.nonemptyString("paneKey")))
  }

  /// Opens a chat. Orca keeps a Bot's own permission out of this call, so the draft carries it.
  /// - Parameter session: The new chat's id. Reuse it with the draft's operation for a repeat.
  public func openChat(_ draft: AgentLaunchDraft, session: String = UUID().uuidString.lowercased())
    async throws
    -> AgentLaunchResult
  {
    guard case .existing(let selector) = draft.target, draft.surface == .chat else {
      throw OrcaRpcError.invalidResponse
    }
    var fields: [String: JSONValue] = ["worktree": .string(selector), "agent": .string(draft.agent)]
    let options = draft.options(capabilities)
    if !options.isEmpty {
      guard capabilities.chat.canCreateWithModel else {
        // An older host can't take a model here, and its default permission is not the Bot's.
        throw OrcaRpcError.rpcError(
          code: "client_outdated", message: "Update Orca on this host to start this chat.")
      }
      fields["options"] = Self.json(options)
    }
    let result = try await client.call(
      method: "agentSession.create",
      params: OrcaChatMutation.parameters(
        method: "agentSession.create", session: session, fence: nil, operation: draft.operation,
        fields: fields),
      timeoutSeconds: 30)
    guard result["ok"] == true, let opened = result["value"]?.nonemptyString("sessionId") else {
      throw OrcaRpcError.refused(result)
    }
    return AgentLaunchResult(outcome: .chat(session: opened))
  }

  private static func json(_ options: [String: String]) -> JSONValue {
    .object(options.mapValues(JSONValue.string))
  }
}
