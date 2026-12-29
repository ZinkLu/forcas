import Foundation

/// Orca emits these edges once, after committing the turn to the host journal.
public struct OrcaTurnCompletion: Equatable, Sendable {
  public struct Identity: Hashable, Sendable {
    public let host: String
    public let workspace: String
    public let session: String
    public let turn: String
  }

  public let id: Identity
  public let completedAt: Double
  public let withoutAssistantMessage: Bool
  public let lastAssistantMessage: String?

  /// The chat index may still contain the previous reply when the completion arrives.
  public func preview(fallback: String?) -> String? {
    withoutAssistantMessage ? nil : lastAssistantMessage ?? fallback
  }

  /// Unknown outcomes, silent turns and requests awaiting a decision must not
  /// appear as a successful completion in the island.
  public init?(_ value: JSONValue) {
    guard value["outcome"]?.stringValue == "success",
      value["awaitingUser"]?.boolValue != true, value["quiet"]?.boolValue != true,
      let scope = value["scope"],
      let host = scope["executionHostId"]?.stringValue, !host.isEmpty,
      let workspace = scope["workspaceId"]?.stringValue, !workspace.isEmpty,
      let session = value["sessionId"]?.stringValue, !session.isEmpty,
      let turn = value["turnId"]?.stringValue, !turn.isEmpty,
      let timestamp = value["completedAt"]?.doubleValue, timestamp.isFinite, timestamp >= 0
    else { return nil }
    self.id = Identity(host: host, workspace: workspace, session: session, turn: turn)
    completedAt = timestamp
    withoutAssistantMessage = value["withoutAssistantMessage"] == true
    lastAssistantMessage = withoutAssistantMessage ? nil : value.nonemptyString("lastAssistantMessage")
  }
}
