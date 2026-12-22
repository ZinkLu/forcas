import Foundation

/// RateLimitWindow and named RateLimitBucket. Percentages denote consumption.
public struct OrcaQuotaWindow: Equatable, Sendable {
  public let label: String
  public let percent: Double
  public let resetsAt: Date?
  public let resetDescription: String?
  /// Money spent past the plan, not a window of time.
  public let isExtra: Bool

  /// The window began again after this reading, so its percentage says nothing any more.
  public func hasReset(at now: Date = .now) -> Bool { resetsAt.map { $0 <= now } ?? false }

  /// The window that runs out first. Money spent past the plan counts only when there is nothing else.
  public static func fullest(of windows: [Self]) -> Self? {
    let timed = windows.filter { !$0.isExtra }
    return (timed.isEmpty ? windows : timed).max { $0.percent < $1.percent }
  }

  init?(_ value: JSONValue?, fallback: String) {
    guard let value, let used = value["usedPercent"]?.doubleValue, used.isFinite else { return nil }
    isExtra = fallback == "Extra"
    percent = min(100, max(0, used))
    resetsAt = value["resetsAt"]?.doubleValue.map { Date(timeIntervalSince1970: $0 / 1000) }
    resetDescription = value["resetDescription"]?.stringValue?.nonEmpty
    let minutes = value["windowMinutes"]?.intValue ?? 0
    let duration =
      minutes > 0
      ? (minutes.isMultiple(of: 1440)
        ? "\(minutes / 1440)d" : (minutes.isMultiple(of: 60) ? "\(minutes / 60)h" : "\(minutes)m")) : fallback
    label =
      value["name"]?.stringValue?.nonEmpty ?? value["windowName"]?.stringValue?.nonEmpty
      ?? (fallback == "Fable" ? "Fable" : duration)
  }
}

/// One provider account, the same on every host. A host makes up its own account ids, so they never count.
public struct OrcaUsageIdentity: Hashable, Sendable {
  public let provider: String
  public let email: String
  /// Claude's organization or Codex's account. Nil when a host did not say which organization it is.
  public let scope: String?

  fileprivate init?(provider: String, account: JSONValue?) {
    guard
      let email = account?["email"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased().nonEmpty
    else { return nil }
    switch provider {
    case "claude": scope = account?["organizationUuid"]?.stringValue?.nonEmpty
    case "codex":
      // One address can belong to several accounts. A second row is better than a wrong merge.
      guard let id = account?["providerAccountId"]?.stringValue?.nonEmpty else { return nil }
      scope = id
    case "antigravity": scope = nil
    default: return nil
    }
    self.provider = provider
    self.email = email
  }
}

/// Money left on an account that pays as it goes.
public struct OrcaPrepaidBalance: Equatable, Sendable {
  public struct Entry: Equatable, Sendable {
    public let currency: String
    public let total: Double
  }
  public let entries: [Entry]

  init?(_ raw: JSONValue?) {
    let entries = (raw?["entries"]?.arrayValue ?? []).compactMap { row -> Entry? in
      guard let currency = row["currencyCode"]?.stringValue?.nonEmpty,
        let total = row["total"]?.doubleValue, total.isFinite
      else { return nil }
      return Entry(currency: currency, total: total)
    }
    guard !entries.isEmpty else { return nil }
    self.entries = entries
  }
}

/// What an API key cost today, read from the logs on its host.
public struct OrcaAPISpend: Equatable, Sendable {
  public let day: String
  /// Nil when nothing had a price.
  public let dollars: Double?
  /// Some of today's use has no price, so it cost more than this.
  public let isPartial: Bool
  public let tokens: Int

  init?(_ raw: JSONValue?) {
    guard let day = raw?["day"]?.stringValue?.nonEmpty else { return nil }
    self.day = day
    let cost = raw?["costUsd"]?.doubleValue
    dollars =
      raw?["pricesKnown"]?.boolValue == false ? nil : cost.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    isPartial = raw?["partlyUnpriced"]?.boolValue ?? false
    tokens = max(0, raw?["tokens"]?.intValue ?? 0)
  }
}

/// Only retain display data and stable attribution, never the complete account response.
public struct OrcaAccountUsage: Equatable, Sendable {
  public let provider: String
  public let accountID: String?
  public let providerAccount: String?
  public let organization: String?
  public let email: String?
  public let displayName: String?
  public let plan: String?
  public let windows: [OrcaQuotaWindow]
  public let updatedAt: Double
  public let cached: Bool
  /// Nil when the host does not say whose account this is. The reading then belongs to that host alone.
  public let identity: OrcaUsageIdentity?
  public let balance: OrcaPrepaidBalance?
  public let spend: OrcaAPISpend?

  public var fullest: OrcaQuotaWindow? { OrcaQuotaWindow.fullest(of: windows) }

  private init?(_ limits: JSONValue, account: JSONValue?, id: String?) {
    guard let name = limits["provider"]?.stringValue?.nonEmpty else { return nil }
    var quotas = [("session", "5h"), ("weekly", "7d"), ("monthly", "30d"), ("fableWeekly", "Fable")]
      .compactMap {
        OrcaQuotaWindow(limits[$0.0], fallback: $0.1)
      }
    quotas += (limits["buckets"]?.arrayValue ?? []).compactMap { OrcaQuotaWindow($0, fallback: "Quota") }
    if let extra = limits["extraUsage"], extra["enabled"]?.boolValue == true,
      let spent = extra["spentPercent"],
      let quota = OrcaQuotaWindow(
        ["usedPercent": spent, "resetsAt": extra["resetsAt"] ?? .null], fallback: "Extra")
    {
      quotas.append(quota)
    }
    let email = account?["email"]?.stringValue?.nonEmpty
    let status = limits["status"]?.stringValue
    balance = OrcaPrepaidBalance(limits["prepaidBalance"])
    spend = OrcaAPISpend(limits["apiSpend"])
    // A host reports every provider it knows. Without a login there is no account to show.
    guard !quotas.isEmpty || balance != nil || spend != nil || email != nil || status == "ok" else {
      return nil
    }
    provider = name
    accountID = id
    self.email = email
    identity = OrcaUsageIdentity(provider: name, account: account)
    displayName = account?["displayName"]?.stringValue?.nonEmpty
    providerAccount = account?["providerAccountId"]?.stringValue?.nonEmpty
    organization =
      account?["organizationUuid"]?.stringValue?.nonEmpty
      ?? account?["workspaceAccountId"]?.stringValue?.nonEmpty
      ?? account?["workspaceLabel"]?.stringValue?.nonEmpty
    plan = limits["planType"]?.stringValue?.nonEmpty
    updatedAt = limits["updatedAt"]?.doubleValue ?? 0
    cached = status != "ok"
    windows = quotas
  }

  /// Accept accounts.list, accounts.subscribe ready/snapshot, or the older session-scoped response.
  public static func parse(_ raw: JSONValue) -> [Self]? {
    let snapshot = raw["snapshot"] ?? raw
    guard let state = snapshot["rateLimits"] else { return nil }
    if let account = snapshot["account"], snapshot["status"]?.stringValue == "ok" {
      return Self(state, account: account, id: nil).map { [$0] } ?? []
    }
    guard let fields = state.objectValue else { return nil }
    var result: [Self] = []
    /// Antigravity keeps its accounts beside the reading instead of in a list of its own.
    func appendAntigravity(_ limits: JSONValue) {
      let saved = state["antigravityAccounts"]?.arrayValue ?? []
      let known = limits["usageMetadata"]?["account"]?["email"]?.stringValue?.nonEmpty
      let active =
        known.map { mail in saved.first { $0["email"]?.stringValue == mail } }
        ?? saved.first { $0["active"]?.boolValue == true }
      let account = active ?? known.map { ["email": .string($0)] }
      if let usage = Self(limits, account: account, id: active?["accountId"]?.stringValue) {
        result.append(usage)
      }
      for row in saved where row != active {
        guard let limits = row["rateLimits"],
          let usage = Self(limits, account: row, id: row["accountId"]?.stringValue)
        else { continue }
        result.append(usage)
      }
    }
    func append(_ limits: JSONValue, inactive: String? = nil) {
      guard let provider = limits["provider"]?.stringValue else { return }
      if provider == "antigravity" { return appendAntigravity(limits) }
      let owner = snapshot[provider]
      let target = state[provider + "Target"]
      let selection = owner?["activeAccountIdsByRuntime"]
      let chosen: JSONValue?
      if target?["runtime"]?.stringValue == "wsl", let distro = target?["wslDistro"]?.stringValue {
        chosen = selection?["wsl"]?[distro]
      } else {
        chosen = selection?["host"] ?? owner?["activeAccountId"]
      }
      let id =
        limits["usageMetadata"]?["readingAccount"]?["accountId"]?.stringValue
        ?? inactive ?? chosen?.stringValue
      let account: JSONValue?
      if let id, id != provider + "-system-default" {
        account = owner?["accounts"]?.arrayValue?.first { $0["id"]?.stringValue == id }
      } else if id != nil || target?["runtime"]?.stringValue != "wsl" {
        account =
          owner?["systemDefault"] ?? [
            "email": owner?["systemDefaultEmail"] ?? .null,
            "organizationUuid": owner?["systemDefaultOrganizationUuid"] ?? .null
          ]
      } else {
        account = nil
      }
      if let usage = Self(limits, account: account, id: id) { result.append(usage) }
    }
    for key in fields.keys.sorted() {
      if let limits = fields[key], limits["provider"] != nil {
        append(limits)
      } else if key.hasPrefix("inactive") && key.hasSuffix("Accounts") {
        for entry in fields[key]?.arrayValue ?? [] {
          if let limits = entry["rateLimits"], let id = entry["accountId"]?.stringValue {
            append(limits, inactive: id)
          }
        }
      }
    }
    return result
  }
}

public struct OrcaUsageClient: Sendable {
  private let transport: any OrcaUnaryRpcTransport

  public init(_ transport: any OrcaUnaryRpcTransport) { self.transport = transport }

  /// Only a person asking for it reads every provider again. The host does that whenever `refreshUsage` is
  /// left out, past each provider's own limits, so every call says which it wants.
  /// - Parameter summaryOnly: Take what the host already has. Otherwise it reads what has gone stale first,
  ///   for up to ten seconds.
  public func accounts(refresh: Bool = false, fallbackSession: String? = nil, summaryOnly: Bool = false)
    async throws
    -> [OrcaAccountUsage]
  {
    var params: [String: JSONValue] = ["refreshUsage": .bool(refresh)]
    if !refresh, !summaryOnly { params["refreshStaleUsage"] = true }
    do {
      let raw = try await transport.call(
        method: "accounts.list", params: params, timeoutSeconds: refresh ? 48 : 15)
      guard let accounts = OrcaAccountUsage.parse(raw) else { throw OrcaRpcError.invalidResponse }
      return accounts
    } catch {
      try Task.checkCancellation()
      guard !summaryOnly, let fallbackSession else { throw error }
      let raw = try await transport.call(
        method: "agentSession.accountUsage",
        params: ["sessionId": .string(fallbackSession)], timeoutSeconds: 45)
      return OrcaAccountUsage.parse(raw) ?? []
    }
  }
}
