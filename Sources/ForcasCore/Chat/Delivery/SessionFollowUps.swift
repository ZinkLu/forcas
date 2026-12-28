import Foundation
import OrcaProtocol

struct FollowUpPreferences {
  private(set) var native: Bool?
  private(set) var bot: Bool?

  // The settings request can finish after the stream has already advanced either setting.
  mutating func fill(_ settings: JSONValue) {
    native = native ?? settings["nativeChatQueueFollowUps"]?.boolValue
    if bot == nil {
      switch settings["botFollowUps"] {
      case "queue": bot = true
      case "steer": bot = false
      default: bot = settings["botQueueFollowUps"]?.boolValue
      }
    }
  }

  mutating func receive(_ event: JSONValue) {
    switch event["type"] {
    case "ready":
      let snapshot = event["snapshot"]
      native = snapshot?["nativeChatQueueFollowUps"]?.boolValue ?? native
      bot = snapshot?["botQueueFollowUps"]?.boolValue ?? bot
    case "nativeChatQueueFollowUpsChanged": native = event["queueFollowUps"]?.boolValue ?? native
    case "botQueueFollowUpsChanged": bot = event["queueFollowUps"]?.boolValue ?? bot
    default: break
    }
  }
}

struct ChatRuntimeScope: Equatable, Sendable {
  let connection: UUID
  let selection: UUID
  let session: String?
  let agent: String?
  let fence: Int
  let revision: Int
}

extension ForcasStore {
  public var chatFence: Int { currentFence }

  var runtimeScope: ChatRuntimeScope {
    ChatRuntimeScope(
      connection: connectionID, selection: selectionID, session: activeSessionId, agent: followUpAgent,
      fence: currentFence, revision: activeDraft.runtimeRevision)
  }

  var sessionRuntime: OrcaSessionRuntime? {
    guard let status = activeSessionStatus, status.publishedAgent == followUpAgent,
      let runtime = status.runtime, runtime.fence == nil || runtime.fence == currentFence
    else { return nil }
    return runtime
  }

  var runtimeOptions: OrcaComposerOptions? {
    guard let reading = activeDraft.runtimeOptions, reading.scope == runtimeScope else { return nil }
    return reading.options
  }

  func acceptRuntimeOptions(_ options: OrcaComposerOptions, scope: ChatRuntimeScope) {
    guard scope == runtimeScope, scope.agent != nil else { return }
    activeDraft.runtimeOptions = (scope, options)
  }

  public var chatPermissions: OrcaPermissionState {
    let models = activeDraft.models
    let current = models.epoch == connectionID && models.agent == followUpAgent
    return OrcaPermissionState(
      options: runtimeOptions, runtime: sessionRuntime,
      saved: current ? models.catalog?.options.permission : nil)
  }

  func runtimeChanged(from previous: OrcaSessionStatus?) {
    let status = activeSessionStatus
    guard previous != status else { return }
    let changed =
      previous?.publishedAgent != status?.publishedAgent
      || previous?.runtime?.phase != status?.runtime?.phase
      || previous?.runtime?.fence != status?.runtime?.fence
      || previous?.runtime?.steering != status?.runtime?.steering
      || previous?.runtime?.permission != status?.runtime?.permission
      || previous?.runtime?.runningPermission != status?.runtime?.runningPermission
      || previous?.runtime?.launchPermission != status?.runtime?.launchPermission
      || previous?.runtime?.reportedPermission != status?.runtime?.reportedPermission
    // Status is a full replacement. Some providers publish inject only while a child is ready.
    guard changed || status?.runtime?.steering != nil || runtimeOptions?.steering == .inject else { return }
    activeDraft.runtimeRevision &+= 1
    guard changed, let runtime = sessionRuntime, runtime.steering == nil, runtime.phase == "ready",
      chatReady, allowsChatActions,
      let client = transport, let session = activeSessionId, followUpAgent != nil
    else { return }
    let scope = runtimeScope
    Task { [weak self] in
      guard
        let reply = try? await client.call(
          method: "agentSession.options", params: ["sessionId": .string(session)], timeoutSeconds: 7),
        reply["ok"] != false, reply["sessionId"]?.stringValue.map({ $0 == session }) != false,
        reply["agent"]?.stringValue.map({ $0 == scope.agent }) != false
      else { return }
      self?.acceptRuntimeOptions(OrcaComposerOptions(reply), scope: scope)
    }
  }

  func readFollowUpPreferences(on client: any OrcaUnaryRpcTransport) async {
    let epoch = connectionID
    guard let reply = try? await client.call(method: "settings.get", params: [:], timeoutSeconds: 5),
      connectionID == epoch, let settings = reply["settings"]
    else { return }
    connection.followUpPreferences.fill(settings)
  }

  var prefersQueue: Bool {
    let preferences = connection.followUpPreferences
    // Orca marks chats owned by a Bot even when reached through another surface.
    let bot =
      activeSessionStatus?.keepRunningOnClose == true
      || (selectedBotId != nil && guest == nil && navigation.sidebar == .bots)
    return (bot ? preferences.bot : preferences.native) ?? true
  }
}
