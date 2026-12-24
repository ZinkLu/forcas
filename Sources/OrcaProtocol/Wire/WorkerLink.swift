import Foundation

/// Only wire-provided party addresses are navigable. A display name alone never identifies a worker.
public struct WorkerLink: Equatable, Sendable, Hashable {
  public let address: String
  public let messageIds: [String]

  public init?(address: String, messageIds: [String] = []) {
    guard !address.isEmpty, address.utf8.count <= 4096,
      address.rangeOfCharacter(from: .controlCharacters) == nil,
      messageIds.count <= 50, messageIds.allSatisfy({ !$0.isEmpty && $0.utf16.count <= 256 })
    else { return nil }
    self.address = address
    self.messageIds = messageIds
  }

  public init?(dispatch: String) {
    guard !dispatch.isEmpty else { return nil }
    self.init(address: "dispatch:" + dispatch)
  }

  /// Nil for the address of a chat or a terminal, which has no record of its own.
  public var dispatchId: String? {
    address.hasPrefix("dispatch:") ? String(address.dropFirst("dispatch:".count)) : nil
  }

  public var params: [String: JSONValue] {
    var fields: [String: JSONValue] = ["address": .string(address)]
    if !messageIds.isEmpty { fields["messageIds"] = .array(messageIds.map(JSONValue.string)) }
    return fields
  }
}
