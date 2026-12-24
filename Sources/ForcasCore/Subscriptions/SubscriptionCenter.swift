import Combine
import Foundation
import OrcaProtocol

/// The usage of every account on every host. Orca knows only its own computer, so hosts are merged here.
@MainActor
public final class SubscriptionCenter: ObservableObject {
  /// In card order.
  @Published public private(set) var entries: [Subscription] = []
  @Published public private(set) var hostCount = 0
  @Published public private(set) var refreshing = false
  /// The last refresh brought nothing, and there is no earlier reading to show.
  @Published public private(set) var hasFailed = false
  /// Hosts whose numbers are old or missing.
  @Published public private(set) var silent: [SilentHost] = []
  /// Accounts with an open eye. They appear in both Usage views of the sidebar.
  @Published public private(set) var pinnedIDs: [String]
  /// Show in Notch. It does not depend on the eyes.
  @Published public var showInPill: Bool {
    didSet { preferences.save(showInPill, key: "subscriptions.visible") }
  }
  public var pinned: [Subscription] { entries.filter { pinnedIDs.contains($0.id) } }

  private let preferences: any PreferencesStoring
  /// Saved ids of all accounts ever seen, so one that is hidden or offline keeps its place.
  private var order: [String]
  private var snapshots: [String: HostQuotas] = [:]
  private var owners: [String: Data?] = [:]
  /// Every host that Orca lists, connected or not.
  private var hosts: [(id: String, label: String, isOffline: Bool)] = []
  /// Connected hosts whose last answer was an error.
  private var unanswered = Set<String>()
  private var refreshID = UUID()
  private var streams: [String: Task<Void, Never>] = [:]
  /// Hosts whose stream has answered. They are not asked again.
  private var streamed = Set<String>()
  /// Hosts that were read once on this connection.
  private var known = Set<String>()
  private var epochs: [String: UUID] = [:]
  private var refreshed: [String: ContinuousClock.Instant] = [:]
  private var revisions: [String: Int] = [:]

  public init(preferences: any PreferencesStoring = UserDefaults.standard, initial: [HostQuotas] = []) {
    self.preferences = preferences
    let pinned = preferences.stringArray(forKey: "subscriptions.pinned") ?? []
    pinnedIDs = pinned
    order = preferences.stringArray(forKey: "subscriptions.order") ?? pinned
    showInPill = preferences.bool(forKey: "subscriptions.visible")
    hostCount = initial.count
    silent = initial.filter { !$0.isOnline }.map {
      .init(label: $0.label, isOffline: true, readAt: $0.newest)
    }
    if !initial.isEmpty { arrange(Subscription.merge(initial)) }
  }

  public func togglePin(_ id: String) {
    if let entry = entries.first(where: { $0.id == id }), pinnedIDs.contains(where: entry.answers(to:)) {
      pinnedIDs.removeAll(where: entry.answers(to:))
    } else if pinnedIDs.contains(id) {
      pinnedIDs.removeAll { $0 == id }
    } else {
      pinnedIDs.append(id)
    }
    preferences.save(pinnedIDs, key: "subscriptions.pinned")
  }

  /// Drops a card in front of another one, or last without one.
  public func move(_ id: String, before next: String?) {
    guard id != next, let entry = entries.first(where: { $0.id == id }) else { return }
    let ids = order.filter(entry.answers(to:))
    order.removeAll(where: entry.answers(to:))
    let target = entries.first { $0.id == next }.flatMap(position(of:))
    order.insert(contentsOf: ids, at: target ?? order.endIndex)
    preferences.save(order, key: "subscriptions.order")
    arrange(entries)
  }

  public func stop() {
    refreshID = UUID()
    pause()
    known.removeAll()
    snapshots.removeAll()
    owners.removeAll()
    hosts.removeAll()
    unanswered.removeAll()
    refreshed.removeAll()
    hostCount = 0
    epochs.removeAll()
    entries = []
    silent = []
    hasFailed = false
    refreshing = false
  }

  /// Nobody is looking. A host keeps asking the providers for as long as someone is subscribed.
  func pause() {
    for stream in streams.values { stream.cancel() }
    streams.removeAll()
    streamed.removeAll()
  }

  /// - Parameters:
  ///   - manual: A person asked. Every provider is read again.
  ///   - summaryOnly: Take what each host already has, and leave it at that.
  public func refresh(_ directory: WorkspaceDirectory, manual: Bool = false, summaryOnly: Bool = false) async
  {
    guard !Task.isCancelled else { return }
    let ticket = UUID()
    refreshID = ticket
    refreshing = true
    defer {
      if ticket == refreshID {
        refreshing = false
        if !Task.isCancelled { hasFailed = snapshots.isEmpty }
      }
    }
    let connected = follow(directory.sources)
    var quick = Set<String>()
    await withTaskGroup(of: (String, UUID, Int, HostQuotas?).self) { group in
      for source in connected {
        guard let client = source.session.transport else { continue }
        let id = source.id
        let epoch = source.session.connectionID
        let label = Self.label(source)
        let fallback =
          !summaryOnly && source.session.activeSessionStatus?.agent == "codex"
            && !source.session.workspaceSuspended ? source.session.activeSessionId : nil
        if !summaryOnly, let socket = source.session.wsClient { listen(to: socket, id: id, label: label) }
        if !manual {
          if streamed.contains(id) { continue }
          if let last = refreshed[id], last.duration(to: .now) < .seconds(15) { continue }
        }
        let version = revisions[id, default: 0]
        // A stream that has just begun brings everything newer than what the host already has.
        let cached = summaryOnly || (!manual && streams[id] != nil && known.insert(id).inserted)
        if cached { quick.insert(id) }
        group.addTask {
          let readings = try? await OrcaUsageClient(client).accounts(
            refresh: manual, fallbackSession: fallback, summaryOnly: cached)
          return (id, epoch, version, readings.map { HostQuotas(id: id, label: label, accounts: $0) })
        }
      }
      for await (id, epoch, version, result) in group {
        guard ticket == refreshID, !Task.isCancelled, epochs[id] == epoch,
          revisions[id, default: 0] == version
        else { continue }
        if let result {
          if !quick.contains(id) { refreshed[id] = .now }
          snapshots[id] = result
          unanswered.remove(id)
        } else {
          unanswered.insert(id)
        }
        publish()
      }
    }
  }

  private static func label(_ source: WorkspaceSource) -> String { source.isLocal ? "Local" : source.label }

  /// Compares the hosts with those of the last refresh, and returns the ones that answer now.
  private func follow(_ sources: [WorkspaceSource]) -> [WorkspaceSource] {
    let connected = sources.filter { $0.available && $0.session.connectionStatus.isConnected }
    if hostCount != connected.count { hostCount = connected.count }
    let live = Dictionary(uniqueKeysWithValues: connected.map { ($0.id, $0.session.connectionID) })
    for id in epochs.keys where live[id] != epochs[id] {
      streams.removeValue(forKey: id)?.cancel()
      streamed.remove(id)
      unanswered.remove(id)
      known.remove(id)
      refreshed[id] = nil
    }
    epochs = live
    hosts = sources.map { ($0.id, Self.label($0), $0.isOffline) }
    // A host that Orca no longer lists is gone. So is one whose id now belongs to another computer.
    let current = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.session.remoteIdentity) })
    snapshots = snapshots.filter { id, _ in current[id].map { $0 == owners[id] ?? nil } ?? false }
    owners = current
    publish()
    return connected
  }

  private func listen(to socket: any OrcaStreamingRpcTransport, id: String, label: String) {
    guard streams[id] == nil, let epoch = epochs[id] else { return }
    streams[id] = Task { [weak self] in
      await Self.watch(socket) { [weak self] accounts in
        guard let self, !Task.isCancelled, self.epochs[id] == epoch else { return }
        self.revisions[id, default: 0] += 1
        self.streamed.insert(id)
        self.unanswered.remove(id)
        self.snapshots[id] = .init(id: id, label: label, accounts: accounts)
        self.publish()
      }
      guard let self, !Task.isCancelled, self.epochs[id] == epoch else { return }
      self.streams[id] = nil
      self.streamed.remove(id)
    }
  }

  private func publish() {
    for id in snapshots.keys { snapshots[id]?.isOnline = epochs[id] != nil }
    arrange(Subscription.merge(hosts.compactMap { snapshots[$0.id] }))
    let quiet = hosts.compactMap { host -> SilentHost? in
      let last = snapshots[host.id]
      guard host.isOffline || last?.isOnline == false || unanswered.contains(host.id) else { return nil }
      return SilentHost(label: host.label, isOffline: epochs[host.id] == nil, readAt: last?.newest)
    }
    if silent != quiet { silent = quiet }
    if hasFailed, !snapshots.isEmpty { hasFailed = false }
  }

  private func position(of entry: Subscription) -> Int? { order.firstIndex(where: entry.answers(to:)) }

  /// A new account goes last, the fullest first. After that only a person moves a card.
  private func arrange(_ accounts: [Subscription]) {
    var order = order
    var eyes = pinnedIDs
    for entry in accounts {
      Self.adopt(entry, in: &order, appending: true)
      Self.adopt(entry, in: &eyes, appending: false)
    }
    if order != self.order {
      self.order = order
      preferences.save(order, key: "subscriptions.order")
    }
    if eyes != pinnedIDs {
      pinnedIDs = eyes
      preferences.save(eyes, key: "subscriptions.pinned")
    }
    let places = accounts.map { (entry: $0, place: position(of: $0) ?? .max) }
    let next = places.sorted { $0.place < $1.place }.map(\.entry)
    if entries != next { entries = next }
  }

  /// An account can gain or lose its organization when a host comes or goes. Saving each id it had keeps
  /// its place either way.
  private static func adopt(_ entry: Subscription, in ids: inout [String], appending: Bool) {
    let index = ids.firstIndex(where: entry.answers(to:))
    guard let index = index ?? (appending ? ids.endIndex : nil), !ids.contains(entry.id) else { return }
    ids.insert(entry.id, at: index)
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
