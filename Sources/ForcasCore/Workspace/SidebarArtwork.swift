import Foundation
import OrcaProtocol
import os

/// Disk cache shared across launches. Keys are scoped to the authenticated server and the
/// host's upload revision or content ID. Unversioned misses remain retryable.
public actor SidebarArtwork {
  public static let shared = SidebarArtwork()
  private static let injectedRoots = OSAllocatedUnfairLock<[URL]>(initialState: [])

  /// Called by the embedding shell so `ForcasCore` never hardcodes bundle names.
  public static func configureResourceRoots(_ roots: [URL]) {
    injectedRoots.withLock { $0 = roots }
  }

  private let cache: RemoteFileCache
  private let explicitResources: URL?
  private var missed: [RemoteFileCache.Key: ContinuousClock.Instant] = [:]

  private func shouldRead(_ key: RemoteFileCache.Key) -> Bool {
    if let last = missed[key], last.duration(to: .now) < .seconds(30) { return false }
    if missed.count >= 512 {
      missed = missed.filter { $0.value.duration(to: .now) < .seconds(30) }
    }
    missed[key] = .now
    return true
  }
  init(
    cache: RemoteFileCache = RemoteFileCache(
      directory: URL.cachesDirectory.appending(path: "ai.forcas.app/Sidebar"),
      byteLimit: 32 * 1024 * 1024, countLimit: 256), resources: URL? = nil
  ) {
    self.cache = cache
    self.explicitResources = resources
  }

  private var resourceRoots: [URL] {
    if let explicitResources { return [explicitResources] }
    let configured = Self.injectedRoots.withLock { $0 }
    if !configured.isEmpty { return configured }
    return Bundle.main.resourceURL.map { [$0] } ?? []
  }

  private func read(_ key: RemoteFileCache.Key) async -> Data? {
    guard let url = await cache.lookup(key) else { return nil }
    return try? Data(contentsOf: url)
  }

  public func mascot(_ id: String) -> Data? {
    guard id.count == 2, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
      return nil
    }
    for root in resourceRoots {
      let file = root.appending(path: "Assets/BotMascots/\(id).webp")
      if let data = try? Data(contentsOf: file) { return data }
    }
    return nil
  }

  private func uploadKey(_ bot: OrcaBot, scope: String) -> RemoteFileCache.Key? {
    guard let avatar = bot.avatar, avatar.hasPrefix("upload:") else { return nil }
    return .init(
      host: scope, path: "bot/\(bot.id).png",
      revision: avatar + "|" + (bot.avatarRevision ?? ""))
  }

  func remember(_ picture: OrcaBotPicture, for bot: OrcaBot, scope: String) async {
    guard let key = uploadKey(bot, scope: scope) else { return }
    missed[key] = nil
    _ = try? await cache.store(picture.png, for: key)
  }

  func bot(_ bot: OrcaBot, scope: String, client: any OrcaUnaryRpcTransport) async -> Data? {
    if let avatar = bot.avatar, avatar.hasPrefix("mascot:") {
      return mascot(String(avatar.dropFirst(7)))
    }
    guard let key = uploadKey(bot, scope: scope) else { return nil }
    if let data = await read(key) { return data }
    guard !Task.isCancelled, shouldRead(key),
      let data = try? await CompanionRPC(client).readAvatar(for: bot), !Task.isCancelled
    else { return nil }
    missed[key] = nil
    _ = try? await cache.store(data, for: key)
    return data
  }

  func projects(_ ids: [String], scope: String, client: any OrcaUnaryRpcTransport) async
    -> [String: OrcaProjectIcon]
  {
    var icons: [String: OrcaProjectIcon] = [:]
    func key(_ id: String) -> RemoteFileCache.Key {
      .init(host: scope, path: "repo", revision: id)
    }
    for id in ids {
      if let data = await read(key(id)) {
        icons[id] = OrcaProjectIcon(.string(String(decoding: data, as: UTF8.self)))
      }
    }
    let missing = ids.filter { icons[$0] == nil && shouldRead(key($0)) }
    for index in stride(from: 0, to: missing.count, by: 16) {
      let batch = missing.dropFirst(index).prefix(16)
      guard !Task.isCancelled else { break }
      guard
        let reply = try? await client.call(
          method: "sidebarInputs.repoIcons",
          params: ["ids": .array(batch.map(JSONValue.string))], timeoutSeconds: 5)
      else { continue }
      for item in reply["icons"]?.arrayValue ?? [] {
        guard let id = item["id"]?.stringValue, batch.contains(id),
          let url = item["dataUrl"]?.stringValue, url.hasPrefix("data:image/"),
          url.utf8.count <= 16_384, let icon = OrcaProjectIcon(.string(url))
        else { continue }
        missed[key(id)] = nil
        icons[id] = icon
        _ = try? await cache.store(Data(url.utf8), for: key(id))
      }
    }
    return icons
  }
}

extension ForcasStore {
  private var missingBotArtwork: [OrcaBot] {
    bots.filter {
      $0.hostId == "local" && botAvatarData[$0.id] == nil
        && ($0.avatar?.hasPrefix("upload:") == true || $0.avatar?.hasPrefix("mascot:") == true)
    }
  }

  func resolveBotArtwork() {
    guard let client = transport, let scope = currentIdentity, artworkTask == nil else { return }
    let missing = missingBotArtwork
    guard !missing.isEmpty else { return }
    let epoch = connectionID
    let artwork = artwork
    artworkTask = Task(priority: .utility) { [weak self] in
      defer {
        if let self, self.connectionID == epoch {
          self.artworkTask = nil
          // Another list may have arrived while the previous versions were being read.
          if !Task.isCancelled, self.missingBotArtwork.contains(where: { !missing.contains($0) }) {
            self.resolveBotArtwork()
          }
        }
      }
      await withTaskGroup(of: (OrcaBot, Data?).self) { group in
        for offset in stride(from: 0, to: missing.count, by: 4) {
          for bot in missing.dropFirst(offset).prefix(4) {
            group.addTask { (bot, await artwork.bot(bot, scope: scope, client: client)) }
          }
          for await (bot, data) in group {
            guard let self, !Task.isCancelled, self.connectionID == epoch else {
              group.cancelAll()
              return
            }
            if let data, self.bots.contains(bot) { self.botAvatarData[bot.id] = data }
          }
        }
      }
    }
  }

  func resolveProjectArtwork(_ catalog: WorkspaceCatalog) {
    let ids = Set(catalog.projects.compactMap(\.iconID))
    if repoIcons.keys.contains(where: { !ids.contains($0) }) {
      repoIcons = repoIcons.filter { ids.contains($0.key) }
    }
    let missing = ids.subtracting(repoIcons.keys)
    guard !missing.isEmpty, let scope = currentIdentity, let client = transport,
      repoArtworkTask == nil
    else { return }
    let epoch = connectionID
    repoArtworkTask = Task(priority: .utility) { [weak self] in
      let result = await SidebarArtwork.shared.projects(Array(missing), scope: scope, client: client)
      guard let self, !Task.isCancelled, epoch == connectionID else { return }
      repoArtworkTask = nil
      let current = Set(navigation.catalog?.projects.compactMap(\.iconID) ?? [])
      let update = result.filter { current.contains($0.key) }
      if !update.isEmpty { repoIcons.merge(update) { _, new in new } }
    }
  }

  func icon(for project: OrcaProject) -> OrcaProjectIcon? {
    project.iconID.flatMap { repoIcons[$0] } ?? project.icon
  }
}
