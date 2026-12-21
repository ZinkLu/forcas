import Foundation

/// Shared outcome for compact summaries, tool details and grouped activity.
public enum OrcaToolStatus: Equatable, Sendable {
  case completed, running, failed, stopped
  case other(String)

  public init(_ raw: String, exitCode: Int? = nil) {
    switch raw.lowercased() {
    case "cancelled", "canceled", "interrupted", "stopped": self = .stopped
    case "running", "pending", "in_progress": self = .running
    case "failed", "failure", "error": self = .failed
    default:
      if let exitCode, exitCode != 0 {
        self = .failed
      } else if ["completed", "succeeded", "success"].contains(raw.lowercased()) {
        self = .completed
      } else {
        self = .other(raw.isEmpty || raw == "unknown" ? "Status unknown" : raw)
      }
    }
  }
}

extension OrcaChatItem {
  public var toolStatus: OrcaToolStatus? {
    guard case .toolCall(_, let state, _, _) = kind else { return nil }
    if case .tool(let data) = annotation { return .init(state, exitCode: data.exitCode) }
    return .init(state)
  }
}
