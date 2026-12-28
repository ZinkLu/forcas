import Foundation

/// How sending an answer goes. The chat, the pop-up and the drawer draw it for the same question.
public enum BotItemAnswerStatus: Equatable, Sendable {
  public enum Problem: Equatable, Sendable {
    /// The Bot asks something else now. What was chosen no longer fits.
    case changed
    case closed
    case missing
    /// Only the paired connection may answer.
    case offline
    case needsUpdate
    /// It is not known whether the answer arrived. Sending again can't answer twice.
    case unsent(String?)
  }

  case sending
  /// The host has it. The card changes only when the item says so.
  case sent
  /// A different participant answered before this client could send.
  case answeredElsewhere
  case failed(Problem)

  /// Nothing can be chosen meanwhile.
  public var isLocked: Bool { self == .sending || self == .sent || self == .answeredElsewhere }

  public var problem: Problem? { if case .failed(let problem) = self { problem } else { nil } }
}

extension BotItemAnswerStatus.Problem {
  public init(_ error: any Error) {
    switch (error as? OrcaRpcError)?.situation {
    case "item_changed": self = .changed
    case "item_closed": self = .closed
    case "not_found": self = .missing
    case "method_not_found": self = .needsUpdate
    default: self = .unsent((error as? OrcaRpcError)?.hostMessage)
    }
  }

  /// - Parameter short: For the drawer, which is 208 points wide.
  public func text(short: Bool = false) -> String {
    switch self {
    case .changed: short ? "Question changed" : "The question changed. Choose again."
    case .closed: "This item is closed"
    case .missing: "This item was deleted"
    case .offline: "Connect to answer"
    case .needsUpdate: short ? "Update Orca to answer" : "Update Orca to answer here."
    case .unsent(let message): message ?? "Couldn’t send your answer"
    }
  }

  public var canRetry: Bool {
    switch self {
    case .offline, .unsent: true
    case .changed, .closed, .missing, .needsUpdate: false
    }
  }
}
