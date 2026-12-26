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
      if let floor, position < floor { continue }
      floor = position
      hasOlder = false
      head = nil
    }
    guard let floor else { return items }
    if let head, head.sequence <= floor.sequence {
      self.head = nil
      hasOlder = false
    }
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
    let first = HistoryAnchor(raw)
    // A remembered clear limits the journal, not every later tail. A new visit can start
    // many pages after that boundary. Only stop paging when we actually reach it.
    guard let first, first.sequence > (floor?.sequence ?? 0) else {
      head = nil
      hasOlder = false
      expanded = false
      return rows
    }
    let more = raw["hasOlder"]?.boolValue == true && !Self.containsBoundary(raw)
    let keptBoundary =
      floor.map { floor in
        prior.contains { $0.detail.contextClear && ($0.sequence, $0.sequenceIndex) == floor }
      } ?? false
    let priorHead = head.map { $0.epoch == first.epoch && $0.sequence < first.sequence } ?? false
    if more, !prior.isEmpty, keptBoundary || ((expanded || paused) && priorHead) {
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
    chatReady && activeDraft.hasEarlier && !transcriptOnly
  }

  /// Does not replace the current live cursor, prompt state, latest turn or fence.
  public func loadEarlier(for draft: ChatDraft) async -> Bool {
    guard draft === activeDraft, canLoadEarlier, !draft.loadingEarlier,
      let cursor = draft.history.head, let sid = activeSessionId, let client = transport
    else { return false }
    let selected = selectionID
    draft.loadingEarlier = true
    defer {
      if selected == selectionID {
        draft.loadingEarlier = false
        olderTask = nil
      }
    }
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
      let reply = try await withTaskCancellationHandler {
        try await read.value
      } onCancel: {
        read.cancel()
      }
      guard selected == selectionID, draft === activeDraft, cursor == draft.history.head, !Task.isCancelled
      else { return false }
      guard reply["ok"] != false, let page = reply["page"], page["sessionId"]?.stringValue == sid,
        page["epoch"]?.stringValue == cursor.epoch,
        page["direction"] == nil || page["direction"] == "before"
      else { throw OrcaRpcError.invalidResponse }
      let earlier = HistoryAnchor(page)
      if let earlier, earlier.sequence >= cursor.sequence { throw OrcaRpcError.invalidResponse }
      let parsed = OrcaHistoryPage.parse(page)
      if parsed.hasOlder && earlier == nil { throw OrcaRpcError.invalidResponse }
      let existing = Set(chatItems.map(\.id))
      let prefix = parsed.items.filter { $0.sequence < cursor.sequence && !existing.contains($0.id) }
      draft.history.expanded = true
      draft.history.head = earlier ?? cursor
      draft.history.hasOlder = earlier != nil && parsed.hasOlder && !ChatHistoryWindow.containsBoundary(page)
      // A live revision may already sit before the requested cursor. Merge only
      // that overlapping range, leaving the rest of a long transcript in place.
      let overlap = chatItems.prefix { $0.sequence < cursor.sequence }
      let merged = BotStatusReducer.sortChatItems(prefix + overlap)
      let combined = draft.history.trim(merged + chatItems.dropFirst(overlap.count))
      lastInstalledPage = nil
      observeSubmissions(page, items: combined)
      chatItems = combined
      // A live batch may have delivered this whole page already. Cursor progress still
      // completes the read, so the canvas can immediately ask for the next page.
      return earlier != nil || !prefix.isEmpty
    } catch {
      guard selected == selectionID, draft === activeDraft, !Task.isCancelled else { return false }
      lastErrorMessage = "Couldn’t load earlier messages."
      return false
    }
  }
}
