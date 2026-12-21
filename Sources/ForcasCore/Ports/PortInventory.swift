import Combine
import Foundation
import OrcaProtocol

public struct ForwardedPort: Identifiable, Equatable, Sendable {
  public struct Key: Hashable, Sendable {
    let server: String
    let endpoint: Endpoint
  }

  public enum State: String, Sendable {
    case listening = "Local listener found"
    case inactive = "No matching listener seen"
    case unverified = "Listener unknown"
    case conflict = "Shared local port"
  }

  struct Endpoint: Hashable, Sendable {
    let remoteHost: String
    let remotePort: Int
    let localPort: Int

    init?(_ raw: JSONValue, paired: Bool) {
      guard let remote = raw["remotePort"]?.intValue, (1...65535).contains(remote),
        let local = raw["localPort"]?.intValue, (1...65535).contains(local),
        let host = raw["remoteHost"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
        !host.isEmpty, host.count <= 256, !host.contains(where: { $0.isWhitespace || !$0.isASCII }),
        host.rangeOfCharacter(from: .controlCharacters) == nil
      else { return nil }
      let normalized = host == "[::1]" ? "::1" : host.lowercased()
      guard !paired || ["localhost", "127.0.0.1", "::1"].contains(normalized) else { return nil }
      remoteHost = normalized
      remotePort = remote
      localPort = local
    }
  }

  public let id: Key
  public let state: State
  public var remoteHost: String { id.endpoint.remoteHost }
  public var remotePort: Int { id.endpoint.remotePort }
  public var localPort: Int { id.endpoint.localPort }
  public var remoteAddress: String {
    let host = remoteHost.contains(":") && !remoteHost.hasPrefix("[") ? "[\(remoteHost)]" : remoteHost
    return "\(host):\(remotePort)"
  }
  // Both SSH and paired-runtime listeners are explicitly bound to IPv4 loopback by Orca.
  public var localAddress: String { "127.0.0.1:\(localPort)" }
}

public struct PortServer: Identifiable, Equatable, Sendable {
  public enum Kind: String, Sendable {
    case local = "Local"
    case ssh = "SSH"
    case environment = "Paired"
  }

  public enum Connection: String, Sendable {
    case online = "Online"
    case offline = "Offline"
    case unknown = "Unknown"
    case failed = "Load failed"
    case connecting = "Connecting"
    case deploying = "Starting relay"
    case reconnecting = "Reconnecting"
    case blocked = "Blocked"
    case authFailed = "Auth failed"
    case reconnectFailed = "Reconnect failed"
    case connectionError = "Connection error"
    case provisioning = "Provisioning"
    case suspended = "Suspended"
    case waking = "Waking"

    static func ssh(_ target: JSONValue) -> Self {
      switch target["connectionStatus"]?.stringValue {
      case "connected": return .online
      case "disconnected": return .offline
      case "connecting": return .connecting
      case "deploying-relay": return .deploying
      case "reconnecting": return .reconnecting
      case "auth-failed": return .authFailed
      case "reconnection-failed": return .reconnectFailed
      case "error": return .connectionError
      default: return target["connected"]?.boolValue.map { $0 ? .online : .offline } ?? .unknown
      }
    }

    static func paired(_ host: JSONValue) -> Self {
      switch host["health"]?.stringValue {
      case "available": return .online
      case "disconnected": return .offline
      case "connecting": return .connecting
      case "blocked": return .blocked
      case "error": return .connectionError
      case "provisioning": return .provisioning
      case "suspended": return .suspended
      case "waking": return .waking
      default: return .unknown
      }
    }
  }

  public let id: String
  public let name: String
  public let kind: Kind
  public let connection: Connection
  public let forwards: [ForwardedPort]
  public let issue: String?
  var identity: Data?
  var linkedSSH: String?
  var linkConflict = false

  public enum MappingCoverage: Sendable, Equatable {
    case empty, complete, partial, unavailable
  }

  public var mappingCoverage: MappingCoverage {
    if issue != nil { return forwards.isEmpty ? .unavailable : .partial }
    return forwards.isEmpty ? .empty : .complete
  }
}

public struct PortSnapshot: Equatable, Sendable {
  public let servers: [PortServer]
  public let issues: [String]
  var missingMappingSources = false
  public var count: Int { servers.reduce(0) { $0 + $1.forwards.count } }
  // A status lookup can fail even when the saved registry was read completely.
  public var hasCompleteMappingCount: Bool {
    !missingMappingSources && servers.allSatisfy { $0.issue == nil }
  }
  public var isPartial: Bool { !issues.isEmpty || !hasCompleteMappingCount }
  public var listening: Int { servers.flatMap(\.forwards).filter { $0.state == .listening }.count }

  struct Source: Sendable {
    let id: String
    let name: String
    let kind: PortServer.Kind
    let connection: PortServer.Connection
    let entries: [JSONValue]
    var issue: String?
    var identity: Data?
    var linkedSSH: String?
    var linkConflict = false
  }

  /// Match saved routes only. A listener alone cannot identify a remote destination.
  static func merge(
    _ sources: [Source], listeners: Set<Int>?, issues: [String], missingMappingSources: Bool = false
  ) -> Self {
    var seen = Set<String>()
    let unique = sources.filter { seen.insert($0.id).inserted }
    var claims: [Int: Int] = [:]
    let parsed = unique.map { source -> ([ForwardedPort.Endpoint], Bool) in
      let valid = source.entries.compactMap {
        ForwardedPort.Endpoint($0, paired: source.kind == .environment)
      }
      let endpoints = Set(valid).sorted {
        ($0.remotePort, $0.remoteHost, $0.localPort) < ($1.remotePort, $1.remoteHost, $1.localPort)
      }
      for entry in endpoints { claims[entry.localPort, default: 0] += 1 }
      return (endpoints, valid.count < source.entries.count)
    }
    let rows = zip(unique, parsed).map { source, routes -> PortServer in
      let forwards = routes.0.map { route -> ForwardedPort in
        let state: ForwardedPort.State
        if claims[route.localPort, default: 0] > 1 {
          state = .conflict
        } else if let listeners, source.connection != .failed {
          if !listeners.contains(route.localPort) {
            state = .inactive
          } else {
            // A matching port on a disconnected SSH server can belong to something else.
            // Never turn process-level evidence into attribution or a reachability test.
            let relevant =
              source.connection == .online
              || (source.kind == .environment && source.connection == .unknown)
            state = relevant ? .listening : .unverified
          }
        } else {
          state = .unverified
        }
        return ForwardedPort(id: .init(server: source.id, endpoint: route), state: state)
      }
      return PortServer(
        id: source.id, name: source.name, kind: source.kind, connection: source.connection,
        forwards: forwards, issue: source.issue ?? (routes.1 ? "Invalid mapping skipped" : nil),
        identity: source.identity, linkedSSH: source.linkedSSH, linkConflict: source.linkConflict
      )
    }
    var uniqueIssues = Set<String>()

    return Self(
      servers: rows.sorted { lhs, rhs in
        if lhs.forwards.isEmpty != rhs.forwards.isEmpty { return rhs.forwards.isEmpty }
        if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
        let order = lhs.name.localizedStandardCompare(rhs.name)
        return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
      },
      issues: issues.filter { uniqueIssues.insert($0).inserted },
      missingMappingSources: missingMappingSources
    )
  }
}

/// The verified local desktop's existing stream may expose paired host health.
public struct LocalPortSession: Sendable {
  let runtimeID: String
  let client: any OrcaUnaryRpcTransport
}

public protocol PortInventoryReading: Sendable {
  func read() async -> PortSnapshot
  func read(using session: LocalPortSession?) async -> PortSnapshot
}

extension PortInventoryReading {
  public func read(using session: LocalPortSession?) async -> PortSnapshot { await read() }
}

@MainActor
public final class PortOverview: ObservableObject {
  @Published public private(set) var snapshot: PortSnapshot?
  @Published public private(set) var isRefreshing = false
  @Published public private(set) var updatedAt: Date?
  // Direct E2EE presence and Desktop's cached relay health are different facts.
  // Neither proves whether a saved forward actually works.
  @Published public private(set) var connectedHostIDs = Set<String>()
  weak var directory: WorkspaceDirectory?
  private let reader: any PortInventoryReading
  private var pendingRefresh = false
  private var session: LocalPortSession?
  private var generation = UUID()
  private var observer: UUID?
  private var scheduled: Task<Void, Never>?

  public init(reader: any PortInventoryReading = LocalPortInventory()) {
    self.reader = reader
  }

  func setLocalSession(_ next: LocalPortSession?) {
    guard next != nil || session != nil else { return }
    session = next
    generation = UUID()
    sourceChanged()
  }

  /// Re-read the authoritative catalog instead of applying stale or out-of-order event labels.
  func sourceChanged() {
    if updatedAt != nil { updatedAt = nil }
    guard let observer else { return }
    if isRefreshing {
      pendingRefresh = true
      return
    }
    guard scheduled == nil else { return }
    scheduled = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      guard let self, observer == self.observer else { return }
      await self.refresh()
      if observer == self.observer { self.scheduled = nil }
    }
  }

  public func refreshIfStale(maxAge: TimeInterval = 5) async {
    guard !isRefreshing, updatedAt.map({ Date().timeIntervalSince($0) < maxAge }) != true else { return }
    await refresh()
  }

  public func refresh() async {
    guard !Task.isCancelled else { return }
    if isRefreshing {
      pendingRefresh = true
      return
    }
    isRefreshing = true
    defer {
      isRefreshing = false
      if pendingRefresh { sourceChanged() }
    }
    repeat {
      pendingRefresh = false
      let request = generation
      let result = await reader.read(using: session)
      guard !Task.isCancelled else { return }
      guard request == generation else { continue }
      let connected = directory?.connectedHostIDs(in: result) ?? []
      if result != snapshot { snapshot = result }
      if connected != connectedHostIDs { connectedHostIDs = connected }
      updatedAt = Date()
    } while pendingRefresh
  }

  /// One owner for the sidebar count, inspector and full list. Keep event
  /// invalidation fast but poll less when only the sidebar count is visible.
  public func observe(summaryOnly: Bool = false) async {
    let id = UUID()
    observer = id
    scheduled?.cancel()
    scheduled = nil
    defer {
      if observer == id {
        observer = nil
        scheduled?.cancel()
        scheduled = nil
      }
    }
    while !Task.isCancelled, id == observer {
      await refresh()
      do {
        try await Task.sleep(
          for: .seconds(summaryOnly ? 15 : 2),
          tolerance: summaryOnly ? .seconds(2) : .milliseconds(250))
      } catch { return }
    }
  }
}
