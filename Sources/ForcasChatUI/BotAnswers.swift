import OrcaProtocol

/// Standalone clients may provide raw bot answers without the host projection.
/// Only the assistant's trailing control word can disappear. Keep journal data intact.
enum BotAnswers {
  static func words(_ source: String, streaming: Bool) -> String {
    OrcaChatText.words(source, streaming: streaming)
  }

  static func project(_ row: ChatRow, streamingItem: String?) -> ChatRow? {
    let item = row.item
    guard case .assistantMessage(let source, let live) = item.kind else { return row }
    let text = words(source, streaming: live || item.id == streamingItem)
    guard text != source else { return row }
    if text.isEmpty, row.actions.isEmpty, row.images.isEmpty { return nil }
    let block = OrcaChatBlock(.assistantMessage(text: text, isStreaming: live), item.annotation)
    return ChatRow(
      item: item.part(block), actions: row.actions, approvalTool: row.approvalTool, images: row.images,
      actionable: row.actionable)
  }
}
