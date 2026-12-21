import Foundation
import Observation
import OrcaProtocol

/// Only visible question rows request item state. A notice invalidates these reads; there is no
/// per-item timer, and multiple asks on one item share a single in-flight read and result.
@MainActor
@Observable
public final class BotItemQuestions {
  public private(set) var generation = 0
  private var cache: [String: BotItemQuestionState] = [:]
  @ObservationIgnored private var requests: [String: Task<BotItemQuestionState?, Never>] = [:]
  @ObservationIgnored private var stopped = false
  @ObservationIgnored private var observed = Set<String>()

  /// Menus reuse the transcript's validated state without issuing an RPC for every historical ask.
  public func knownState(for uid: String) -> BotItemQuestionState? { cache[uid] }

  func read(_ uid: String, client: any OrcaUnaryRpcTransport) async -> BotItemQuestionState? {
    guard !stopped, !uid.isEmpty, uid.utf8.count <= 512, uid.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    observed.insert(uid)
    if let item = cache[uid] { return item }
    if let request = requests[uid] { return await request.value }
    let generation = generation
    let request = Task<BotItemQuestionState?, Never> {
      guard !Task.isCancelled,
        let response = try? await client.call(
          method: "bots.items.owner.show", params: ["item": .string(uid), "newest": true],
          timeoutSeconds: 8),
        !Task.isCancelled, let item = response["item"].flatMap(BotItemQuestionState.init), item.uid == uid
      else { return nil }
      return item
    }
    requests[uid] = request
    let item = await request.value
    guard !stopped, generation == self.generation else { return nil }
    requests.removeValue(forKey: uid)
    if let item { cache[uid] = item }
    return item
  }

  func changed(_ event: JSONValue) {
    guard !observed.isEmpty else { return }
    if let kinds = event["kinds"]?.stringArrayValue, !kinds.isEmpty, !kinds.contains("items") { return }
    if let named = event["itemUids"]?.objectValue,
      let bots = event["kindBots"]?["items"]?.stringArrayValue ?? event["botIds"]?.stringArrayValue,
      !bots.isEmpty, bots.allSatisfy({ named[$0]?.stringArrayValue != nil }),
      observed.isDisjoint(with: bots.flatMap({ named[$0]?.stringArrayValue ?? [] }))
    {
      return
    }
    invalidate()
  }

  func invalidate() {
    guard !stopped, !observed.isEmpty else { return }
    for request in requests.values { request.cancel() }
    requests.removeAll()
    cache.removeAll()
    generation &+= 1
    observed.removeAll()
  }

  func stop() {
    invalidate()
    stopped = true
  }

  deinit {
    for request in requests.values { request.cancel() }
  }
}

extension ForcasStore {
  public func botQuestionState(for uid: String, in feeds: ChatWorkerFeeds) async -> BotItemQuestionState? {
    guard currentVisit(feeds), let client = transport else { return nil }
    let item = await feeds.questions.read(uid, client: client)
    return currentVisit(feeds) ? item : nil
  }
}
