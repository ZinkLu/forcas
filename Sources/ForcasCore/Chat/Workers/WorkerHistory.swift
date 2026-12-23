import Foundation
import Observation
import OrcaProtocol

/// The Workers of a Bot's chat that are done. The host is asked only when a person opens the list.
@MainActor
@Observable
public final class WorkerHistory {
  /// Newest first.
  public private(set) var rows: [BotChatTreeWorker] = []
  public private(set) var hasMore: Bool
  public private(set) var isLoading = false
  public private(set) var failed = false

  private let tree: BotChatWorkers
  private let bot: String
  @ObservationIgnored private let client: any OrcaUnaryRpcTransport
  @ObservationIgnored private var earlier: [BotChatTreeWorker] = []

  init(_ tree: BotChatWorkers, bot: String, client: any OrcaUnaryRpcTransport) {
    self.tree = tree
    self.bot = bot
    self.client = client
    hasMore = tree.finishedTotal > 0
  }

  /// Shows what the sidebar already knows, then one more page on every call.
  public func load() async {
    guard hasMore, !isLoading else { return }
    if rows.isEmpty, !tree.finished.isEmpty {
      rows = tree.mergedFinished([])
      hasMore = tree.finishedTotal > rows.count
      return
    }
    isLoading = true
    failed = false
    defer { isLoading = false }
    do {
      let page = try await tree.readEarlier(botId: bot, after: rows.last, on: client)
      let known = rows.count
      earlier += page
      rows = tree.mergedFinished(earlier)
      // A page without anything new would be asked for again and again.
      hasMore = rows.count > known && rows.count < tree.finishedTotal
    } catch {
      failed = true
    }
  }
}

extension CompanionStore {
  /// The host of the selected chat. While a Worker is on screen that can be another one than its own.
  public var parentSource: WorkspaceSource? { selection.flatMap { source($0.owner) } }

  /// Nil when the selected chat never had a Worker, or its host can't be asked.
  public func workerHistory() -> WorkerHistory? {
    guard case .bot(_, let bot, let chat?)? = selection, let host = parentSource, host.isReachable,
      let client = host.session.transport,
      let row = host.session.outline.chats[bot]?.first(where: { $0.sessionID == chat }),
      row.workers.finishedTotal > 0
    else { return nil }
    return WorkerHistory(row.workers, bot: bot, client: client)
  }

  /// The name of the paired server a Worker runs on. Nil on the chat's own host.
  public func hostName(of worker: OrcaChatWorker) -> String? {
    guard let id = worker.environmentId else { return nil }
    return source("paired:" + id)?.label ?? "Remote"
  }
}
