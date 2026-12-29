import Foundation
import OrcaProtocol

struct ChatRequests: Equatable {
  var marker: OrcaRequestMarker?
  var rows: [OrcaChatItem] = []
  var refreshing = false
  var unavailable = false

  /// Newer journal resolutions defeat a marker read that was already in
  /// flight. New, complete request bodies supersede transport-shortened ones.
  func overlay(_ history: [OrcaChatItem]) -> [OrcaChatItem] {
    guard !rows.isEmpty else { return history }
    return BotStatusReducer.sortChatItems(history + rows)
  }
}

extension ForcasStore {
  func resetRequests() {
    requestsTask?.cancel()
    requestsTask = nil
    if requests != ChatRequests() { requests = ChatRequests() }
  }

  func observeRequests(_ payload: JSONValue, opening: Bool) {
    guard let session = activeSessionId, let client = transport else { return }
    let epoch = payload["epoch"]?.stringValue ?? payload["batch"]?["cursor"]?["epoch"]?.stringValue
    guard let marker = OrcaRequestMarker(payload["currentRequests"]) else {
      if opening || requests.marker.map({ $0.epoch != epoch && epoch != nil }) == true { resetRequests() }
      return
    }
    guard marker.session == session, epoch == nil || marker.epoch == epoch else { return }
    if let prior = requests.marker, !opening,
      prior.publisher == marker.publisher && prior.revision >= marker.revision
    {
      return
    }
    if requests.marker == marker && !requests.unavailable { return }
    let old = requests.marker
    let keep =
      old?.session == session && old?.epoch == marker.epoch && old?.owner == marker.owner
      && old?.publisher == marker.publisher
    requestsTask?.cancel()
    requests = ChatRequests(marker: marker, rows: keep ? requests.rows : [], refreshing: true)
    let binding = selectionID
    requestsTask = Task { [weak self] in
      do {
        let (current, entries) = try await marker.read(from: client)
        guard let self, self.selectionID == binding, !Task.isCancelled, self.requests.marker == marker else {
          return
        }
        self.requests = ChatRequests(marker: current, rows: entries)
      } catch {
        guard let self, self.selectionID == binding, !Task.isCancelled, self.requests.marker == marker else {
          return
        }
        self.requests = ChatRequests(marker: marker, rows: self.requests.rows, unavailable: true)
      }
    }
  }

  public var missingRequest: Bool {
    if requests.refreshing { return false }
    guard let ids = liveTurn.prompts, !ids.isEmpty else {
      return requests.unavailable && activeSessionStatus?.status == .attention
    }
    let present = Set(presentedRows.compactMap { $0.item.isPendingPrompt ? $0.id : nil })
    return !ids.isSubset(of: present) || requests.unavailable
  }

  public func canAnswer(_ item: OrcaChatItem) -> Bool {
    canTargetPrompt(item) && item.annotation != .needsOrca
      && item.detail.questions.count <= (followUps?.capabilities?.questionLimit ?? OrcaQuestion.legacyCount)
  }

  func canTargetPrompt(_ item: OrcaChatItem) -> Bool {
    guard let session = activeSessionId,
      !promptLocks.contains(PromptKey(session: session, fence: currentFence, item: item)),
      allowsChatActions, item.isPendingPrompt, presentedRows.contains(where: { $0.item == item }),
      liveTurn.prompts?.contains(item.id) != false, !requests.refreshing, !requests.unavailable
    else { return false }
    if requests.marker != nil { return requests.rows.contains(item) }
    return true
  }
}
