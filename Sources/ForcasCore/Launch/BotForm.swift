import Foundation
import Observation
import OrcaProtocol

/// A Bot to make on one of the hosts. What was typed stays when something fails.
@MainActor
@Observable
public final class BotForm {
  public var name = "" {
    didSet {
      if name.count > NewOrcaBot.longestName { name = String(name.prefix(NewOrcaBot.longestName)) }
    }
  }
  /// No Agent leaves it to the host, and its model with it.
  public let pick: AgentPick
  public var avatar = BotAvatarDraft()
  public private(set) var isCreating = false
  /// Why the last try failed, mostly in the host's own words.
  public private(set) var problem: String?
  private let store: CompanionStore
  private var chosenHost: String?
  private var chosenPermission: OrcaPermissionMode?

  public init(in store: CompanionStore) {
    self.store = store
    pick = AgentPick(store, for: .bot)
    pick.place = { [weak self] in self?.host.map { .init(host: $0.id) } }
  }

  public var hosts: [LaunchHost] { store.launchHosts(for: [.createBot]) }

  public var host: LaunchHost? {
    let hosts = hosts
    return hosts.first { $0.id == chosenHost } ?? store.preferredHost(among: hosts)
  }

  public func choose(host: String) { chosenHost = host }

  /// What this Agent's chats can be limited to. Empty when it is the host's choice, or never asks.
  public var permissions: [OrcaPermissionMode] { pick.agent.map(ChatAgentSupport.permissions) ?? [] }

  /// Nil follows the host's own setting.
  public var permission: OrcaPermissionMode? {
    chosenPermission.flatMap { permissions.contains($0) ? $0 : nil }
  }

  public func choose(permission: OrcaPermissionMode?) { chosenPermission = permission }

  /// Somebody typed a name that is not used yet, or has to know how it ended.
  public var isUnfinished: Bool { isCreating || problem != nil || !name.isEmpty || avatar.changed }

  public var canCreate: Bool {
    !isCreating && !store.busy && host?.availability.isUsable == true && pick.botAgentAvailable
      && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// The window moves to the new Bot unless somebody went elsewhere meanwhile.
  @discardableResult
  public func create() async -> OrcaBot? {
    guard canCreate, let host else { return nil }
    isCreating = true
    problem = nil
    defer { isCreating = false }
    let bot = await store.createBot(
      NewOrcaBot(
        name: name, agent: pick.agent, launch: pick.selection, permission: permission,
        mascot: avatar.mascot),
      sourceID: host.id, picture: avatar.upload)
    if bot == nil { problem = store.error ?? "Couldn’t create the Bot" }
    return bot
  }
}
