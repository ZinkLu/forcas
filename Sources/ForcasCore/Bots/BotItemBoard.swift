import Foundation
import OrcaProtocol

/// One line in the list of a Bot's items.
public struct BotItemRow: Identifiable, Equatable, Sendable {
  /// A directly jumpable Worker linked to this item.
  public struct WorkerJump: Equatable, Sendable {
    public let title: String
    public let link: WorkerLink
    public let agent: String?
    public let isRunning: Bool
  }

  /// A directly jumpable non-PR web page linked to this item.
  public struct WebJump: Equatable, Sendable {
    public let title: String
    public let url: URL
  }

  public let item: BotItem
  /// Drawn in gray between the open and the closed ones.
  public let isSnoozed: Bool
  /// Someone else changed it since it was last looked at.
  public let isUnread: Bool
  /// Workers still at it. A chain of follow-ups is one Worker.
  public let workers: Int
  /// Best Worker to jump to directly from the row (newest live Worker first, else newest clickable Worker).
  public let primaryWorker: WorkerJump?
  public let pullRequest: BotItemPullRequest?
  public let primaryWebURL: WebJump?
  /// First pending question line for Needs You cards.
  public let questionPrompt: String?
  public let activity: Date

  public var id: String { item.uid }
  public var chat: BotItem.Chat? { item.chat }
  /// Only a Waiting item waits on anything. It gives way first when the line is short.
  public var wait: String? { item.status == .waiting ? item.wait : nil }
  /// True when the row carries active secondary metadata worth its own compact strip.
  public var hasContextLine: Bool {
    wait != nil || workers > 0 || pullRequest != nil || primaryWebURL != nil
  }

  init(_ item: BotItem, unread: Bool, now: Date) {
    self.item = item
    isSnoozed = item.isSnoozed(at: now)
    isUnread = unread
    let running = item.links.compactMap { link -> String? in
      guard case .worker(let worker) = link, worker.state == .working else { return nil }
      return worker.current
    }
    workers = Set(running).count
    pullRequest = item.pullRequests.last
    activity = item.activity(at: now)
    if item.status == .needsYou, let question = item.question {
      let raw = question.decisions.first?.question ?? question.text
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      questionPrompt = trimmed.isEmpty ? nil : trimmed
    } else {
      questionPrompt = nil
    }
    let chips = BotItemChip.list(item)
    let jumps: [WorkerJump] = chips.compactMap { chip in
      guard case .worker(let link?, let state, let agent) = chip.target else { return nil }
      return WorkerJump(title: chip.title, link: link, agent: agent, isRunning: state == .working)
    }
    primaryWorker = jumps.last(where: \.isRunning) ?? jumps.last
    primaryWebURL =
      chips.compactMap { chip -> WebJump? in
        guard case .web(let url) = chip.target else { return nil }
        return WebJump(title: chip.title, url: url)
      }.first
  }

  /// Matches titles, `#number`, wait text, question prompt, PR ref, worker titles, web host, and chat title.
  public func matches(_ query: String) -> Bool {
    let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !needle.isEmpty else { return true }
    let normalized = needle.hasPrefix("#") ? String(needle.dropFirst()) : needle
    if !normalized.isEmpty, String(item.number) == normalized { return true }
    if item.title.localizedCaseInsensitiveContains(needle) { return true }
    if let wait, wait.localizedCaseInsensitiveContains(needle) { return true }
    if let questionPrompt, questionPrompt.localizedCaseInsensitiveContains(needle) { return true }
    if let pullRequest {
      if pullRequest.ref.localizedCaseInsensitiveContains(needle)
        || "#\(pullRequest.number)".localizedCaseInsensitiveContains(needle)
      {
        return true
      }
    }
    if let primaryWebURL, primaryWebURL.title.localizedCaseInsensitiveContains(needle) { return true }
    if let title = item.chat?.title, title.localizedCaseInsensitiveContains(needle) { return true }
    for link in item.links {
      if case .worker(let worker) = link, let title = worker.title,
        title.localizedCaseInsensitiveContains(needle)
      {
        return true
      }
    }
    return false
  }

  /// `2 workers · PR #45`, without the wait and the age beside it.
  public var facts: [String] {
    var facts: [String] = []
    if workers > 0 { facts.append(workers == 1 ? "1 worker" : "\(workers) workers") }
    if let pullRequest { facts.append("PR #\(pullRequest.number)") }
    return facts
  }

  public func age(at now: Date) -> String { Self.age(activity, at: now) }

  /// `now`, `12m`, `2h` or `3d`.
  public static func age(_ date: Date, at now: Date) -> String {
    guard date > .distantPast else { return "" }
    let minutes = Int(min(5_000_000, max(0, now.timeIntervalSince(date) / 60)))
    if minutes < 1 { return "now" }
    if minutes < 60 { return "\(minutes)m" }
    return minutes < 1440 ? "\(minutes / 60)h" : "\(minutes / 1440)d"
  }
}

/// One status group in the Bot Items list.
public struct BotItemSection: Identifiable, Equatable, Sendable {
  public enum Group: String, Sendable, CaseIterable {
    case needsYou, working, waiting, planned, snoozed, closed

    public var title: String {
      switch self {
      case .needsYou: "Needs You"
      case .working: "In Progress"
      case .waiting: "Waiting"
      case .planned: "Planned"
      case .snoozed: "Snoozed"
      case .closed: "Closed"
      }
    }

    /// Needs You always stays visible at the top so pending owner decisions are never folded away.
    public var isCollapsible: Bool { self != .needsYou }

    static func of(_ row: BotItemRow) -> Self {
      if !row.item.status.isOpen { return .closed }
      if row.isSnoozed { return .snoozed }
      switch row.item.status {
      case .needsYou: return .needsYou
      case .working: return .working
      case .waiting: return .waiting
      case .planned: return .planned
      case .done, .canceled: return .closed
      }
    }
  }

  public let id: Group
  public let rows: [BotItemRow]
  public var title: String { id.title }
  public var isCollapsible: Bool { id.isCollapsible }
}

/// A Bot's items as its drawer lists them.
public struct BotItemBoard: Equatable, Sendable {
  /// Needs You, In Progress, Waiting and Planned, each by its latest activity.
  public let open: [BotItemRow]
  /// `open`, then the snoozed and the closed ones that were read.
  public let all: [BotItemRow]
  /// What the host counts, with the closed ones it has not sent.
  public let total: Int
  public let hasMoreClosed: Bool

  init(
    _ items: [BotItem], counts: [BotItemStatus: Int], hasMoreClosed: Bool, isUnread: (BotItem) -> Bool,
    now: Date
  ) {
    let order = Dictionary(uniqueKeysWithValues: BotItemStatus.allCases.enumerated().map { ($1, $0) })
    let rows = items.map { BotItemRow($0, unread: isUnread($0), now: now) }
    let recent = { (left: BotItemRow, right: BotItemRow) in
      (left.activity, left.item.number) > (right.activity, right.item.number)
    }
    open = rows.filter { $0.item.status.isOpen && !$0.isSnoozed }.sorted { left, right in
      let (first, second) = (order[left.item.status] ?? 0, order[right.item.status] ?? 0)
      return first == second ? recent(left, right) : first < second
    }
    let snoozed = rows.filter(\.isSnoozed).sorted {
      ($0.item.snoozedUntil ?? .distantFuture, $1.item.number)
        < ($1.item.snoozedUntil ?? .distantFuture, $0.item.number)
    }
    all = open + snoozed + rows.filter { !$0.item.status.isOpen }.sorted(by: recent)
    total = max(all.count, counts.values.reduce(0, +))
    self.hasMoreClosed = hasMoreClosed
  }

  /// Groups rows by status in priority order. A non-empty query filters across all loaded items.
  public func sections(showingAll: Bool, query: String = "") -> [BotItemSection] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let source = trimmed.isEmpty ? (showingAll ? all : open) : all.filter { $0.matches(trimmed) }
    var buckets: [BotItemSection.Group: [BotItemRow]] = [:]
    for row in source {
      buckets[BotItemSection.Group.of(row), default: []].append(row)
    }
    return BotItemSection.Group.allCases.compactMap { group in
      guard let rows = buckets[group], !rows.isEmpty else { return nil }
      return BotItemSection(id: group, rows: rows)
    }
  }
}

extension BotItem {
  /// Every pull request the item links, its Workers' and plain links to one included. Each appears once,
  /// where it was linked last: Orca appends.
  var pullRequests: [BotItemPullRequest] {
    var known: [String: BotItemPullRequest] = [:]
    var order: [String] = []
    for link in links {
      guard let request = link.pullRequest else { continue }
      let key = request.ref.lowercased()
      order.removeAll { $0 == key }
      order.append(key)
      // Only some of the links say whether it is merged.
      if known[key]?.state == nil || request.state != nil { known[key] = request }
    }
    return order.compactMap { known[$0] }
  }
}

extension BotItemLink {
  var pullRequest: BotItemPullRequest? {
    switch self {
    case .worker(let worker): worker.pullRequest
    case .pullRequest(_, let request): request
    case .web(let url): Self.reference(of: url).flatMap(BotItemPullRequest.init(ref:))
    case .file, .automation: nil
    }
  }

  private static func reference(of url: URL) -> String? {
    let parts = url.path().split(separator: "/")
    guard ["github.com", "www.github.com"].contains(url.host()?.lowercased()), parts.count >= 4,
      parts[2] == "pull"
    else { return nil }
    return "\(parts[0])/\(parts[1])#\(parts[3])"
  }
}

/// What an item is about, as one chip each.
public struct BotItemChip: Identifiable, Equatable, Sendable {
  public enum Target: Equatable, Sendable {
    /// Nil when it never started.
    case worker(WorkerLink?, BotItemLink.Worker.State, agent: String? = nil)
    case pullRequest(URL?, BotItemPullRequest.State?)
    /// The path as the Bot wrote it. `BotItemPath` says whether it opens.
    case file(String)
    case web(URL)
  }

  public static let preview = 5

  public let id: String
  public let title: String
  public let target: Target

  public var isEnabled: Bool {
    switch target {
    case .worker(let link, _, _): link != nil
    case .pullRequest(let url, _): url != nil
    case .file, .web: true
    }
  }

  /// Workers, pull requests, files, then web pages. A finished Worker keeps its place.
  static func list(_ item: BotItem) -> [Self] {
    var seen = Set<String>()
    var workers: [Self] = []
    var files: [Self] = []
    var pages: [Self] = []
    for link in item.links {
      switch link {
      case .worker(let worker):
        guard seen.insert("worker:" + worker.current).inserted else { continue }
        // The last step of a chain is where it stands now.
        let steps = item.links.compactMap { link -> BotItemLink.Worker? in
          if case .worker(let step) = link, step.current == worker.current { step } else { nil }
        }
        let latest = steps.last ?? worker
        workers.append(
          Self(
            id: "worker:" + worker.current, title: latest.title ?? worker.title ?? "Worker",
            target: .worker(
              latest.address.flatMap { WorkerLink(address: $0) }, latest.state,
              agent: latest.agent ?? worker.agent)))
      case .file(let path):
        guard seen.insert("file:" + path).inserted else { continue }
        files.append(Self(id: "file:" + path, title: OrcaHostPath.name(path), target: .file(path)))
      case .web(let url):
        guard link.pullRequest == nil, seen.insert("web:" + url.absoluteString).inserted else { continue }
        pages.append(Self(id: "web:" + url.absoluteString, title: page(url), target: .web(url)))
      case .pullRequest, .automation: break
      }
    }
    let requests = item.pullRequests
    let home = homeRepository(requests)
    let shown = requests.map { request in
      Self(
        id: "pr:" + request.ref.lowercased(), title: name(request, home: home),
        target: .pullRequest(request.url, request.state))
    }
    return workers + shown + files + pages
  }

  /// `#45` in the repository most of the item's pull requests share, `owner/repo#45` in another.
  static func name(_ request: BotItemPullRequest, home: String?) -> String {
    let repository = request.ref.split(separator: "#").first.map { $0.lowercased() }
    return repository == home ? "#\(request.number)" : request.ref
  }

  static func homeRepository(_ requests: [BotItemPullRequest]) -> String? {
    var counts: [(name: String, count: Int)] = []
    for request in requests {
      guard let name = request.ref.split(separator: "#").first.map({ $0.lowercased() }) else { continue }
      if let index = counts.firstIndex(where: { $0.name == name }) {
        counts[index].count += 1
      } else {
        counts.append((name, 1))
      }
    }
    // The first one wins a tie.
    return counts.reversed().max { $0.count < $1.count }?.name
  }

  private static func page(_ url: URL) -> String {
    let host = url.host() ?? ""
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }
}

/// One line of an item's Activity.
public struct BotItemTrace: Identifiable, Equatable, Sendable {
  public enum Author: Equatable, Sendable { case you, bot, orca }

  public enum Content: Equatable, Sendable {
    case added(Author)
    case moved(BotItemStatus, note: String?)
    case comment(Author, String)
    /// Short names: `#45`, `report.md`.
    case linked([String])
    case worker(title: String, finished: BotItemLink.Worker.State?)
  }

  public let id: String
  public let at: Date
  public let content: Content

  /// Newest first. What the question above already says is left out.
  /// - Parameter waiting: The comment that asks it.
  static func list(_ item: BotItem, _ events: [BotItemEvent], waiting: String?) -> [Self] {
    let home = BotItemChip.homeRepository(item.pullRequests)
    var lines: [Self] = []
    for (index, event) in events.enumerated() {
      guard event.id != waiting, let at = event.at else { continue }
      let previous = events[..<index].last { ![.snoozed, .unsnoozed].contains($0.kind) }
      guard let content = content(event, after: previous, home: home) else { continue }
      lines.append(Self(id: event.id, at: at, content: content))
    }
    for chip in BotItemChip.list(item) {
      guard case .worker = chip.target else { continue }
      let steps = item.links.compactMap { link -> BotItemLink.Worker? in
        if case .worker(let step) = link, "worker:" + step.current == chip.id { step } else { nil }
      }
      if let start = steps.compactMap(\.startedAt).min() {
        lines.append(
          Self(id: chip.id + ":start", at: start, content: .worker(title: chip.title, finished: nil)))
      }
      if let last = steps.last, let end = last.settledAt {
        lines.append(
          Self(id: chip.id + ":end", at: end, content: .worker(title: chip.title, finished: last.state)))
      }
    }
    return lines.enumerated().sorted { ($0.element.at, $0.offset) > ($1.element.at, $1.offset) }
      .map(\.element)
  }

  private static func content(_ event: BotItemEvent, after last: BotItemEvent?, home: String?) -> Content? {
    let author: Author
    switch event.actor {
    case .owner: author = .you
    case .bot: author = .bot
    case .orca: author = .orca
    }
    switch event.kind {
    case .made: return .added(author)
    case .commented: return event.text.map { .comment(author, $0) }
    case .status:
      guard let status = event.status else { return nil }
      // One write asks and moves, and one answers and moves. Its comment says both.
      let together = last?.kind == .commented && last?.at == event.at && last?.actor == event.actor
      if together, event.cause == "answer" || status == .needsYou && event.text == nil { return nil }
      return .moved(status, note: event.text)
    case .linked:
      let names = event.refs.compactMap { name($0, home: home) }
      return names.isEmpty ? nil : .linked(names)
    case .waitEnded, .edited, .reassigned, .snoozed, .unsnoozed: return nil
    }
  }

  /// A Worker's own line says when it started.
  private static func name(_ ref: String, home: String?) -> String? {
    guard let colon = ref.firstIndex(of: ":") else { return nil }
    let value = String(ref[ref.index(after: colon)...])
    switch ref[..<colon] {
    case "pr": return BotItemPullRequest(ref: value).map { "PR " + BotItemChip.name($0, home: home) } ?? value
    case "file": return OrcaHostPath.name(value)
    case "url":
      guard let url = BotItemLink.webURL(value) else { return nil }
      let request = BotItemLink.web(url).pullRequest
      return request.map { "PR " + BotItemChip.name($0, home: home) } ?? url.host()
    default: return nil
    }
  }
}

/// Everything the page of one item shows.
public struct BotItemPageView: Equatable, Sendable {
  public let item: BotItem
  /// The question to answer now.
  public let question: BotItemQuestion?
  /// It waits on a question only Orca can show.
  public let asksElsewhere: Bool
  public let chips: [BotItemChip]
  /// At most 50 events, newest first.
  public let activity: [BotItemTrace]

  init(_ detail: BotItemDetail) {
    item = detail.item
    question = detail.waiting
    asksElsewhere = detail.asksElsewhere
    chips = BotItemChip.list(detail.item)
    activity = BotItemTrace.list(detail.item, detail.events, waiting: detail.waiting?.eventId)
  }
}
