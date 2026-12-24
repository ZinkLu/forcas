import Foundation

/// The agent-session views Forcas renders, advertised once while a WebSocket authenticates.
///
/// Orca gates structured agent audiences on this list and answers a missing entry with
/// `structured_agent_session_unsupported` (`clientCapabilityMissing`). Every interactive
/// channel, local or paired, advertises the same list, so a chat is never readable on one
/// connection and refused on another. Unix socket clients are trusted in-process and are not gated.
public enum OrcaClientCapabilities {
  public static let structured = "agent-session.structured.v1"
  /// Orca serves Pi chats only to clients that render Pi `select`, `confirm`, `input` and
  /// `editor` dialogs. They arrive as ordinary approval and question prompts.
  public static let piDialogs = "agent-session.structured.pi-dialogs.v1"

  /// Advertise only views Forcas renders. Omitted capabilities keep the host's compatible behavior.
  public static let interactive: [String] = [
    structured,
    "agent-session.structured.client-launch-mode.v1",
    "agent-session.structured.claude.v1",
    "agent-session.structured.registered-agents.v1",
    piDialogs,
    "agent-session.options.optional-model.v1",
    "agent-session.coherent-model-catalog.v1",
    "agent-session.model-catalog.progress.v1",
    "agent-session.model-catalog.model-efforts.v1",
    "agent-session.queued-image-cards.v1",
    "agent-session.accepted-send.v1",
    "agent-session.turn-item.v1",
    "agent-session.background-task-stop.v1",
    "agent-session.background-task-row-stop.v1",
    "agent-session.background-task-child-views.v1",
    "orchestration.person-approvals.v1",
    "agent-session.commands-on-request.v1",
    "aiVault.chat-rows.v1",
    "bots.item-waiting.v1",
    "bots.persistent-needs-you.v1",
    // `AgentLaunchResult` reads both outcomes, a chat and a terminal.
    "agent.launch.v2",
    OrcaRequestMarker.capability
  ]
}
