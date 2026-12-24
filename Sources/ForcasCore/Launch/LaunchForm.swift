import Foundation
import Observation
import OrcaProtocol

/// What a + asks before it starts something: where, and which Agent or a terminal. Nothing is sent before
/// `start`, and what was picked stays when that fails.
@MainActor
@Observable
public final class LaunchForm {
  public enum Scope: Hashable, Sendable {
    case worktree(CompanionTarget)
    /// In one of the project's worktrees, or in a new one.
    case project(CompanionTarget)
    /// The project is picked in the form too.
    case anyProject
  }

  public enum Tool: Hashable, Sendable { case terminal, agent }

  /// What a new worktree starts from.
  public enum Base: Equatable, Sendable {
    /// The repository's own default.
    case standard
    case branch(OrcaBranch)
    /// Anything Git can read as a commit, typed by hand.
    case revision(String)
  }

  /// One repository on one host. A new connection makes it another one, so everything is asked again.
  public struct Source: Hashable, Sendable {
    let host: String
    let repository: String
    let connection: UUID
  }

  /// A source, and a name or a revision in it.
  public struct Query: Hashable, Sendable {
    let source: Source
    let text: String
  }

  private struct Answer<Key: Equatable, Value> {
    let key: Key
    let value: Value
  }

  public let scope: Scope
  public var tool: Tool
  public let pick: AgentPick
  /// The new worktree's branch.
  public var branch = ""
  public private(set) var base = Base.standard
  public private(set) var isStarting = false
  /// Why the last start failed.
  public private(set) var problem: String?
  private let store: CompanionStore
  /// The project of a fixed place. A panel needs it for nearly everything it shows, so it is searched once.
  @ObservationIgnored private var owner: CompanionTarget?
  private var chosenProject: CompanionTarget?
  private var chosenTree: CompanionTarget?
  private var chosenHost: String?
  private var chosenSetup: OrcaSetupDecision?
  private var wantsNew: Bool
  private var standard: Answer<Source, OrcaBranch>?
  private var listed: Answer<Source, [OrcaBranch]>?
  private var found: Answer<Query, [OrcaBranch]>?
  private var plan: Answer<Source, OrcaSetupPlan>?
  private var flaw: Answer<Query, String>?

  public init(
    _ scope: Scope, in store: CompanionStore, tool: Tool = .agent, newWorktree: Bool = false
  ) {
    self.scope = scope
    self.store = store
    self.tool = tool
    wantsNew = newWorktree
    pick = AgentPick(store, for: .launch)
    pick.place = { [weak self] in self?.place }
  }

  private var place: AgentPick.Place? {
    if isNew { return host.map { .init(host: $0.id, repository: repository, isNewWorktree: true) } }
    guard case .worktree(let source, let key, _)? = tree?.id else { return nil }
    return .init(host: source, repository: store.repository(of: key, on: source))
  }

  // MARK: - Project

  /// A folder with terminals stands among them in the sidebar, but has no worktree to start in.
  public var projects: [CompanionGroup] { store.snapshot.projects.filter { $0.id.mode == .projects } }

  public var project: CompanionGroup? {
    switch scope {
    case .worktree(let target), .project(let target):
      if let owner, let group = projects.first(where: { $0.id == owner }) { return group }
      let group = store.project(of: target)
      owner = group?.id
      return group
    case .anyProject:
      if let chosenProject, let group = projects.first(where: { $0.id == chosenProject }) { return group }
      if let open = store.group, open.id.mode == .projects { return open }
      return projects.max { $0.header.updated < $1.header.updated }
    }
  }

  public func choose(project: CompanionTarget) {
    guard project != self.project?.id else { return }
    chosenProject = project
    chosenTree = nil
    chosenHost = nil
    chosenSetup = nil
    base = .standard
  }

  // MARK: - Worktree

  /// Where something can start now.
  public var trees: [CompanionBranch] { project.map { store.destinations(for: $0.id) } ?? [] }

  /// The open worktree comes before the one that was used last.
  public var tree: CompanionBranch? {
    if case .worktree(let target) = scope {
      return project.flatMap { store.worktrees(for: $0.id).first { $0.id == target } }
    }
    let trees = trees
    if let chosenTree, let tree = trees.first(where: { $0.id == chosenTree }) { return tree }
    if let key = store.selection?.groupKey, let open = trees.first(where: { $0.id.groupKey == key }) {
      return open
    }
    func used(_ tree: CompanionBranch) -> Double { tree.rows.map(\.updated).max() ?? 0 }
    return trees.max { used($0) < used($1) }.flatMap { used($0) > 0 ? $0 : nil } ?? trees.first
  }

  public func choose(tree: CompanionTarget) { chosenTree = tree }

  /// Only an Orca that has the repository itself can add a worktree to it.
  public var canMakeNew: Bool { !hosts.isEmpty }

  public var isNew: Bool {
    get {
      if case .worktree = scope { return false }
      return canMakeNew && (wantsNew || trees.isEmpty)
    }
    set { wantsNew = newValue }
  }

  // MARK: - New worktree

  public var hosts: [LaunchHost] { project.map { store.projectHosts(for: $0.id) } ?? [] }

  public var host: LaunchHost? {
    let hosts = hosts
    if let chosenHost, let host = hosts.first(where: { $0.id == chosenHost }) { return host }
    if case .worktree(let source, _, _)? = tree?.id, let host = hosts.first(where: { $0.id == source }) {
      return host
    }
    return hosts.first { $0.availability.isUsable } ?? hosts.first
  }

  /// A branch of one host can be missing on the next. What was typed stays.
  public func choose(host: String) {
    guard host != self.host?.id else { return }
    chosenHost = host
    chosenSetup = nil
    if case .branch = base { base = .standard }
  }

  /// A host can have a project twice. The worktree that would be used otherwise decides then.
  private var repository: String? {
    guard let host else { return nil }
    if case .worktree(host.id, let key, _)? = tree?.id, let own = store.repository(of: key, on: host.id),
      host.repositories.contains(own)
    {
      return own
    }
    return host.repositories.first
  }

  /// Changes when the branches and the setup have to be read again. Nil while nothing can be asked.
  public var source: Source? {
    guard isNew, let host, let repository, let connection = store.connection(of: host.id) else { return nil }
    return .init(host: host.id, repository: repository, connection: connection)
  }

  private var name: String { branch.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// What is wrong with the branch. Another host can still have the name free.
  public var issue: String? { flaw?.key == branchQuery ? flaw?.value : nil }

  public var branchQuery: Query? {
    name.isEmpty ? nil : source.map { .init(source: $0, text: name) }
  }

  /// Call it after every change: it waits until the typing pauses.
  public func checkBranch() async {
    guard let query = branchQuery, issue == nil else { return }
    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
    guard OrcaBranch.isName(query.text) else {
      flaw = .init(key: query, value: "Invalid branch name")
      return
    }
    let known = await store.bases(
      of: query.source.repository, on: query.source.host, matching: query.text)
    guard branchQuery == query, known?.hasBranch(named: query.text) == true else { return }
    flaw = .init(key: query, value: "Branch already exists")
  }

  // MARK: - Base

  private var defaultBase: OrcaBranch? { standard?.key == source ? standard?.value : nil }

  /// The repository's default comes first.
  public var bases: [OrcaBranch] {
    let first = [defaultBase].compactMap(\.self)
    return first + (listed?.key == source ? listed?.value ?? [] : []).filter { !first.contains($0) }
  }

  /// What fits the typed revision. Until the host has answered, only what is known already.
  public var revisions: [OrcaBranch] {
    guard let query = revisionQuery else { return [] }
    if let found, found.key == query { return found.value }
    return bases.filter { $0.label.range(of: query.text, options: .caseInsensitive) != nil }
  }

  /// The chosen branch, as far as it is known.
  public var baseBranch: OrcaBranch? {
    switch base {
    case .standard: defaultBase
    case .branch(let branch): branch
    case .revision: nil
    }
  }

  public func choose(base: Base) { self.base = base }

  public var revisionQuery: Query? {
    guard case .revision(let text) = base else { return nil }
    let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return typed.isEmpty ? nil : source.map { .init(source: $0, text: typed) }
  }

  /// Nil leaves it to the host.
  private var ref: String? {
    guard case .revision(let text) = base else { return baseBranch?.ref }
    let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return typed.isEmpty ? defaultBase?.ref : typed
  }

  public func loadBases() async {
    guard let source else { return }
    async let first = store.defaultBase(of: source.repository, on: source.host)
    if let all = await store.bases(of: source.repository, on: source.host) {
      listed = .init(key: source, value: all.refs)
    }
    if let own = await first { standard = .init(key: source, value: own) }
  }

  /// Call it after every change: it waits until the typing pauses.
  public func findRevisions() async {
    guard let query = revisionQuery else { return }
    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
    if let all = await store.bases(
      of: query.source.repository, on: query.source.host, matching: query.text)
    {
      found = .init(key: query, value: all.refs)
    }
  }

  // MARK: - Setup

  /// The setup of the branch it starts from. Changes when that has to be read again.
  public var setupQuery: Query? { source.map { .init(source: $0, text: ref ?? "") } }

  public func loadSetup() async {
    guard let query = setupQuery else { return }
    let base = query.text.isEmpty ? nil : query.text
    guard
      let answer = await store.setupPlan(of: query.source.repository, on: query.source.host, base: base)
    else { return }
    plan = .init(key: query.source, value: answer)
  }

  /// The last answer stands while another branch is being looked at.
  private var knownPlan: OrcaSetupPlan? { plan?.key == source ? plan?.value : nil }
  public var hasSetup: Bool { knownPlan?.hasSetup == true }

  /// Nil until the person has said it, where the repository wants to be asked.
  public var setup: OrcaSetupDecision? {
    if let chosenSetup { return chosenSetup }
    switch knownPlan?.policy {
    case .run: return .run
    case .skip: return .skip
    case .ask, nil: return nil
    }
  }

  public func choose(setup: OrcaSetupDecision) { chosenSetup = setup }

  // MARK: - Start

  private var destination: NewTask.Place? {
    guard isNew else {
      return tree.flatMap { store.isOffline($0.id) ? nil : .existing($0.id) }
    }
    guard let host, host.availability.isUsable, let repository, OrcaBranch.isName(name), issue == nil,
      ref?.hasPrefix("-") != true, !hasSetup || setup != nil
    else { return nil }
    return .newWorktree(
      source: host.id,
      NewOrcaWorktree(
        repository: repository, repositoryHost: "local", name: name, branch: name, base: ref,
        setup: hasSetup ? chosenSetup ?? .inherit : .inherit))
  }

  private var task: NewTask? {
    guard let destination else { return nil }
    guard tool == .agent else { return NewTask(.terminal, in: destination) }
    guard let agent = pick.agent, pick.offers(pick.surface) else { return nil }
    return NewTask(.agent(agent, pick.surface, pick.selection), in: destination)
  }

  /// Somebody typed something that is not used yet, or has to know how it ended.
  public var isUnfinished: Bool { isStarting || problem != nil || !name.isEmpty }

  public var canStart: Bool { !isStarting && !store.isStarting && !store.busy && task != nil }

  /// - Returns: Nil when nothing started. `problem` or `issue` then says why.
  @discardableResult
  public func start() async -> LaunchReport? {
    guard canStart, let task else { return nil }
    let use = tool == .agent ? pick.use : nil
    isStarting = true
    problem = nil
    defer { isStarting = false }
    if let report = await store.start(task) {
      if let use { store.launches.record(use) }
      return report
    }
    problem = store.error ?? "Couldn’t start it"
    await checkBranch()
    return nil
  }
}
