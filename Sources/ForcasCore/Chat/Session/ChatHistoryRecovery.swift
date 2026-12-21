import Foundation
import OrcaProtocol

/// Why a structured history read failed, judged only from Orca's typed reply.
///
/// Only a host that serves no structured history for the chat may fall back to `agent.read`, its
/// read-only text projection. Every other failure stays a visible problem that recovers on retry,
/// so a chat that Forcas can answer never sticks as "History only".
enum ChatHistoryFailure: Equatable {
  /// The host predates `agentSession.history`.
  case legacyMethod
  /// The host has no structured chat host for this chat (`hostDisabled`, `hostUnsupported`, or an
  /// older host that lists no reason). The text projection is all it may offer until that changes.
  case legacyHost(reason: String?)
  /// The host serves this chat only to clients that advertise a view Forcas doesn't render.
  case unsupportedClient
  case denied
  case journal(reason: String)
  case transient

  init(_ error: any Error) {
    guard let rpc = error as? OrcaRpcError, let situation = rpc.situation else {
      self = .transient
      return
    }
    switch situation {
    case "method_not_found", "unknown_method", "method_not_supported":
      self = .legacyMethod
    case "structured_agent_session_unsupported":
      let reason = rpc.refusal?.reason
      switch reason {
      case "clientCapabilityMissing": self = .unsupportedClient
      case nil, "hostDisabled", "hostUnsupported": self = .legacyHost(reason: reason)
      default: self = .transient
      }
    case "agent_session_journal_unreadable":
      self = .journal(reason: rpc.refusal?.reason ?? "journalUnavailable")
    case "permission_denied", "forbidden", "unauthorized":
      self = .denied
    default:
      self = situation.contains("permission") ? .denied : .transient
    }
  }

  /// The read-only `agent.read` projection is correct only where structured history doesn't exist.
  var readsTranscript: Bool {
    switch self {
    case .legacyMethod, .legacyHost: true
    default: false
    }
  }

  /// Background refreshes keep retrying failures that can clear without the user.
  var retries: Bool {
    switch self {
    case .legacyMethod, .legacyHost, .transient: true
    case .journal(let reason): reason == "journalUnavailable" || reason == "journalStorageFull"
    case .unsupportedClient, .denied: false
    }
  }

  var problem: String {
    switch self {
    case .denied: "Couldn’t load this chat. Check access in Orca."
    case .unsupportedClient: "This chat needs a newer Forcas."
    case .legacyHost(.some("hostUnsupported")): "This chat can’t run on its host."
    case .legacyHost: "Chat isn’t available on this host right now."
    case .journal("journalCorrupt"): "This chat’s history is damaged."
    case .journal("journalWrittenByNewerOrca"): "A newer Orca saved this chat. Update Orca on its host."
    case .journal("journalStorageFull"): "The host’s disk is full. Free space, then retry."
    case .journal: "Chat history is temporarily unavailable."
    case .legacyMethod, .transient: "Couldn’t load this chat."
    }
  }
}

/// Paces attempts to resume a chat's live subscription after it ends or is refused.
struct ChatLiveRetry {
  private(set) var failures = 0
  private var next: ContinuousClock.Instant?
  /// The wait after the first failure. It doubles per failure, to at most one minute.
  let base: Duration

  init(base: Duration = .seconds(3)) {
    self.base = base
  }

  mutating func failed(at now: ContinuousClock.Instant = .now) {
    failures += 1
    next = now + min(.seconds(60), base * (1 << min(failures - 1, 5)))
  }

  mutating func succeeded() {
    failures = 0
    next = nil
  }

  func due(at now: ContinuousClock.Instant = .now) -> Bool { next.map { now >= $0 } ?? true }
}
