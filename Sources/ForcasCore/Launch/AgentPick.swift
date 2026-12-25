import Foundation
import Observation
import OrcaProtocol

/// The Agent of a form, how it opens, its model and its effort. What nobody picked here follows the last start
/// of that Agent on the host, and then the host's own defaults.
@MainActor
@Observable
public final class AgentPick {
  enum Purpose {
    case launch
    /// A Bot can leave its Agent to the host, and never follows what was started elsewhere.
    case bot
  }

  /// Where the Agent will run. What can run differs from place to place.
  struct Place: Hashable {
    let host: String
    /// Agents can differ between repositories on Windows.
    var repository: String?
    /// Fewer terminal Agents take a model while their worktree is still being made.
    var isNewWorktree = false
  }

  public struct AgentsQuery: Hashable, Sendable {
    let host: String
    let repository: String?
    let connection: UUID
  }

  public struct ModelsQuery: Hashable, Sendable {
    let host: String
    let agent: String
    /// Some hosts list the efforts of one model at a time.
    let model: String?
    let connection: UUID
  }

  private static let favorites = ["claude", "codex", "antigravity"]

  private let store: CompanionStore
  private let purpose: Purpose
  @ObservationIgnored var place: () -> Place? = { nil }
  private var chosenAgent: String?
  private var chosenSurface: AgentSurface?
  private var chosenModel: String?
  private var chosenEffort: String?
  private var openQuery: ModelsQuery?

  init(_ store: CompanionStore, for purpose: Purpose) {
    self.store = store
    self.purpose = purpose
  }

  private var surfaces: [AgentSurface] { purpose == .bot ? [.chat] : [.chat, .terminal] }

  // MARK: - Agent

  private var known: LaunchAgents? {
    place().flatMap { store.launchCache.agents[.init(host: $0.host, id: $0.repository)]?.value }
  }

  /// Nil until the host has answered.
  public var agents: [LaunchAgent]? {
    known?.rows.filter { purpose == .launch || $0.chat != nil }
  }

  public func canStart(_ agent: LaunchAgent) -> Bool { surfaces.contains(where: agent.canStart) }

  /// Until the host has answered, nothing is known to be missing.
  private func canStart(_ id: String) -> Bool {
    guard let agents else { return true }
    return agents.first { $0.id == id }.map(canStart) ?? false
  }

  /// Nil leaves it to the host, or says that nothing can start there.
  public var agent: String? {
    if let chosenAgent, canStart(chosenAgent) { return chosenAgent }
    guard purpose == .launch, let place = place() else { return nil }
    if let last = store.launches.last(on: place.host)?.agent, canStart(last) { return last }
    guard let known else { return nil }
    if let own = known.defaultAgent, canStart(own) { return own }
    return quick.first(where: canStart)?.id
  }

  /// The three Agents a panel shows by itself: the usual ones, then what else the host has.
  public var quick: [LaunchAgent] {
    guard let agents else {
      return Self.favorites.map { LaunchAgent(id: $0, runsInTerminal: false, chat: nil) }
    }
    let ranked = Self.favorites.compactMap { id in agents.first { $0.id == id } }
    let all = ranked + agents.filter { !Self.favorites.contains($0.id) }
    return Array((all.filter(canStart) + all.filter { !canStart($0) }).prefix(3))
  }

  public var others: [LaunchAgent] {
    let shown = Set(quick.map(\.id))
    return (agents ?? []).filter { !shown.contains($0.id) }
  }

  /// Bots can leave their Agent to the host's own default.
  public var allowsDefault: Bool { purpose == .bot }

  /// The workspace source ID where these Agents run.
  public var hostID: String? { place()?.host }

  /// All Agents reported by the host, ranked with favorites and startable Agents first.
  public var allAgents: [LaunchAgent] {
    guard let agents else { return [] }
    let ranked = Self.favorites.compactMap { id in agents.first { $0.id == id } }
    let rest = agents.filter { !Self.favorites.contains($0.id) }
    let ordered = ranked + rest
    return ordered.filter(canStart) + ordered.filter { !canStart($0) }
  }

  public var availableCount: Int { (agents ?? []).count(where: canStart) }

  /// Up to `limit` quick-access cells for the 2x2 grid. If the active Agent lies outside the top
  /// `limit`, it swaps into the last slot so the selection stays visible beside "All Agents".
  public func quickSlots(limit: Int) -> [LaunchAgent] {
    guard limit > 0 else { return [] }
    let pool = agents == nil ? quick : allAgents
    var slots = Array(pool.prefix(limit))
    if let selected = agent, !slots.contains(where: { $0.id == selected }) {
      let chosen =
        pool.first(where: { $0.id == selected })
        ?? LaunchAgent(id: selected, runsInTerminal: true, chat: nil)
      if slots.count == limit {
        slots[limit - 1] = chosen
      } else {
        slots.append(chosen)
      }
    }
    return slots
  }

  /// The rest follows the Agent, unless it was the one already.
  public func choose(agent: String?) {
    let isSame = agent == self.agent
    chosenAgent = agent
    guard !isSame else { return }
    chosenSurface = nil
    chosenModel = nil
    chosenEffort = nil
  }

  // MARK: - Surface

  public func offers(_ surface: AgentSurface) -> Bool {
    guard surfaces.contains(surface), let agent else { return false }
    return agents.map { $0.first { $0.id == agent }?.canStart(in: surface) == true } ?? true
  }

  public var surface: AgentSurface {
    let allowed = surfaces.filter(offers)
    return [chosenSurface, last?.surface].lazy.compactMap { $0 }.first(where: allowed.contains)
      ?? allowed.first ?? .chat
  }

  public func choose(surface: AgentSurface) { chosenSurface = surface }

  // MARK: - Model and effort

  private var last: LaunchMemory.Use? {
    guard purpose == .launch, let place = place(), let agent else { return nil }
    return store.launches.last(of: agent, on: place.host)
  }

  private var listing: LaunchCache.Known<OrcaModelCatalog>? {
    guard let place = place(), let agent else { return nil }
    return store.launchCache.models[.init(host: place.host, id: agent)]
  }

  private var catalog: OrcaModelCatalog? { listing.flatMap { $0.value.listed ? $0.value : nil } }
  public var models: [OrcaModel] { catalog?.models ?? [] }

  /// The start uses a model that is named here. Orca drops it without a word otherwise.
  public var takesModel: Bool {
    guard let place = place(), let agent else { return false }
    return store.takesModel(agent, in: surface, newWorktree: place.isNewWorktree, on: place.host)
  }

  /// The model that is sent. Nil leaves it to the host.
  private var wantedModel: String? {
    guard takesModel, let id = chosenModel ?? last?.model else { return nil }
    return catalog.map { $0.model(id) != nil } ?? true ? id : nil
  }

  /// The model it will be, as far as the host has said.
  public var model: OrcaModel? {
    guard takesModel else { return nil }
    return catalog?.model(wantedModel ?? catalog?.defaultSelection?.model)
  }

  /// The one to mark as the last used.
  public var lastModel: String? { last?.model }

  public var modelLabel: String {
    if let model { return model.label }
    guard let id = wantedModel else { return "Default" }
    return (id == last?.model ? last?.label : nil) ?? id
  }

  public var efforts: [OrcaModel.Effort] {
    guard let model else { return [] }
    return surface == .chat ? model.efforts : model.terminalEfforts
  }

  public var takesEffort: Bool {
    guard takesModel, let place = place(), let agent,
      store.takesEffort(
        agent, model: wantedModel ?? model?.id, in: surface, newWorktree: place.isNewWorktree, on: place.host)
    else { return false }
    return model.map { !$0.effortsKnown || !efforts.isEmpty } ?? true
  }

  /// The effort that is sent. Nil leaves it to the host.
  private var wantedEffort: String? {
    let id = chosenEffort ?? (chosenModel == nil || chosenModel == last?.model ? last?.effort : nil)
    guard takesEffort, let id else { return nil }
    return model?.effortsKnown != true || efforts.contains { $0.id == id } ? id : nil
  }

  public var effort: String? { wantedEffort ?? model?.defaultEffort }

  public var effortLabel: String {
    guard let effort else { return "Default" }
    return efforts.first { $0.id == effort }?.label ?? effort.capitalized
  }

  public func choose(model: String) { chosenModel = model }
  public func choose(effort: String) { chosenEffort = effort }

  /// What to send. Nil leaves both to the host.
  public var selection: OrcaChatSelection? {
    let effort = wantedEffort
    guard let id = wantedModel ?? (effort == nil ? nil : model?.id) else { return nil }
    return OrcaChatSelection(model: id, effort: effort)
  }

  /// Nil for a Bot, and before there is an Agent.
  var use: LaunchMemory.Use? {
    guard purpose == .launch, let place = place(), let agent else { return nil }
    let pick = selection
    return .init(
      host: place.host, agent: agent, surface: surface, model: pick?.model,
      label: pick == nil ? nil : modelLabel, effort: pick?.effort)
  }

  // MARK: - Loading

  /// Changes when the host has to be asked again. Nil while it is away.
  public var agentsQuery: AgentsQuery? {
    guard let place = place(), let connection = store.connection(of: place.host) else { return nil }
    return .init(host: place.host, repository: place.repository, connection: connection)
  }

  public func loadAgents() async {
    guard let query = agentsQuery else { return }
    let key = LaunchCache.Repository(host: query.host, id: query.repository)
    guard store.launchCache.agents[key]?.isFresh(on: query.connection) != true,
      let answer = await store.launchAgents(on: query.host, repository: query.repository)
    else { return }
    store.launchCache.agents[key] = .init(answer, on: query.connection)
  }

  public var modelsQuery: ModelsQuery? {
    guard takesModel, let place = place(), let agent, let connection = store.connection(of: place.host)
    else { return nil }
    let id = wantedModel ?? model?.id
    let isOpen = catalog?.model(id)?.effortsKnown == false || (id != nil && listing?.model == id)
    return .init(host: place.host, agent: agent, model: isOpen ? id : nil, connection: connection)
  }

  /// The host is being asked about what is chosen now.
  public var isLoadingModels: Bool { openQuery.map { $0 == modelsQuery } ?? false }

  public func loadModels() async {
    guard let query = modelsQuery else { return }
    let key = LaunchCache.Agent(host: query.host, id: query.agent)
    if let known = store.launchCache.models[key], known.isFresh(on: query.connection), known.value.listed,
      query.model == nil || known.model == query.model
    {
      return
    }
    openQuery = query
    let answer = await store.launchModels(of: query.agent, on: query.host, selected: query.model)
    if openQuery == query { openQuery = nil }
    guard let answer else { return }
    store.launchCache.models[key] = .init(answer, on: query.connection, model: query.model)
  }
}
