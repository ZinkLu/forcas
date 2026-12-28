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

  private func detail(_ item: String, bot: String?, before: String?) async throws -> BotItemDetail {
    var params: [String: JSONValue] = ["item": .string(item), "newest": true]
    if let bot { params["botId"] = .string(bot) }
    if let before { params["before"] = .string(before) }
    let reply = try await transport.call(method: "bots.items.owner.show", params: params, timeoutSeconds: 8)
    guard let detail = BotItemDetail(reply) else { throw OrcaRpcError.invalidResponse }
    return detail
  }

  public func uid(number: Int, bot: String) async throws -> String {
    let item = try await detail(String(number), bot: bot, before: nil).item
    guard item.number == number else { throw OrcaRpcError.invalidResponse }
    return item.uid
  }

  public func show(_ uid: String, bot: String? = nil, before: String? = nil) async throws -> BotItemDetail {
    var page = try await detail(uid, bot: bot, before: before)
    guard page.item.uid == uid else { throw OrcaRpcError.invalidResponse }
    // A later comment can leave an older ask pending. "before" is exclusive, so read just the
    // page ending at that event, without walking the history or replacing the newest timeline.
    if before == nil, page.asksElsewhere, let id = page.item.waitingAsk,
      let order = BotItemEvent.order(id), let first = page.earlier.flatMap(BotItemEvent.order),
      order < first, let older = try? await detail(uid, bot: bot, before: "e\(order + 1)"),
      older.item.uid == uid, older.item.waitingAsk == id, older.item.status.isOpen
    {
      page.earlierAsk = older.events.last { $0.id == id }
    }
    return page
  }

  /// `question` keeps an answer from reaching a newer question. `request` makes a repeat return the first
  /// comment instead of posting another. Leave out what the host does not support: it refuses the request.
  @discardableResult
  public func answer(
    _ answer: BotItemAnswer, item uid: String, question: String, request: String?, skips: Bool,
    bot: String? = nil
  ) async throws -> String? {
    var params: [String: JSONValue] = [
      "item": .string(uid), "text": .string(answer.text), "questionId": .string(question)
    ]
    if let bot { params["botId"] = .string(bot) }
    if let request { params["requestId"] = .string(request) }
    if skips, !answer.skipped.isEmpty {
      params["skipped"] = .array(answer.skipped.map { .int(Int64($0)) })
    }
    let reply = try await transport.call(
      method: "bots.items.owner.comment", params: params, timeoutSeconds: 15)
    return reply.nonemptyString("eventId")
  }

  private func page(_ params: [String: JSONValue]) async throws -> BotItemPage {
    let reply = try await transport.call(method: "bots.items.owner.list", params: params, timeoutSeconds: 15)
    guard let page = BotItemPage(reply) else { throw OrcaRpcError.invalidResponse }
    return page
  }
}
