import Foundation

/// The Agent a message or a staged pick names, with the model and effort chosen for it.
public struct OrcaChatTarget: Sendable, Equatable, Hashable {
  public let agent: String
  public let selection: OrcaChatSelection?

  public init(agent: String, selection: OrcaChatSelection? = nil) {
    self.agent = agent
    self.selection = selection
  }

  /// The host validates this strictly. It takes no permission mode.
  public var json: JSONValue {
    var fields: [String: JSONValue] = ["agent": .string(agent)]
    if let selection { fields["options"] = .object(selection.options) }
    return .object(fields)
  }
}

/// Names the Agent of one send. A host that is not told applies whatever pick is staged on the chat,
/// even one another client made and never sent. That moves the chat to a different Agent, and turns a
/// steer into a queued message that switches after the turn.
public enum OrcaSendTarget {
  /// Call it before the payload is hashed, because the host hashes these fields too.
  ///
  /// - Parameters:
  ///   - agent: The Agent the host published for this chat. A guess here would ask the host to switch.
  ///   - target: The Agent the person switched to, or nil to stay on `agent`.
  public static func name(
    in fields: inout [String: JSONValue], agent: String?, target: OrcaChatTarget? = nil,
    capabilities: OrcaModelCapabilities?
  ) {
    guard capabilities?.switchProvider == true, let agent, !agent.isEmpty else { return }
    if let target, target.agent != agent {
      // The pick carries its own model. Values chosen for the old Agent would be refused.
      fields["targetSelection"] = target.json
      fields["selection"] = nil
      fields["options"] = nil
      return
    }
    fields["targetSelection"] = ["agent": .string(agent)]
    if fields["selection"] != nil || fields["options"] != nil {
      fields["optionsAgent"] = .string(agent)
    }
  }
}
