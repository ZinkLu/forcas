import Foundation

/// What a host lets Forcas do with a Bot's items.
public enum BotItemAccess: Equatable, Sendable {
  /// Items cannot be read here: the host is too old, or the connection speaks for an Agent.
  case hidden
  /// The host is too old to check which question an answer is for.
  case readOnly
  case answers(namesRequest: Bool, skips: Bool)

  /// Orca treats the local Unix socket as an Agent, and only the owner reads and answers items.
  public init(_ capabilities: OrcaHostCapabilities?, paired: Bool) {
    guard paired, let capabilities, capabilities.has(.botItems) else {
      self = .hidden
      return
    }
    guard capabilities.has(.answerNamesQuestion) else {
      self = .readOnly
      return
    }
    self = .answers(
      namesRequest: capabilities.has(.answerNamesRequest), skips: capabilities.has(.answerSkips))
  }

  public var canAnswer: Bool {
    guard case .answers = self else { return false }
    return true
  }

  public var canManageStatus: Bool { self != .hidden }
}

public struct BotItemsClient: Sendable {
  private let transport: any OrcaUnaryRpcTransport

  public init(_ transport: any OrcaUnaryRpcTransport) { self.transport = transport }

  /// Every open item and the newest closed ones.
  public func list(bot: String, closedLimit: Int? = nil) async throws -> BotItemPage {
    var params: [String: JSONValue] = ["botId": .string(bot), "summary": true]
    if let closedLimit { params["closedLimit"] = .int(Int64(min(50, max(1, closedLimit)))) }
    return try await page(params)
  }

  public func closed(bot: String, after cursor: String) async throws -> BotItemPage {
    try await page([
      "botId": .string(bot), "summary": true, "closedOnly": true, "closedCursor": .string(cursor)
    ])
  }

  /// Items missing from the reply were deleted.
  public func items(_ uids: [String], bot: String) async throws -> BotItemPage {
    try await page([
      "botId": .string(bot), "summary": true, "uids": .array(uids.prefix(100).map(JSONValue.string))
    ])
  }

  public func show(_ uid: String, before: String? = nil) async throws -> BotItemDetail {
    var params: [String: JSONValue] = ["item": .string(uid), "newest": true]
    if let before { params["before"] = .string(before) }
    let reply = try await transport.call(method: "bots.items.owner.show", params: params, timeoutSeconds: 8)
    guard let detail = BotItemDetail(reply), detail.item.uid == uid else {
      throw OrcaRpcError.invalidResponse
    }
    return detail
  }

  /// `question` keeps an answer from reaching a newer question. `request` makes a repeat return the first
  /// comment instead of posting another. Leave out what the host does not support: it refuses the request.
  @discardableResult
  public func answer(
    _ answer: BotItemAnswer, item uid: String, question: String, request: String?, skips: Bool
  ) async throws -> String? {
    var params: [String: JSONValue] = [
      "item": .string(uid), "text": .string(answer.text), "questionId": .string(question)
    ]
    if let request { params["requestId"] = .string(request) }
    if skips, !answer.skipped.isEmpty {
      params["skipped"] = .array(answer.skipped.map { .int(Int64($0)) })
    }
    let reply = try await transport.call(
      method: "bots.items.owner.comment", params: params, timeoutSeconds: 15)
    return reply.nonemptyString("eventId")
  }

  /// Moves one item to a new status. Older hosts require a reason on Cancel; pass `cancelWithoutReason`
  /// from host capabilities so older hosts never refuse a clean cancel.
  public func setStatus(
    _ status: BotItemStatus, of uid: String, bot: String, note: String? = nil,
    cancelWithoutReason: Bool = true
  ) async throws {
    var params: [String: JSONValue] = [
      "botId": .string(bot), "items": .array([.string(uid)]), "status": .string(status.rawValue)
    ]
    let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
    if status == .waiting {
      if let trimmed, !trimmed.isEmpty { params["note"] = .string(trimmed) }
    } else if let trimmed, !trimmed.isEmpty {
      params["reason"] = .string(trimmed)
    } else if status == .canceled, !cancelWithoutReason {
      params["reason"] = .string("Canceled")
    }
    _ = try await transport.call(method: "bots.items.owner.status", params: params, timeoutSeconds: 15)
  }

  /// Snoozes an item until `until`, or unsnoozes when `until` is nil.
  public func snooze(_ uid: String, othersLastEventId: String, until: Date?, bot: String) async throws {
    let untilValue: JSONValue =
      until.map { .int(Int64(($0.timeIntervalSince1970 * 1000).rounded())) } ?? .null
    let params: [String: JSONValue] = [
      "botId": .string(bot),
      "items": .array([["item": .string(uid), "othersLastEventId": .string(othersLastEventId)]]),
      "until": untilValue
    ]
    _ = try await transport.call(method: "bots.items.owner.snooze", params: params, timeoutSeconds: 15)
  }

  private func page(_ params: [String: JSONValue]) async throws -> BotItemPage {
    let reply = try await transport.call(method: "bots.items.owner.list", params: params, timeoutSeconds: 15)
    guard let page = BotItemPage(reply) else { throw OrcaRpcError.invalidResponse }
    return page
  }
}
