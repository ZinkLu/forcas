import Foundation
import OrcaProtocol

extension ChatAttachments {
  /// Validate the entire batch before publishing it. A failed import cannot leave part of a
  /// drag available for delivery after a session switch.
  public func importImages(_ locations: [URL]) async {
    guard begin(count: locations.count) else { return }
    let batch = await Task.detached(priority: .userInitiated) { () -> [ChatDraftImage] in
      var total = 0
      var result: [ChatDraftImage] = []
      for location in locations {
        guard location.isFileURL,
          let resource = try? location.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
          resource.isRegularFile == true, let size = resource.fileSize, size > 0,
          size <= OrcaChatImageRead.limit,
          total + size <= OrcaChatUpload.maxBytes, let bytes = try? Data(contentsOf: location),
          bytes.count == size
        else { return [] }
        total += size
        let png = bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        let jpeg = bytes.starts(with: [255, 216, 255])
        guard png || jpeg else { return [] }
        result.append(.init(name: location.lastPathComponent, data: bytes))
      }
      return result
    }.value
    finish(batch)
  }
}

extension ChatImageSource {
  public func details(for item: OrcaChatItem) async -> OrcaChatItem? {
    guard case .toolCall(let name, let state, let input, _) = item.kind,
      let record = ChatActivity([item]).records.first, record.outputID != nil,
      let output = try? await output(for: record), !Task.isCancelled
    else { return nil }
    return .init(
      itemId: item.id, sequence: item.sequence, sequenceIndex: item.sequenceIndex, revision: item.revision,
      observedAt: item.observedAt,
      kind: .toolCall(name: name, state: state, inputSummary: input, outputPreview: output.text),
      scope: item.scope, origin: item.origin, detail: item.detail)
  }
}

extension ForcasStore {
  public var isStoppingTurn: Bool { activeDraft.stopping || activeSessionStatus?.stopping == true }

  public var canStopTurn: Bool {
    allowsChatActions && chatReady && isActiveSessionWorking && activeSessionId != nil
      && !isStoppingTurn
  }

  public func prepareComposer(_ draft: ChatDraft) async {
    guard chatReady, activeDraft === draft, allowsChatActions, !isStoppingTurn else { return }
    let selection = selectionID
    await resolveBotTabAgent()
    guard selection == selectionID, !Task.isCancelled, allowsChatActions, chatReady, !isStoppingTurn else {
      return
    }
    async let models: Void = loadModels(for: draft)
    async let followups: Void = loadFollowUps(for: draft)
    async let commands: Void = loadCommands(for: draft)
    _ = await (models, followups, commands)
  }
}
