import Foundation

/// RateLimitWindow and named RateLimitBucket. Percentages denote consumption.
public struct OrcaQuotaWindow: Equatable, Sendable {
  public let label: String
  public let percent: Double
  public let resetsAt: Date?
  public let resetDescription: String?

  init?(_ value: JSONValue?, fallback: String) {
    guard let value, let used = value["usedPercent"]?.doubleValue, used.isFinite else { return nil }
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
    guard !quotas.isEmpty else { return nil }
    provider = name
    accountID = id
    email = account?["email"]?.stringValue?.nonEmpty
    displayName = account?["displayName"]?.stringValue?.nonEmpty
    providerAccount = account?["providerAccountId"]?.stringValue?.nonEmpty
    organization =
      account?["organizationUuid"]?.stringValue?.nonEmpty
      ?? account?["workspaceAccountId"]?.stringValue?.nonEmpty
      ?? account?["workspaceLabel"]?.stringValue?.nonEmpty
    plan = limits["planType"]?.stringValue?.nonEmpty
    updatedAt = limits["updatedAt"]?.doubleValue ?? 0
    cached = limits["status"]?.stringValue != "ok"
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
    func append(_ limits: JSONValue, inactive: String? = nil) {
      guard let provider = limits["provider"]?.stringValue else { return }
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
      if let id {
        account = owner?["accounts"]?.arrayValue?.first { $0["id"]?.stringValue == id }
      } else if target?["runtime"]?.stringValue != "wsl" {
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

  public func accounts(refresh: Bool = false, fallbackSession: String? = nil, summaryOnly: Bool = false)
    async throws
    -> [OrcaAccountUsage]
  {
    do {
      let raw = try await transport.call(
        method: "accounts.list",
        params: refresh ? ["refreshUsage": true] : (summaryOnly ? [:] : ["refreshStaleUsage": true]),
        timeoutSeconds: refresh ? 48 : 12)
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
