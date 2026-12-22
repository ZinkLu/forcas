import CryptoKit
import Foundation
import OrcaProtocol

/// The last reading of every account on one host.
public struct HostQuotas: Equatable, Sendable, Identifiable {
  public let id: String
  public let label: String
  public let accounts: [OrcaAccountUsage]
  public let readAt: Date
  /// False while the host can't be asked. Its last reading stays.
  public var isOnline: Bool

  public init(
    id: String, label: String, accounts: [OrcaAccountUsage], readAt: Date = .now, isOnline: Bool = true
  ) {
    self.id = id
    self.label = label
    self.accounts = accounts
    self.readAt = readAt
    self.isOnline = isOnline
  }
}

/// One account, with every host it is signed in on.
public struct Subscription: Equatable, Sendable, Identifiable {
  public let id: String
  public let account: OrcaAccountUsage
  public let hosts: [String]
  /// Those of `hosts` that can't be asked now.
  public let offlineHosts: [String]
  /// How full the fullest window is.
  public let percent: Int
  /// Every host is offline and every window in the last reading has begun again since.
  public let awaitsReset: Bool
  /// Other ids this account is saved under: the one for a host that leaves out the organization, and those
  /// of earlier versions.
  let aliases: [String]

  public var isOffline: Bool { offlineHosts.count == hosts.count }
  public var title: String {
    let name =
      ["opencode-go": "OpenCode Go", "minimax": "MiniMax"][account.provider] ?? account.provider.capitalized
    return [name, account.plan?.capitalized].compactMap { $0 }.joined(separator: " ")
  }

  func answers(to id: String) -> Bool { id == self.id || aliases.contains(id) }

  /// The fullest account comes first. Host-local ids are never compared across hosts.
  public static func merge(_ hosts: [HostQuotas], now: Date = .now) -> [Self] {
    struct Reading {
      let host: HostQuotas
      let usage: OrcaAccountUsage
    }
    let readings = hosts.flatMap { host in host.accounts.map { Reading(host: host, usage: $0) } }
    var scopes: [String: Set<String>] = [:]
    for identity in readings.compactMap(\.usage.identity) {
      if let scope = identity.scope { scopes[owner(identity), default: []].insert(scope) }
    }
    var groups: [String: [Reading]] = [:]
    var loose: [String: String] = [:]
    for reading in readings {
      let key: String
      if let identity = reading.usage.identity {
        // Orca's own rule: with the organization missing on one side, the same email is the same account.
        // It can't say which one if that email has several.
        let known = scopes[owner(identity)] ?? []
        let only = known.count == 1 ? known.first : nil
        key = seal([identity.provider, "mail:" + identity.email, identity.scope ?? only ?? ""])
        if only != nil { loose[key] = seal([identity.provider, "mail:" + identity.email, ""]) }
      } else {
        key = seal([
          reading.usage.provider, "host:\(reading.host.id):\(reading.usage.accountID ?? "system")", ""
        ])
      }
      groups[key, default: []].append(reading)
    }
    return groups.compactMap { key, group -> Self? in
      // A failed read repeats old numbers under a new time.
      guard
        let best = group.max(by: {
          ($0.usage.cached ? 0 : 1, $0.usage.updatedAt) < ($1.usage.cached ? 0 : 1, $1.usage.updatedAt)
        })
      else { return nil }
      var labels: [String] = []
      for reading in group where !labels.contains(reading.host.label) { labels.append(reading.host.label) }
      let online = Set(group.filter(\.host.isOnline).map(\.host.label))
      let current = best.usage.windows.filter { !online.isEmpty || !$0.hasReset(at: now) }
      var aliases = loose[key].map { [$0] } ?? []
      for reading in group {
        let old = legacyID(reading.usage, host: reading.host.id)
        if old != key, !aliases.contains(old) { aliases.append(old) }
      }
      return Self(
        id: key, account: best.usage, hosts: labels, offlineHosts: labels.filter { !online.contains($0) },
        percent: Int((OrcaQuotaWindow.fullest(of: current)?.percent ?? 0).rounded()),
        awaitsReset: current.isEmpty && !best.usage.windows.isEmpty, aliases: aliases)
    }
    .sorted {
      if $0.percent != $1.percent { return $0.percent > $1.percent }
      return ($0.title, $0.id) < ($1.title, $1.id)
    }
  }

  private static func owner(_ identity: OrcaUsageIdentity) -> String {
    identity.provider + "\0" + identity.email
  }

  /// Ids are saved. A hash keeps emails out of the preferences.
  private static func seal(_ parts: [String]) -> String {
    let material = parts.map { "\($0.utf8.count):\($0)" }.joined()
    return Data(SHA256.hash(data: Data(material.utf8))).base64EncodedString()
  }

  /// How versions before 4 named an account. Saved choices are found again through it.
  private static func legacyID(_ usage: OrcaAccountUsage, host: String) -> String {
    let owner =
      usage.providerAccount.map { "user:" + $0 }
      ?? usage.email.map { "mail:" + $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
      ?? "host:\(host):\(usage.accountID ?? "system")"
    return seal([usage.provider, owner, usage.organization ?? ""])
  }
}
