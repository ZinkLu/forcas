import Foundation
import OrcaProtocol

/// A cursor is meaningful only in this draft's journal and epoch.
struct HistoryAnchor: Equatable, Sendable {
  let epoch: String
  let sequence: Int

  init?(_ page: JSONValue) {
    guard let oldest = page["window"]?["oldest"], let epoch = oldest["epoch"]?.stringValue, !epoch.isEmpty,
      page["epoch"]?.stringValue == epoch, let sequence = oldest["sequence"]?.intValue, sequence > 0
    else { return nil }
    self.epoch = epoch
    self.sequence = sequence
  }

  var json: JSONValue { ["epoch": .string(epoch), "sequence": .int(Int64(sequence))] }
}

struct ChatHistoryWindow {
  var head: HistoryAnchor?
  var hasOlder = false
  var expanded = false
  var saved: [OrcaChatItem] = []
  private(set) var floor: (sequence: Int, index: Int)?
  private var epoch: String?

  mutating func trim(_ items: [OrcaChatItem], epoch next: String? = nil) -> [OrcaChatItem] {
    if let next {
      if let epoch, epoch != next { floor = nil }
      epoch = next
    }
    for item in items where item.detail.contextClear {
      let position = (item.sequence, item.sequenceIndex)
      if let floor, position <= floor { continue }
      floor = position
    }
    guard let floor else { return items }
    hasOlder = false
    head = nil
    return items.filter { ($0.sequence, $0.sequenceIndex) >= floor }
  }

  static func containsBoundary(_ raw: JSONValue) -> Bool {
    raw["items"]?.arrayValue?.contains { item in
      item["body"]?["kind"]?.stringValue == "status" && item["body"]?["contextClear"]?.objectValue != nil
    } == true
  }

  /// A Unix tail moves as new items arrive. Keep the contiguous older prefix when
  /// reading, but never join unrelated sessions, epochs, clears or disjoint pages.
  mutating func integrate(
    _ raw: JSONValue, rows: [OrcaChatItem], existing: [OrcaChatItem],
    paused: Bool
  ) -> [OrcaChatItem] {
    defer { saved.removeAll() }
    let prior = existing.isEmpty ? saved : existing
    let rows = trim(rows, epoch: raw["epoch"]?.stringValue)
    if let floor {
      guard let first = rows.first, first.sequence > floor.sequence,
        prior.contains(where: { $0.id == first.id })
      else { return rows }
      let removed = Set(raw["removedItemIds"]?.stringArrayValue ?? [])
      return prior.filter {
        ($0.sequence, $0.sequenceIndex) >= floor && $0.sequence < first.sequence && $0.revision >= 0
          && !removed.contains($0.id)
      } + rows
    }
    let first = HistoryAnchor(raw)
    let more = first != nil && raw["hasOlder"]?.boolValue == true && !Self.containsBoundary(raw)
    if more, expanded || paused, let head, let first, head.epoch == first.epoch,
      head.sequence < first.sequence, !prior.isEmpty
    {
      let seen = Set(rows.map(\.id))
      if prior.contains(where: { seen.contains($0.id) }) {
        let removed = Set(raw["removedItemIds"]?.stringArrayValue ?? [])
        let prefix = prior.filter {
          $0.sequence < first.sequence && $0.revision >= 0 && !removed.contains($0.id)
            && !seen.contains($0.id)
        }
        if !prefix.isEmpty { return prefix + rows }
      }
    }
    head = first
    hasOlder = more
    expanded = false
    return rows
  }
}

extension ForcasStore {
  public var canLoadEarlier: Bool {
    chatReady && activeDraft.history.hasOlder && activeDraft.history.head != nil && !transcriptOnly
  }

  /// Does not replace the current live cursor, prompt state, latest turn or fence.
  public func loadEarlier(for draft: ChatDraft) async -> Bool {
    guard draft === activeDraft, canLoadEarlier, !draft.loadingEarlier,
      let cursor = draft.history.head, let sid = activeSessionId, let client = transport
    else { return false }
    draft.loadingEarlier = true
    defer { draft.loadingEarlier = false }
    let selected = selectionID
    do {
      let read = Task {
        try Task.checkCancellation()
        return try await client.call(
          method: "agentSession.history",
          params: [
            "sessionId": .string(sid), "direction": "before", "cursor": cursor.json, "limit": 60
          ], timeoutSeconds: 8)
      }
      olderTask = read
      defer { if selected == selectionID { olderTask = nil } }
      let reply = try await withTaskCancellationHandler {
        try await read.value
      } onCancel: {
        read.cancel()
      }
      guard selected == selectionID, draft === activeDraft, cursor == draft.history.head,
        draft.history.floor == nil, !Task.isCancelled
      else { return false }
      guard let page = reply["page"], page["sessionId"]?.stringValue == sid,
        page["epoch"]?.stringValue == cursor.epoch
      else { throw OrcaRpcError.invalidResponse }
      let earlier = HistoryAnchor(page)
      if let earlier, earlier.sequence >= cursor.sequence { throw OrcaRpcError.invalidResponse }
      let parsed = OrcaHistoryPage.parse(page)
      let existing = Set(chatItems.map(\.id))
      let prefix = parsed.items.filter { $0.sequence < cursor.sequence && !existing.contains($0.id) }
      draft.history.expanded = true
      draft.history.head = earlier ?? cursor
      draft.history.hasOlder = earlier != nil && parsed.hasOlder && !ChatHistoryWindow.containsBoundary(page)
      let combined = draft.history.trim(BotStatusReducer.sortChatItems(prefix) + chatItems)
      lastInstalledPage = nil
      observeSubmissions(page, items: combined)
      chatItems = combined
      return !prefix.isEmpty
    } catch {
      guard selected == selectionID, draft === activeDraft, !Task.isCancelled else { return false }
      lastErrorMessage = "Couldn’t load earlier messages."
      return false
    }
  }
}
