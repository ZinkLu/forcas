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
        !Task.isCancelled, let item = BotItemQuestionState(reply: response), item.uid == uid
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

  func changed(_ change: OrcaBotChange) {
    if !observed.isEmpty, change.touches(observed) { invalidate() }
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
    // The card asks what may be answered here only once it has something to ask.
    async let ready: Void = botItems.prepareOnce()
    let item = await feeds.questions.read(uid, client: client)
    await ready
    return currentVisit(feeds) ? item : nil
  }

  /// Sends what was chosen for one question. The chat, the pop-up and the drawer share how it stands
  /// through `botItems.answer(to:of:)`, and none of them shows it as answered before the host does.
  public func answerItem(_ uid: String, _ question: BotItemQuestion, _ picks: [BotItemPick]) async {
    await botItems.send(picks, to: question, of: uid)
    chat.workerFeeds?.questions.invalidate()
  }
}
