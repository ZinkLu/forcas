import Foundation

/// A branch or tag a worktree can start from.
public struct OrcaBaseBranches: Equatable, Sendable {
  /// Exactly as Orca writes them. Send one back unchanged.
  public let refs: [OrcaBranch]
  /// There are more. Ask for a longer query.
  public let isTruncated: Bool
  /// The same branches without the name of their remote.
  let names: Set<String>

  init(_ raw: JSONValue) throws {
    guard let refs = raw["refs"]?.stringArrayValue else { throw OrcaRpcError.invalidResponse }
    self.refs = refs.map(OrcaBranch.init)
    isTruncated = raw["truncated"] == true
    names = Set(raw.entries("refDetails") { $0.nonemptyString("localBranchName") } + self.refs.map(\.label))
  }

  /// A new branch can't have this name, whether it is taken here or on a remote.
  public func hasBranch(named name: String) -> Bool { names.contains(name) }
}

/// What a repository runs after a worktree is made.
public struct OrcaSetupPlan: Equatable, Sendable {
  public enum Policy: String, Sendable {
    case ask
    case run = "run-by-default"
    case skip = "skip-by-default"
  }

  public let hasSetup: Bool
  public let policy: Policy
  /// Orca refuses to create the worktree until the person chose.
  public var needsChoice: Bool { hasSetup && policy == .ask }

  init(_ raw: JSONValue) {
    hasSetup =
      raw["setupConfig"]?.objectValue != nil
      || (raw["setupConfig"] == nil && raw["hooks"]?["scripts"]?.nonemptyString("setup") != nil)
    policy = raw["setupRunPolicy"]?.stringValue.flatMap(Policy.init) ?? .ask
  }
}

public enum OrcaSetupDecision: String, Sendable { case inherit, run, skip }

/// A worktree to create on the host this connection reaches.
public struct NewOrcaWorktree: Equatable, Sendable {
  public var repository: String
  /// Tells apart two copies of one repository id inside one Orca. It can't point at another Orca.
  public var repositoryHost: String?
  /// Becomes the folder, and the branch unless `branch` is set.
  public var name: String
  /// Used as it is, without the host's own prefix.
  public var branch: String?
  public var base: String?
  public var setup: OrcaSetupDecision
  public var agent: String?
  /// Keep it for a repeat. A host that knows it answers with the same worktree.
  public let mutation: String

  public init(
    repository: String, repositoryHost: String? = nil, name: String, branch: String? = nil,
    base: String? = nil, setup: OrcaSetupDecision = .inherit, agent: String? = nil,
    mutation: String = UUID().uuidString
  ) {
    self.repository = repository
    self.repositoryHost = repositoryHost
    self.name = name
    self.branch = branch
    self.base = base
    self.setup = setup
    self.agent = agent
    self.mutation = mutation
  }

  func fields(_ capabilities: OrcaHostCapabilities) throws -> [String: JSONValue] {
    guard !repository.isEmpty, !name.isEmpty, branch?.hasPrefix("-") != true, base?.hasPrefix("-") != true
    else { throw OrcaRpcError.invalidResponse }
    // `startupAgent` would open a second Agent in a terminal, so it is never sent.
    var params: [String: JSONValue] = [
      "repo": .string("id:" + repository), "name": .string(name), "setupDecision": .string(setup.rawValue),
      "clientMutationId": .string(mutation), "activate": false,
      "branchIntent": branch != nil && capabilities.has(.exactBranch) ? "create-exact" : "create-new"
    ]
    if let repositoryHost = repositoryHost?.nonEmpty { params["repoHostId"] = .string(repositoryHost) }
    if let branch = branch?.nonEmpty { params["branchNameOverride"] = .string(branch) }
    if let base = base?.nonEmpty { params["baseBranch"] = .string(base) }
    if let agent = agent?.nonEmpty { params["createdWithAgent"] = .string(agent) }
    return params
  }
}

public struct OrcaCreatedWorktree: Equatable, Sendable {
  public let id: String
  public let path: String?
  /// The branch Orca really made. A taken name gets a number, and a host can add a prefix.
  public let branch: OrcaBranch?
  /// Part of the work failed or was left out, such as a setup nobody approved.
  public let warning: String?
  /// The host waits for this setup before an Agent may start.
  public let waitsForSetup: Bool
  public let setupTerminal: String?

  init?(_ raw: JSONValue) {
    guard let tree = raw["worktree"], let id = tree.nonemptyString("id") else { return nil }
    self.id = id
    path = tree.nonemptyString("path")
    branch = tree.nonemptyString("branch").map(OrcaBranch.init)
    warning = raw.nonemptyString("warning")
    let setup = raw["setupReceipt"]
    waitsForSetup = setup?["state"] == "running" && setup?["startupPolicy"] == "wait-for-setup"
    setupTerminal = setup?.nonemptyString("terminalHandle")
  }
}

/// Reads what a worktree form needs and creates one. It needs a repository, not another worktree.
public struct WorktreeClient: Sendable {
  private let client: any OrcaUnaryRpcTransport
  private let capabilities: OrcaHostCapabilities

  public init(_ client: any OrcaUnaryRpcTransport, capabilities: OrcaHostCapabilities) {
    self.client = client
    self.capabilities = capabilities
  }

  public func defaultBase(of repository: String) async throws -> OrcaBranch? {
    try await client.call(
      method: "repo.baseRefDefault", params: ["repo": .string("id:" + repository)]
    ).nonemptyString("defaultBaseRef").map(OrcaBranch.init)
  }

  public func bases(of repository: String, matching query: String = "", limit: Int = 50) async throws
    -> OrcaBaseBranches
  {
    let result = try await client.call(
      method: "repo.searchRefs",
      params: ["repo": .string("id:" + repository), "query": .string(query), "limit": .int(Int64(limit))])
    return try OrcaBaseBranches(result)
  }

  /// - Parameter base: Setup comes from the branch the worktree starts from, not from the open checkout.
  public func setup(of repository: String, base: String?) async throws -> OrcaSetupPlan {
    var params: [String: JSONValue] = ["repo": .string("id:" + repository)]
    if let base = base?.nonEmpty { params["createSource"] = ["kind": "base", "baseBranch": .string(base)] }
    return OrcaSetupPlan(try await client.call(method: "repo.hooks", params: params))
  }

  /// Agents installed where this repository runs. They can run in a terminal; not all have a chat.
  /// - Parameter repository: Nil asks about the host itself.
  public func agents(for repository: String?) async throws -> [String] {
    var params: [String: JSONValue] = [:]
    if let repository, capabilities.has(.projectLaunchContext) {
      params["project"] = ["repo": .string("id:" + repository)]
    }
    let result = try await client.call(method: "preflight.detectAgents", params: params)
    // An older host answers with the plain list.
    guard let agents = result["agents"]?.stringArrayValue ?? result.stringArrayValue else {
      throw OrcaRpcError.invalidResponse
    }
    return agents
  }

  /// Agents this host can run a chat with.
  public func chatAgents() async throws -> [String] {
    let result = try await client.call(method: "agentSession.agents")
    guard result["agents"]?.arrayValue != nil else { throw OrcaRpcError.invalidResponse }
    return result.entries("agents") { $0.nonemptyString("agent") }
  }

  public func create(_ draft: NewOrcaWorktree) async throws -> OrcaCreatedWorktree {
    try await send(try draft.fields(capabilities))
  }

  /// Asks what became of a `create` whose answer was lost. Orca remembers it for 20 minutes, and not
  /// after it restarts.
  /// - Returns: Nil when this host can't tell.
  public func repeated(_ draft: NewOrcaWorktree) async throws -> OrcaCreatedWorktree? {
    guard capabilities.has(.repeatableWorktree) else { return nil }
    var params = try draft.fields(capabilities)
    if capabilities.has(.worktreeRepeatOnly) { params["clientMutationReplayOnly"] = true }
    do { return try await send(params) } catch let error as OrcaRpcError
      where error.code == "retry_not_replayable"
    { return nil }
  }

  private func send(_ params: [String: JSONValue]) async throws -> OrcaCreatedWorktree {
    let result = try await client.call(
      method: "worktree.create", params: params, timeoutSeconds: OrcaRpcTimeout.createWorktree)
    guard let tree = OrcaCreatedWorktree(result) else { throw OrcaRpcError.invalidResponse }
    return tree
  }
}
