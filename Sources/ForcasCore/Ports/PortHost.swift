import Foundation

/// Presentation only. Routing, listener evidence and conflicts always belong to
/// the original registration. Even identical endpoints from two sources are retained.
public struct PortHost: Identifiable, Equatable, Sendable {
  public let id: String
  public let title: String
  public let sources: [PortServer]
  public let matchedByName: Bool
  public var hasMappings: Bool { sources.contains { !$0.forwards.isEmpty } }
  public var allEmpty: Bool { sources.allSatisfy { $0.mappingCoverage == .empty } }
  public var isLocalDestination: Bool { sources.contains { $0.kind == .local } }

  /// The compact section is deliberately conservative. A missing status or a
  /// failed registration stays visible next to the results that need attention.
  public var confirmedEmptyRemote: Bool {
    guard !sources.isEmpty, !isLocalDestination, allEmpty else { return false }
    return sources.allSatisfy { source in
      switch source.connection {
      case .unknown, .failed, .authFailed, .reconnectFailed, .connectionError, .blocked: false
      case .online, .offline, .connecting, .deploying, .reconnecting, .provisioning, .suspended, .waking: true
      }
    }
  }

  public func sourceSummary(connected: Set<String>) -> String {
    sources.map {
      let status = connected.contains($0.id) ? "Connected" : $0.connection.rawValue
      return "\($0.kind.rawValue) \(status)"
    }.joined(separator: ", ")
  }
}

/// Filters a presentation without rewriting the inventory. A host may match
/// either registration, but port terms must all match a single mapping.
public struct PortQuery: Sendable, Equatable {
  private let words: [String]
  public init(_ input: String) {
    words = input.split(whereSeparator: \.isWhitespace).map(String.init)
  }
  public var isEmpty: Bool { words.isEmpty }

  public func matches(_ host: PortHost) -> Bool {
    isEmpty
      || (host.hasMappings
        ? host.sources.contains { source in source.forwards.contains { matches($0, on: host) } }
        : matches(nil, on: host))
  }

  public func matches(_ forward: ForwardedPort?, on host: PortHost) -> Bool {
    if isEmpty { return true }
    var fields = [host.title] + host.sources.map(\.name)
    if let forward { fields.append(contentsOf: [forward.remoteAddress, forward.localAddress]) }
    return words.allSatisfy { term in fields.contains { $0.localizedStandardContains(term) } }
  }
}

extension PortSnapshot {
  public var displayRows: [PortHost] {
    func key(_ server: PortServer) -> String {
      server.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    let ssh = servers.filter { $0.kind == .ssh }
    let peers = servers.filter { $0.kind == .environment }
    let byName = Dictionary(grouping: ssh, by: key)
    let peerNames = Dictionary(grouping: peers, by: key)
    let ids = Set(ssh.map(\.id))
    var pairs: [String: [PortServer]] = [:]
    var byLabel = Set<String>()
    var placed = Set<String>()
    for peer in peers {
      guard let target = peer.linkedSSH, ids.contains(target) else { continue }
      pairs[target, default: []].append(peer)
      placed.insert(peer.id)
    }
    // Only a unique SSH/paired name pair may share an unverified title.
    for peer in peers where peer.linkedSSH == nil && !peer.linkConflict {
      let label = key(peer)
      guard !label.isEmpty, peerNames[label]?.count == 1, let targets = byName[label],
        targets.count == 1, let target = targets.first, pairs[target.id] == nil
      else { continue }
      pairs[target.id] = [peer]
      byLabel.insert(target.id)
      placed.insert(peer.id)
    }
    var ordinals: [String: Int] = [:]
    let roots = servers.filter { !placed.contains($0.id) }
    let grouped = Dictionary(grouping: roots, by: key)
    let rows: [PortHost] = roots.map { server in
      let label = key(server)
      ordinals[label, default: 0] += 1
      let suffix = (grouped[label]?.count ?? 0) > 1 ? " (\(ordinals[label] ?? 1))" : ""
      return PortHost(
        id: server.id, title: server.name + suffix, sources: [server] + (pairs[server.id] ?? []),
        matchedByName: byLabel.contains(server.id))
    }
    return rows.sorted { lhs, rhs in
      if lhs.hasMappings != rhs.hasMappings { return lhs.hasMappings }
      if (lhs.id == "local") != (rhs.id == "local") { return lhs.id == "local" }
      let order = lhs.title.localizedStandardCompare(rhs.title)
      return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
    }
  }
}
