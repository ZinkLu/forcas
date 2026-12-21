import Combine
import CryptoKit
import Foundation
import OrcaProtocol

public struct HostQuotas: Equatable, Sendable {
  public let id: String
  public let label: String
  public let accounts: [OrcaAccountUsage]
  public init(id: String, label: String, accounts: [OrcaAccountUsage]) {
    self.id = id
    self.label = label
    self.accounts = accounts
  }
}

public struct Subscription: Equatable, Sendable, Identifiable {
  public let id: String
  public private(set) var account: OrcaAccountUsage
  public private(set) var hosts: [String]
  public var percent: Int { Int((account.windows.first?.percent ?? 0).rounded()) }
  public var title: String {
    let name =
      ["opencode-go": "OpenCode Go", "minimax": "MiniMax"][account.provider] ?? account.provider.capitalized
    return [name, account.plan?.capitalized].compactMap { $0 }.joined(separator: " ")
  }

  /// Never merge unknown or server-local IDs across hosts. An organization scopes an email.
  public static func merge(_ hosts: [HostQuotas]) -> [Self] {
    var results: [String: Self] = [:]
    for host in hosts {
      for reading in host.accounts {
        let owner =
          reading.providerAccount.map { "user:" + $0 }
          ?? reading.email.map { "mail:" + $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
          ?? "host:\(host.id):\(reading.accountID ?? "system")"
        let parts = [reading.provider, owner, reading.organization ?? ""]
        let material = parts.map { "\($0.utf8.count):\($0)" }.joined()
        let key = Data(SHA256.hash(data: Data(material.utf8))).base64EncodedString()
        var item = results[key] ?? Self(id: key, account: reading, hosts: [])
        if !item.hosts.contains(host.label) { item.hosts.append(host.label) }
        if item.account.updatedAt < reading.updatedAt
          || (item.account.updatedAt == reading.updatedAt && item.account.cached && !reading.cached)
        {
          item.account = reading
        }
        results[key] = item
      }
    }
    return results.values.sorted {
      if $0.percent != $1.percent { return $0.percent > $1.percent }
      return ($0.title, $0.id) < ($1.title, $1.id)
    }
  }
}

@MainActor
public final class SubscriptionCenter: ObservableObject {
  @Published public private(set) var entries: [Subscription] = []
  @Published public private(set) var hostCount = 0
  @Published public private(set) var refreshing = false
  @Published public private(set) var pinnedIDs: [String]
  @Published public var showInPill: Bool {
    didSet { preferences.save(showInPill, key: "subscriptions.visible") }
  }
  public var pinned: [Subscription] {
    pinnedIDs.compactMap { key in entries.first { $0.id == key } }
  }
  private let preferences: any PreferencesStoring
  private var snapshots: [String: HostQuotas] = [:]
  private var ordering: [String] = []
  private var refreshID = UUID()
  private var streams: [String: Task<Void, Never>] = [:]
  private var epochs: [String: UUID] = [:]
  private var refreshed: [String: ContinuousClock.Instant] = [:]
  private var revisions: [String: Int] = [:]

  public init(preferences: any PreferencesStoring = UserDefaults.standard, initial: [HostQuotas] = []) {
    self.preferences = preferences
    pinnedIDs = preferences.stringArray(forKey: "subscriptions.pinned") ?? []
    showInPill = preferences.bool(forKey: "subscriptions.visible")
    entries = Subscription.merge(initial)
    hostCount = initial.count
  }

  public func togglePin(_ id: String) {
    if pinnedIDs.contains(id) { pinnedIDs.removeAll { $0 == id } } else { pinnedIDs.append(id) }
    preferences.save(pinnedIDs, key: "subscriptions.pinned")
  }

  public func stop() {
    refreshID = UUID()
    for stream in streams.values { stream.cancel() }
    streams.removeAll()
    snapshots.removeAll()
    refreshed.removeAll()
    hostCount = 0
    epochs.removeAll()
    entries = []
    refreshing = false
  }

  public func refresh(_ directory: WorkspaceDirectory, manual: Bool = false, summaryOnly: Bool = false) async
  {
    guard !Task.isCancelled else { return }
    let ticket = UUID()
    refreshID = ticket
    refreshing = true
    defer { if ticket == refreshID { refreshing = false } }
    let sources = directory.sources

    ordering = sources.map(\.id)
    let connected = sources.filter { $0.available && $0.session.connectionStatus.isConnected }
    if hostCount != connected.count { hostCount = connected.count }
    let live = Dictionary(uniqueKeysWithValues: connected.map { ($0.id, $0.session.connectionID) })
    for key in epochs.keys where live[key] != epochs[key] {
      streams.removeValue(forKey: key)?.cancel()
      snapshots[key] = nil
      refreshed[key] = nil
    }
    epochs = live
    publish()
    await withTaskGroup(of: (String, UUID, Int, HostQuotas?).self) { group in
      for source in connected {
        guard let client = source.session.transport else { continue }
        let id = source.id
        let epoch = source.session.connectionID
        let label = source.isLocal ? "Local" : source.label
        let fallback =
          !summaryOnly && source.session.activeSessionStatus?.agent == "codex"
            && !source.session.workspaceSuspended ? source.session.activeSessionId : nil
        if !manual, let last = refreshed[id], last.duration(to: .now) < .seconds(15) { continue }
        let version = revisions[id, default: 0]
        if !summaryOnly, let socket = source.session.wsClient, streams[id] == nil {
          streams[id] = Task { [weak self] in
            await Self.watch(socket) { [weak self] accounts in
              guard let self, self.epochs[id] == epoch else { return }
              self.revisions[id, default: 0] += 1
              self.refreshed[id] = .now
              self.snapshots[id] = .init(id: id, label: label, accounts: accounts)
              self.publish()
            }
            if self?.epochs[id] == epoch { self?.streams[id] = nil }
          }
        }
        group.addTask {
          let readings = try? await OrcaUsageClient(client).accounts(
            refresh: manual, fallbackSession: fallback, summaryOnly: summaryOnly)
          return (id, epoch, version, readings.map { HostQuotas(id: id, label: label, accounts: $0) })
        }
      }
      for await (id, epoch, version, result) in group {
        guard ticket == refreshID, !Task.isCancelled, epochs[id] == epoch, let result,
          revisions[id, default: 0] == version
        else { continue }
        if !summaryOnly { refreshed[id] = .now }
        snapshots[id] = result
        publish()
      }
    }
  }

  private func publish() {
    let next = Subscription.merge(ordering.compactMap { snapshots[$0] })
    if entries != next { entries = next }
  }

  private static func watch(
    _ client: any OrcaStreamingRpcTransport,
    onUpdate: @MainActor ([OrcaAccountUsage]) -> Void
  ) async {
    let (events, sink) = AsyncStream<JSONValue>.makeStream(bufferingPolicy: .bufferingNewest(8))
    guard
      let id = try? await client.subscribe(
        method: "accounts.subscribe",
        onFrame: { frame in
          if frame.ok, let result = frame.result, result["type"]?.stringValue != "end" {
            sink.yield(result)
          } else {
            sink.finish()
          }
        })
    else { return }
    var subscription: String?
    for await event in events {
      if let key = event["subscriptionId"]?.stringValue { subscription = key }
      if let accounts = OrcaAccountUsage.parse(event) { onUpdate(accounts) }
    }
    await client.cancelLocalStream(requestId: id)
    if let subscription {
      _ = await Task {
        try? await client.call(
          method: "accounts.unsubscribe", params: ["subscriptionId": .string(subscription)], timeoutSeconds: 3
        )
      }.value
    }
  }
}
