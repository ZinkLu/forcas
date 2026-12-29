import Foundation

/// What one connected host can do.
///
/// The list comes only with a full `status.get`; a `probe` leaves it out. It is read once per connection,
/// and every feature asks the same copy. A host refuses a whole request over one field it does not know,
/// so each newer field needs its capability first.
public struct OrcaHostCapabilities: Sendable, Equatable {
  public enum Feature: String, Sendable, CaseIterable {
    case botItems = "bots.items.v1"
    case sharedBotWorkspaces = "bots.share-workspaces.v1"
    case answerNamesQuestion = "bots.item-comment-question-id.v1"
    case answerNamesRequest = "bots.item-comment-request-id.v1"
    case answerSkips = "bots.item-comment-skipped.v1"
    case createBot = "bots.create.v1"
    case workerKeepOpen = "orchestration.worker-keep-open.v1"
    case compactSkills = "skills.discover-compact.v1"
    case agentHistory = "aiVault.v1"
    case resumeHistory = "agent-session.structured.resume-history.v1"
    case resumeCopilot = "agent-session.structured.copilot-resume.v1"
    case resumeLinkedFolder = "agent-session.structured.resume-linked-cwd.v1"
    case resumeSubfolder = "agent-session.structured.resume-subfolder-cwd.v1"
    case switchProvider = "agent-session.switch-provider.v2"
    case stagedTarget = "agent-session.staged-target-selection.v1"
    case pickedAgentCommands = "agent-session.picked-agent-commands.v1"
    case cancellableClone = "mobile.clone-cancel.v1"
    case repeatableWorktree = "worktree.create-idempotency.v1"
    case worktreeRepeatOnly = "worktree.create-replay-only.v1"
    case exactBranch = "worktree.create.exact-name.v1"
    case projectLaunchContext = "preflight.project-launch-context.v1"
    case agentLaunch = "agent.launch.v2"
    case launchSurface = "agent.launch.surface.v1"
    case launchReplay = "agent.launch.replay-required.v1"
    case launchChatOptions = "agent.launch.chat-options.v1"
    case launchOpenCode2Model = "agent.launch.opencode2-model.v1"
    case launchPiModel = "agent.launch.pi-model.v1"
    case hostedTerminalAgents = "agent-session.host-authority.v1"
    case fileMutations = "files.mutation-ownership.v1"
    case stagedUploads = "files.upload.staged.v1"
    case replaceWithUpload = "files.replace-with-upload.v1"
    case pagedDirectories = "files.readDir.paged.v1"
  }

  public let flags: Set<String>
  public let chat: OrcaModelCapabilities
  public let machineName: String?
  public let appVersion: String?
  /// How other hosts name this one to each other.
  public let peerFingerprint: String?
  /// New with every start of Orca. What it only keeps in memory is gone once this changed.
  public let runtimeID: String?

  public init(status: JSONValue) {
    flags = Set(status["capabilities"]?.stringArrayValue ?? [])
    chat = OrcaModelCapabilities(status: status)
    machineName = status.nonemptyString("machineName")
    appVersion = status.nonemptyString("appVersion")
    peerFingerprint = status.nonemptyString("peerFingerprint")
    runtimeID = status.nonemptyString("runtimeId")
  }

  public func has(_ feature: Feature) -> Bool { flags.contains(feature.rawValue) }

  /// The features of `needed` this host is missing, in the order asked.
  public func missing(_ needed: [Feature]) -> [Feature] { needed.filter { !has($0) } }
}
