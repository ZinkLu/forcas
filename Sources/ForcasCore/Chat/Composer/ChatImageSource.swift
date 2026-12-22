import Foundation
import OrcaProtocol

/// Capture the selected runtime once. A delayed image request cannot resolve
/// its transport from a different selection, even with identical path names.
public struct ChatImageSource: Sendable {
  public struct Scope: Sendable, Hashable {
    let epoch: UUID
    let selection: UUID
    let session: String
    let workspace: OrcaWorkspace.Key?
    let root: String?
  }

  public let scope: Scope
  let client: any OrcaUnaryRpcTransport
  let service: ChatModelService

  public struct Output: Equatable, Sendable {
    public let text: String
    public let clipped: Bool
  }

  /// A full tool record is read from this exact journal and only on user request.
  public func output(for record: ChatActivity.Record) async throws -> Output {
    guard let id = record.outputID, !id.isEmpty,
      try await service.capabilities(client, epoch: scope.epoch).itemDetail
    else { throw OrcaChatImageRead.Failure.denied }
    try Task.checkCancellation()
    let reply = try await client.call(
      method: "agentSession.item",
      params: ["sessionId": .string(scope.session), "itemId": .string(id)], timeoutSeconds: 30)
    try Task.checkCancellation()
    guard let item = reply["item"], item["itemId"]?.stringValue == id,
      item["sessionId"]?.stringValue.map({ $0 == scope.session }) != false, let body = item["body"],
      let kind = body["kind"]?.stringValue, ["diff", "tool-call", "tool-result"].contains(kind),
      let payload = kind == "diff" ? body["patch"] : body["output"],
      let detail = payload["head"]?.stringValue ?? payload.stringValue
    else {
      throw OrcaChatImageRead.Failure.invalid
    }
    return Output(
      text: detail, clipped: payload["truncated"]?.boolValue == true || item["shortened"]?.boolValue == true)
  }

  public func bytes(for reference: OrcaChatImage) async throws -> Data {
    let request = try OrcaChatImageRead(reference, worktree: scope.workspace, root: scope.root)
    var paged = false
    if case .stored = request {
      let capabilities = try await service.capabilities(client, epoch: scope.epoch)
      guard capabilities.attachments else { throw OrcaChatImageRead.Failure.denied }
      paged = capabilities.attachmentChunks
    }
    return try await request.read(from: client, paged: paged)
  }
}

extension ForcasStore {
  public var chatImageSource: ChatImageSource? {
    guard let client = transport, let session = activeSessionId,
      connectionStatus.isConnected, !workspaceSuspended, navigation.surface == .gui,
      navigation.routeIssue == nil, !transcriptOnly, chatReady, historyProblem == nil
    else { return nil }
    let workspace = focusedWorkspace
    if guest != nil {
      // A Worker's chat is in no list.
    } else if navigation.sidebar == .bots {
      guard let bot = selectedBot, bot.hostId == "local",
        activeBotChats.contains(where: { $0.sessionID == session })
      else { return nil }
    } else {
      guard navigation.projectChats.contains(where: { $0.id == session }) else { return nil }
    }
    let scope = ChatImageSource.Scope(
      epoch: connectionID, selection: selectionID, session: session,
      workspace: workspace?.id, root: workspace?.path)
    return ChatImageSource(scope: scope, client: client, service: modelService)
  }
}
