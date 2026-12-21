import Foundation
import OrcaProtocol

/// Freeze what the user is about to confirm. A reset, a new message, or a different visit
/// invalidates the confirmation even if a display row has been reused.
public struct ChatRewindRequest: Identifiable, Sendable {
  public let id = UUID()
  let item: OrcaChatItem
  let epoch: String
  let cursor: Int?
  let tail: String?
  let fence: Int
  let selection: UUID
  let visit: UUID
}

extension ForcasStore {
  private var rewindAvailable: Bool {
    guard let feeds = chat.workerFeeds, currentVisit(feeds), !feeds.rewinding,
      allowsChatActions, followUps?.capabilities?.rewind == true, activeDraft.models.epoch == connectionID,
      activeDraft.models.catalog?.options.rewind == true, activeSessionStatus?.rewindBlockedReason == nil,
      chat.journalEpoch?.isEmpty == false, !batchWindow.catchingUp, batchWindow.rows.isEmpty,
      !isLoadingChat, !isSendingMessage, !isActiveSessionWorking, !waitingForAction,
      !activeDraft.submitting, !activeDraft.pendingResponse, !activeDraft.awaitingDispatch,
      activeDraft.deliveryWarning == nil, !activeDraft.stopping, activeSessionStatus?.stopping != true,
      activeDraft.action == nil, activeDraft.editor == nil, activeDraft.attachments.ready,
      !activeDraft.changingOption, !activeDraft.models.loading
    else { return false }
    return true
  }

  public var rewindableItems: Set<String> {
    guard rewindAvailable, let options = activeDraft.models.catalog?.options else { return [] }
    var floor = options.contextFloorEpoch == chat.journalEpoch ? options.contextFloorSequence ?? 0 : 0
    var openers: [String: String] = [:]
    for item in chatItems {
      if item.detail.contextClear || item.detail.forkBoundary { floor = max(floor, item.sequence) }
      if case .turn(let user?, _, _) = item.annotation { openers[item.id] = user }
    }
    var result = Set<String>()
    for item in chatItems {
      guard item.sequence > floor, item.revision >= 0, item.detail.personalPrompt,
        !item.detail.restricted, item.scope.agent == nil, !item.scope.unknown,
        item.scope.turn.map({ openers[$0] == item.id }) != false,
        activeDraft.submissions.permitsRewind(item.id), submissionProblems[item.id] == nil
      else { continue }
      let images = item.blocks.compactMap { block -> OrcaChatImage? in
        if case .image(let image) = block.annotation { return image }
        return nil
      }
      if !images.isEmpty {
        guard acceptsImages, chatImageSource != nil, images.count <= activeDraft.attachments.remaining,
          images.allSatisfy({ if case .path = $0.source { true } else { false } })
        else { continue }
      }
      result.insert(item.id)
    }
    return result
  }

  public func rewindRequest(for row: OrcaChatItem) -> ChatRewindRequest? {
    guard rewindableItems.contains(row.origin), let epoch = chat.journalEpoch,
      let visit = chat.workerFeeds?.visit,
      let item = chatItems.first(where: { $0.id == row.origin && $0.revision == row.revision })
    else { return nil }
    return ChatRewindRequest(
      item: item, epoch: epoch, cursor: batchWindow.cursor?.sequence, tail: chatItems.last?.id,
      fence: currentFence, selection: selectionID, visit: visit)
  }

  private func unchanged(_ request: ChatRewindRequest) -> Bool {
    guard request.selection == selectionID, request.visit == chat.workerFeeds?.visit,
      request.epoch == chat.journalEpoch, request.cursor == batchWindow.cursor?.sequence,
      request.tail == chatItems.last?.id, request.fence == currentFence,
      chatItems.contains(request.item), rewindableItems.contains(request.item.id)
    else { return false }
    return true
  }

  /// A confirmed rewind restores only the selected prompt, preserving any unsent draft.
  public func rewind(_ request: ChatRewindRequest, in draft: ChatDraft) async {
    guard draft === activeDraft, request.visit == chat.workerFeeds?.visit,
      let feeds = chat.workerFeeds, let client = transport
    else { return }
    guard unchanged(request) else {
      draft.actionError = "Chat changed. Review before rewinding."
      return
    }
    let text = request.item.detail.textBlocks.compactMap { $0["text"]?.stringValue }.joined(separator: "\n\n")
    var images: [ChatDraftImage] = []
    var bytes = draft.attachments.items.reduce(0) { $0 + $1.data.count }
    for block in request.item.blocks {
      guard case .image(let image) = block.annotation else { continue }
      guard let data = try? await chatImageSource?.bytes(for: image), !data.isEmpty,
        data.count <= OrcaChatImageRead.limit, bytes + data.count <= OrcaChatUpload.maxBytes
      else {
        if currentVisit(feeds) { draft.actionError = "Couldn’t recover the images. Rewind cancelled." }
        return
      }
      images.append(.init(name: image.alt ?? "Image", data: data))
      bytes += data.count
    }
    guard unchanged(request), currentVisit(feeds),
      !text.isEmpty || !images.isEmpty,
      draft.attachments.items.reduce(0, { $0 + $1.data.count }) + images.reduce(0, { $0 + $1.data.count })
        <= OrcaChatUpload.maxBytes
    else { return }
    draft.dismissActionNotice()
    feeds.rewinding = true
    draft.submitting = true
    defer {
      feeds.rewinding = false
      draft.submitting = false
    }
    let method = "agentSession.rewind"
    let params = OrcaChatMutation.parameters(
      method: method, session: feeds.session, fence: request.fence,
      operation: CanonicalFingerprint.makeOperationId(),
      fields: ["itemId": .string(request.item.id), "expectedEpoch": .string(request.epoch)])
    do {
      let response = try await client.call(method: method, params: params)
      guard response["ok"] == true, let value = response["value"],
        value["itemId"]?.stringValue == request.item.id,
        let nextEpoch = value["epoch"]?.stringValue, !nextEpoch.isEmpty
      else { throw OrcaRpcError.invalidResponse }
      // The original draft still owns this prompt if the user switched chats during the write.
      if !text.isEmpty { draft.text += (draft.text.isEmpty ? "" : "\n\n") + text }
      if !images.isEmpty { draft.attachments.replace(draft.attachments.items + images) }
      guard currentVisit(feeds) else { return }
      if chat.journalEpoch == request.epoch {
        await reloadActiveChatHistory(sessionId: feeds.session)
      }
      if currentVisit(feeds), chat.journalEpoch != nextEpoch || chatItems.contains(request.item) {
        draft.actionNote = "Rewound. Waiting for updated history."
      }
    } catch {
      guard currentVisit(feeds) else { return }
      draft.actionError = "Rewind unconfirmed. Check the chat before sending."
      await reloadActiveChatHistory(sessionId: feeds.session)
    }
  }
}
