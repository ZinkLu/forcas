import Foundation
import Observation
import OrcaProtocol

/// Worker receipts have their own read markers. A historical first page is not new activity.
public struct SidebarWorkers: Equatable, Sendable {
  public let tree: BotChatWorkers
  public let unread: Set<String>
  public var activity: CompanionActivity {
    if tree.needsYou { return .needsYou }
    if tree.working { return .working }
    return unread.isEmpty ? .idle : .unread
  }

  init(tree: BotChatWorkers, key: String, reads: inout ReadMarkers, viewing: Bool) {
    self.tree = tree
    var fresh = Set<String>()
    for worker in tree.running + tree.finished {
      let id = key + "\u{1f}worker:" + worker.key
      let done = worker.state == .done
      let completion = done && !worker.settledUndated ? worker.settledAt : nil
      let stamp = completion ?? worker.startedAt
      reads.observe(
        id: id, running: !done && worker.state != .failed, settled: done, updated: stamp,
        visible: viewing, completion: completion, failed: worker.state == .failed)
      if !viewing, done, reads.unread(id, at: stamp) { fresh.insert(worker.key) }
    }
    unread = fresh
  }

  public func activity(of worker: BotChatTreeWorker) -> CompanionActivity {
    switch worker.state {
    case .needsYou: .needsYou
    case .running: worker.idle ? .idle : .working
    case .done: unread.contains(worker.key) ? .unread : .idle
    case .askingBot, .unreachable, .failed: .idle
    }
  }
}

/// A disclosure owns only its older pages. A full index update remains authoritative for active
/// workers and supersedes stale copies of the newest results, without disturbing chat selection.
@MainActor
@Observable
public final class SidebarWorkerPages {
  public private(set) var reading = false
  public private(set) var failed = false
  public private(set) var exhausted = false
  private var earlier: [BotChatTreeWorker] = []
  private var target: CompanionTarget?
  private var chatId: String?

  public init() {}

  public func finished(for row: CompanionRow) -> [BotChatTreeWorker] {
    guard let tree = row.workers?.tree else { return [] }
    guard target == row.id && chatId == tree.chatId else { return tree.finished }
    return tree.mergedFinished(earlier)
  }

  public func more(for row: CompanionRow, in store: CompanionStore) async {
    guard !reading, case .bot(let source, let bot, let session?) = row.id,
      let host = store.source(source), host.available, let tree = row.workers?.tree,
      let client = host.session.transport, host.session.connectionStatus.isConnected
    else { return }
    let epoch = host.session.connectionID
    func current() -> Bool {
      host.session.connectionID == epoch && store.source(source)?.available == true
        && store.source(source)?.session === host.session
        && host.session.outline.chats[bot]?.contains {
          $0.sessionID == session && $0.id == tree.chatId
        } == true
    }
    let shown = finished(for: row)
    guard current(), shown.count < tree.finishedTotal else { return }
    reading = true
    failed = false
    defer { reading = false }
    do {
      let page = try await tree.readEarlier(botId: bot, after: shown.last, on: client)
      guard current(), !Task.isCancelled else { return }
      target = row.id
      chatId = tree.chatId
      earlier = tree.mergedFinished(shown + page)
      exhausted = earlier.count <= shown.count
    } catch {
      if current(), !Task.isCancelled { failed = true }
    }
  }
}
