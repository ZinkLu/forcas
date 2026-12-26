import Foundation
import Observation
import OrcaProtocol

/// The items of one host's Bots, in memory only. Nothing is read unless someone looks at it: a change that
/// arrives meanwhile only marks what is stale.
@MainActor
@Observable
public final class BotItemsStore {
  /// The two sides of a Bot's drawer.
  public enum Pane: String, Sendable { case files, items }

  public enum Reading: Equatable, Sendable {
    case idle, loading
    /// What was read before stays. The host's own words, if it sent any.
    case failed(String?)
  }

  struct Link: Sendable {
    let client: any OrcaUnaryRpcTransport
    let access: BotItemAccess
    let cancelWithoutReason: Bool

    init(client: any OrcaUnaryRpcTransport, access: BotItemAccess, cancelWithoutReason: Bool = true) {
      self.client = client
      self.access = access
      self.cancelWithoutReason = cancelWithoutReason
    }
  }

  private struct List {
    var items: [String: BotItem] = [:]
    var counts: [BotItemStatus: Int] = [:]
    var seen: UInt64 = 0
    var nextClosed: String?
  }

  private struct Page {
    let bot: String
    var view: BotItemPageView?
    var reading: Reading = .idle
    var isStale = true
    /// When it was opened, counted in pages.
    var turn = 0
  }

  private static let keptPages = 20

  /// One question of one item. Every form that shows it draws the same status.
  private struct Asked: Hashable {
    let item: String
    let question: String
  }

  private enum Job {
    case page(String)
    case list(String, OrcaBotChange.Rows)
  }

  public private(set) var access: BotItemAccess = .hidden
  private var lists: [String: List] = [:]
  private var pages: [String: Page] = [:]
  private var readings: [String: Reading] = [:]
  private var older: Set<String> = []
  private var updating: Set<String> = []
  private var answers: [Asked: BotItemAnswerStatus] = [:]
  private var panes: [String: Pane] = [:]
  /// The page that is open in each Bot's drawer. It stays open while the drawer is closed.
  private var opened: [String: String] = [:]
  /// The newest event of each item when it was last looked at. Orca is not told.
  private var looked: [String: UInt64] = [:]

  /// The Bot whose items are on screen.
  @ObservationIgnored private(set) var watched: String?
  @ObservationIgnored private var asked = false
  @ObservationIgnored private var stale: [String: OrcaBotChange.Rows] = [:]
  /// Kept from the first Submit until the host has recorded the answer, so a repeat can't answer twice.
  @ObservationIgnored private var requests: [Asked: String] = [:]
  @ObservationIgnored private var sends = 0
  @ObservationIgnored private var turns = 0
  @ObservationIgnored private var epoch = 0
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private let link: @MainActor () async -> Link?
  @ObservationIgnored private let settle: Duration

  /// - Parameter settle: Notices come in bursts. The first one waits this long for the rest.
  init(settle: Duration = .milliseconds(150), link: @escaping @MainActor () async -> Link?) {
    self.settle = settle
    self.link = link
  }

  // MARK: - What is on screen

  public func pane(of bot: String) -> Pane { access == .hidden ? .files : panes[bot] ?? .files }

  public func setPane(_ pane: Pane, of bot: String) { panes[bot] = pane }

  /// Nil until the list was read once.
  public func board(of bot: String, at now: Date = .now) -> BotItemBoard? {
    guard let list = lists[bot] else { return nil }
    return BotItemBoard(
      Array(list.items.values), counts: list.counts, hasMoreClosed: list.nextClosed != nil,
      isUnread: { [looked] item in
        let seen = max(list.seen, looked[item.uid] ?? 0)
        return (item.othersLastEventId.flatMap(BotItemEvent.order) ?? 0) > seen
      }, now: now)
  }

  public func reading(_ bot: String) -> Reading { readings[bot] ?? .idle }
  public func isReadingOlder(_ bot: String) -> Bool { older.contains(bot) }
  public func isUpdating(_ uid: String) -> Bool { updating.contains(uid) }
  public func page(of uid: String) -> BotItemPageView? { pages[uid]?.view }
  public func readingPage(of uid: String) -> Reading { pages[uid]?.reading ?? .idle }

  /// How the answer to this question stands. Nil when it can be chosen.
  public func answer(to question: BotItemQuestion, of uid: String) -> BotItemAnswerStatus? {
    answers[Asked(item: uid, question: question.eventId)]
  }

  /// The item whose page is open for this Bot. Nil: its list is.
  public func openItem(of bot: String) -> String? { opened[bot] }

  /// Asks what this host allows, before anything offers it. A new connection asks again by itself.
  public func prepare() async {
    asked = true
    let next = await link()?.access ?? .hidden
    if access != next { access = next }
  }

  func prepareOnce() async { if !asked { await prepare() } }

  /// This Bot's items are on screen. Nil: nobody looks.
  public func watch(_ bot: String?) {
    guard watched != bot else { return }
    watched = bot
    if let bot, readings[bot] != .loading { readings[bot] = nil }
    if let bot, let uid = opened[bot] { turn(to: uid, of: bot) }
    wake()
  }

  /// Opens the page of one item in place of the list. Nil: back to the list.
  public func open(_ uid: String?, of bot: String) {
    if opened[bot] != uid { opened[bot] = uid }
    if let uid { turn(to: uid, of: bot) }
    wake()
  }

  private func turn(to uid: String, of bot: String) {
    var page = pages[uid] ?? Page(bot: bot)
    if case .failed = page.reading { page.reading = .idle }
    turns += 1
    page.turn = turns
    pages[uid] = page
    if pages.count > Self.keptPages, let oldest = pages.min(by: { $0.value.turn < $1.value.turn })?.key {
      pages[oldest] = nil
    }
  }

  public func retry() {
    guard let watched else { return }
    readings[watched] = nil
    if let uid = opened[watched] { pages[uid]?.reading = .idle }
    wake()
  }

  // MARK: - Changes

  func changed(_ change: OrcaBotChange) {
    for bot in lists.keys { mark(bot, change.rows(of: bot)) }
    for (uid, page) in pages where change.concerns(page.bot, [.items, .workers, .automations]) {
      markPage(uid)
    }
    wake(after: settle)
  }

  /// A new connection: notices were missed, and it may lead to another version of Orca.
  func connected() {
    for bot in lists.keys { mark(bot, .all) }
    for uid in pages.keys { markPage(uid) }
    if let watched { readings[watched] = nil }
    if asked { Task { await prepare() } }
    wake()
  }

  func disconnected() {
    epoch += 1
    task?.cancel()
    task = nil
    for (bot, reading) in readings where reading == .loading {
      readings[bot] = nil
      mark(bot, .all)
    }
    for (uid, page) in pages where page.reading == .loading { markPage(uid) }
  }

  /// Another host answers under this connection now.
  func forget() {
    disconnected()
    lists = [:]
    pages = [:]
    readings = [:]
    stale = [:]
    updating = []
    answers = [:]
    requests = [:]
    panes = [:]
    opened = [:]
    looked = [:]
    access = .hidden
  }

  private func mark(_ bot: String, _ rows: OrcaBotChange.Rows) {
    guard rows != .none else { return }
    stale[bot] = (stale[bot] ?? .none).joined(with: rows)
    if case .failed = readings[bot] { readings[bot] = nil }
  }

  private func markPage(_ uid: String) {
    pages[uid]?.isStale = true
    if pages[uid]?.reading != .idle { pages[uid]?.reading = .idle }
  }

  // MARK: - Reading

  /// One read at a time. What arrives meanwhile is read next.
  private func wake(after delay: Duration = .zero) {
    guard task == nil, nextJob() != nil else { return }
    let epoch = epoch
    task = Task { [weak self] in
      if delay > .zero { try? await Task.sleep(for: delay) }
      while !Task.isCancelled, let self, self.epoch == epoch, let job = self.nextJob() {
        await self.run(job)
      }
      if let self, self.epoch == epoch { self.task = nil }
    }
  }

  private func nextJob() -> Job? {
    guard let watched else { return nil }
    if let uid = opened[watched], let page = pages[uid], page.isStale, page.reading == .idle {
      return .page(uid)
    }
    guard readings[watched] == nil else { return nil }
    let rows = lists[watched] == nil ? .all : stale[watched] ?? .none
    return rows == .none ? nil : .list(watched, rows)
  }

  private func run(_ job: Job) async {
    let epoch = epoch
    switch job {
    case .page(let uid):
      pages[uid]?.reading = .loading
      pages[uid]?.isStale = false
      let mark = sends
      do {
        let detail = try await client().show(uid)
        guard self.epoch == epoch else { return }
        install(detail, asOf: mark)
        // A change that came meanwhile has already set it back.
        if pages[uid]?.reading == .loading { pages[uid]?.reading = .idle }
      } catch {
        guard self.epoch == epoch else { return }
        fail(uid, error)
      }
    case .list(let bot, let rows):
      readings[bot] = .loading
      stale[bot] = nil
      do {
        try await read(rows, of: bot, during: epoch)
        guard self.epoch == epoch else { return }
        readings[bot] = nil
      } catch {
        guard self.epoch == epoch else { return }
        stale[bot] = (stale[bot] ?? .none).joined(with: rows)
        readings[bot] = .failed((error as? OrcaRpcError)?.hostMessage)
      }
    }
  }

  private func client() async throws -> BotItemsClient {
    guard let link = await link() else { throw OrcaRpcError.closed }
    if access != link.access { access = link.access }
    guard link.access != .hidden else { throw OrcaRpcError.closed }
    return BotItemsClient(link.client)
  }

  private func read(_ rows: OrcaBotChange.Rows, of bot: String, during epoch: Int) async throws {
    let client = try await client()
    guard self.epoch == epoch else { return }
    if case .some(var uids, let workers) = rows, let list = lists[bot] {
      if workers { uids.formUnion(list.items.values.filter(\.linksWorker).map(\.uid)) }
      guard !uids.isEmpty else { return }
      if uids.count <= 100 {
        let page = try await client.items(uids.sorted(), bot: bot)
        guard self.epoch == epoch else { return }
        for uid in uids { lists[bot]?.items[uid] = nil }
        add(page, to: bot)
        return
      }
    }
    let page = try await client.list(bot: bot)
    guard self.epoch == epoch else { return }
    let last = lists[bot]
    lists[bot] = List()
    add(page, to: bot)
    lists[bot]?.nextClosed = page.nextClosed
    guard let last, page.nextClosed != nil else { return }
    // Older pages that were opened stay. They begin where this one ends.
    let end = page.items.filter { !$0.status.isOpen }.compactMap(\.lastActivityAt).min() ?? .distantPast
    let kept = last.items.values.filter { item in
      !item.status.isOpen && lists[bot]?.items[item.uid] == nil && (item.lastActivityAt ?? .distantPast) < end
    }
    guard !kept.isEmpty else { return }
    for item in kept { lists[bot]?.items[item.uid] = item }
    lists[bot]?.nextClosed = last.nextClosed
  }

  private func add(_ page: BotItemPage, to bot: String) {
    for item in page.items { lists[bot]?.items[item.uid] = item }
    if !page.counts.isEmpty { lists[bot]?.counts = page.counts }
    if let seen = page.seenEventId.flatMap(BotItemEvent.order) { lists[bot]?.seen = seen }
  }

  /// The next page of closed items.
  public func readOlder(_ bot: String) async {
    guard let cursor = lists[bot]?.nextClosed, older.insert(bot).inserted else { return }
    defer { older.remove(bot) }
    let epoch = epoch
    guard let page = try? await client().closed(bot: bot, after: cursor), self.epoch == epoch,
      lists[bot]?.nextClosed == cursor
    else { return }
    add(page, to: bot)
    lists[bot]?.nextClosed = page.nextClosed
  }

  private func install(_ detail: BotItemDetail, asOf mark: Int) {
    let item = detail.item
    let view = BotItemPageView(detail)
    if pages[item.uid] != nil, pages[item.uid]?.view != view { pages[item.uid]?.view = view }
    let isOpen = watched.map { opened[$0] == item.uid } ?? false
    if isOpen, let last = item.lastEventId.flatMap(BotItemEvent.order) { looked[item.uid] = last }
    guard let waiting = detail.waiting else { return }
    let asked = Asked(item: item.uid, question: waiting.eventId)
    // The host took the answer and still waits on the same question. It wants another one.
    if answers[asked] == .sent, sends == mark {
      answers[asked] = nil
      requests[asked] = nil
    }
  }

  private func fail(_ uid: String, _ error: any Error) {
    if (error as? OrcaRpcError)?.situation == "not_found" {
      drop(uid)
      return
    }
    pages[uid]?.isStale = true
    pages[uid]?.reading = .failed((error as? OrcaRpcError)?.hostMessage)
  }

  /// It was deleted. Whoever shows its page goes back to the list.
  private func drop(_ uid: String) {
    if let bot = pages[uid]?.bot {
      lists[bot]?.items[uid] = nil
      mark(bot, .some([uid], workers: false))
    }
    pages[uid] = nil
    for (bot, open) in opened where open == uid { opened[bot] = nil }
  }

  // MARK: - Answering

  /// Sends what a person chose. The item is read first, because the Bot may have moved on. The answer shows
  /// as given only when the host says so, and Orca wakes the Bot itself.
  public func send(_ picks: [BotItemPick], to question: BotItemQuestion, of uid: String) async {
    let asked = Asked(item: uid, question: question.eventId)
    guard answers[asked]?.isLocked != true, let answer = BotItemAnswer(question, picks: picks) else { return }
    answers[asked] = .sending
    let request = requests[asked] ?? "forcas:\(question.eventId.prefix(64)):" + UUID().uuidString.lowercased()
    requests[asked] = request
    let epoch = epoch
    let status = await send(answer, to: question, of: uid, request: request)
    // Another host answers now. Its items have nothing to do with this one.
    guard self.epoch == epoch || answers[asked] != nil else { return }
    answers[asked] = status
    if let detail = try? await client().show(uid), self.epoch == epoch {
      install(detail, asOf: sends)
      if let bot = pages[uid]?.bot { mark(bot, .some([uid], workers: false)) }
      wake(after: settle)
    } else if status == .failed(.missing) {
      drop(uid)
    }
  }

  private func send(
    _ answer: BotItemAnswer, to question: BotItemQuestion, of uid: String, request: String
  ) async -> BotItemAnswerStatus {
    guard let link = await link() else { return .failed(.offline) }
    guard case .answers(let namesRequest, let skips) = link.access else {
      return .failed(link.access == .hidden ? .offline : .needsUpdate)
    }
    let client = BotItemsClient(link.client)
    // A read that began before the host took the answer says nothing about it.
    defer { sends += 1 }
    do {
      let now = try await client.show(uid)
      guard now.waiting?.eventId == question.eventId else {
        switch now.outcome(of: question.eventId) {
        // An earlier try arrived after all, or it was answered elsewhere.
        case .answered: return .sent
        case .closed: return .failed(.closed)
        case .replaced, .waiting: return .failed(.changed)
        }
      }
      guard now.waiting?.decisions == question.decisions else { return .failed(.changed) }
      try await client.answer(
        answer, item: uid, question: question.eventId, request: namesRequest ? request : nil, skips: skips)
      return .sent
    } catch {
      return .failed(BotItemAnswerStatus.Problem(error))
    }
  }

  /// The person chooses again after a problem.
  public func dismissProblem(with question: BotItemQuestion, of uid: String) {
    let asked = Asked(item: uid, question: question.eventId)
    if answers[asked]?.problem != nil { answers[asked] = nil }
  }

  // MARK: - Status & Snooze

  /// Moves an item to a new status and refreshes the list and detail page. Returns a concise error on failure.
  @discardableResult
  public func setStatus(
    _ status: BotItemStatus, of uid: String, bot: String, note: String? = nil
  ) async -> String? {
    guard updating.insert(uid).inserted else { return nil }
    defer { updating.remove(uid) }
    guard let link = await link(), link.access.canManageStatus else { return "Host offline" }
    let client = BotItemsClient(link.client)
    let epoch = epoch
    do {
      try await client.setStatus(
        status, of: uid, bot: bot, note: note, cancelWithoutReason: link.cancelWithoutReason)
      guard self.epoch == epoch else { return nil }
      await refreshAfterMutation(uid, bot: bot, client: client, during: epoch)
      return nil
    } catch {
      guard self.epoch == epoch else { return nil }
      if (error as? OrcaRpcError)?.situation == "not_found" {
        drop(uid)
        return "Item removed"
      }
      return (error as? OrcaRpcError)?.hostMessage ?? "Couldn’t update item"
    }
  }

  /// Snoozes an item until `until`, or unsnoozes when `until` is nil. Returns a concise error on failure.
  @discardableResult
  public func snooze(
    _ uid: String, othersLastEventId: String, until: Date?, bot: String
  ) async -> String? {
    guard updating.insert(uid).inserted else { return nil }
    defer { updating.remove(uid) }
    guard let link = await link(), link.access.canManageStatus else { return "Host offline" }
    let client = BotItemsClient(link.client)
    let epoch = epoch
    do {
      try await client.snooze(uid, othersLastEventId: othersLastEventId, until: until, bot: bot)
      guard self.epoch == epoch else { return nil }
      await refreshAfterMutation(uid, bot: bot, client: client, during: epoch)
      return nil
    } catch {
      guard self.epoch == epoch else { return nil }
      if (error as? OrcaRpcError)?.situation == "not_found" {
        drop(uid)
        return "Item removed"
      }
      return (error as? OrcaRpcError)?.hostMessage ?? "Couldn’t snooze item"
    }
  }

  private func refreshAfterMutation(
    _ uid: String, bot: String, client: BotItemsClient, during epoch: Int
  ) async {
    if pages[uid] != nil, let detail = try? await client.show(uid), self.epoch == epoch {
      install(detail, asOf: sends)
    }
    if let page = try? await client.items([uid], bot: bot), self.epoch == epoch {
      lists[bot]?.items[uid] = nil
      add(page, to: bot)
    } else if self.epoch == epoch {
      mark(bot, .some([uid], workers: false))
      wake()
    }
  }

  deinit { task?.cancel() }
}

extension BotItem {
  fileprivate var linksWorker: Bool {
    links.contains { if case .worker = $0 { true } else { false } }
  }
}
