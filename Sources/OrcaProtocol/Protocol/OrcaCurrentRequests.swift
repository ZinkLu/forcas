import Foundation

/// The history tail is not an authority for prompts outside its page. The
/// current-requests marker names one complete, paginated operational snapshot.
public struct OrcaRequestMarker: Equatable, Sendable {
  public static let capability = "agent-session.current-requests.v1"
  public let session: String
  public let epoch: String
  public let publisher: String
  public let revision: Int
  public let owner: String
  public let version: String

  public init?(_ value: JSONValue?) {
    guard let value, value["contract"]?.stringValue == Self.capability,
      let session = value["sessionId"]?.stringValue, !session.isEmpty,
      let epoch = value["epoch"]?.stringValue, !epoch.isEmpty,
      let publisher = value["publisher"]?.stringValue, !publisher.isEmpty,
      let revision = value["revision"]?.intValue, revision >= 0,
      let owner = value["owner"]?.stringValue, !owner.isEmpty,
      let version = value["version"]?.stringValue, !version.isEmpty
    else { return nil }
    self.session = session
    self.epoch = epoch
    self.publisher = publisher
    self.revision = revision
    self.owner = owner
    self.version = version
  }

  public func read(from client: any OrcaUnaryRpcTransport) async throws -> (Self, [OrcaChatItem]) {
    var marker = self
    var cursor = 0
    var json = Data()
    let deadline = ContinuousClock.now.advanced(by: .seconds(20))
    for _ in 0..<128 {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw OrcaRpcError.timeout }
      let part = try await client.call(
        method: "agentSession.currentRequests",
        params: [
          "sessionId": .string(session), "version": .string(marker.version), "cursor": .int(Int64(cursor))
        ], timeoutSeconds: 6)
      guard let actual = Self(part["marker"]), actual.session == session, actual.epoch == epoch else {
        throw OrcaRpcError.invalidResponse
      }
      if part["restart"]?.boolValue == true {
        guard actual.version != marker.version else { throw OrcaRpcError.invalidResponse }
        marker = actual
        cursor = 0
        json.removeAll(keepingCapacity: true)
        continue
      }
      guard actual == marker, let text = part["json"]?.stringValue,
        text.utf8.count + json.count <= 4 * 1_024 * 1_024
      else { throw OrcaRpcError.invalidResponse }
      json.append(contentsOf: text.utf8)
      if part["nextCursor"] == .null {
        guard let items = try JSONValue.decode(from: json).arrayValue else {
          throw OrcaRpcError.invalidResponse
        }
        var ids = Set<String>()
        let parsed = try items.map { raw -> OrcaChatItem in
          guard let item = OrcaChatItem.parse(raw), ids.insert(item.id).inserted, item.isPendingPrompt,
            raw["body"]?["resolution"]?["state"]?.stringValue == "pending"
          else { throw OrcaRpcError.invalidResponse }
          return item
        }
        return (marker, parsed)
      }
      guard let next = part["nextCursor"]?.intValue, next > cursor else { throw OrcaRpcError.invalidResponse }
      cursor = next
    }
    throw OrcaRpcError.invalidResponse
  }
}

extension OrcaChatItem {
  public var isPendingPrompt: Bool {
    switch kind {
    case .approval(_, _, _, "pending", _), .question(_, _, "pending", _): true
    default: false
    }
  }

  static func approvalDetails(_ body: JSONValue, title: String) -> String? {
    var seen: Set<String> = [title]
    let components = [
      body["detail"], body["description"], body["decisionReason"], body["blockedPath"],
      body["matchedAskRule"]?["ruleContent"], body["subject"]?["filePath"], body["subject"]?["text"],
      body["subject"]?["url"]
    ]
    let lines = components.compactMap { $0?.stringValue }.filter { !$0.isEmpty && seen.insert($0).inserted }
    return lines.isEmpty ? nil : lines.joined(separator: "\n")
  }
}
