import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

extension WorkerFeedTests {
  func testBotQuestionReadsShareVisitsAndOnlyRefreshForRelevantChanges() async throws {
    let client = MockWebSocketTransport()
    let method = "bots.items.owner.show"
    await client.on(method) { _ in
      ["item": ["uid": "u", "status": "needs_you", "lastEventId": "e20", "waitingAsk": "e20"]]
    }
    let store = connected(client)
    let visit = UUID()
    store.beginWorkerObservation(visit: visit, for: store.activeDraft)
    let feeds = try XCTUnwrap(store.chat.workerFeeds)
    let initial = await client.calls.filter { $0.method == method }
    XCTAssertTrue(initial.isEmpty)
    async let first = store.botQuestionState(for: "u", in: feeds)
    async let second = store.botQuestionState(for: "u", in: feeds)
    let results = await [first, second]
    XCTAssertEqual(results[0]?.waitingAsk, "e20")
    XCTAssertEqual(results[0], results[1])
    feeds.questions.changed(OrcaBotChange(["kinds": ["status"]]))
    feeds.questions.changed(
      OrcaBotChange(["kinds": ["items"], "botIds": ["b"], "itemUids": ["b": ["other"]]]))
    XCTAssertEqual(feeds.questions.generation, 0)
    _ = await store.botQuestionState(for: "u", in: feeds)
    let reads = await client.calls.filter { $0.method == method }
    XCTAssertEqual(reads.count, 1)
    XCTAssertEqual(reads.first?.params, ["item": "u", "newest": true])
    await client.on(method) { _ in ["item": ["uid": "u", "status": "done", "lastEventId": "e21"]] }
    feeds.questions.changed(OrcaBotChange(["kinds": ["items"], "botIds": ["b"], "itemUids": ["b": ["u"]]]))
    let current = await store.botQuestionState(for: "u", in: feeds)
    XCTAssertEqual(current?.status, "done")
    let mismatch = await store.botQuestionState(for: "other", in: feeds)
    XCTAssertNil(mismatch)
    store.endWorkerObservation(visit: visit)
    let stopped = await store.botQuestionState(for: "u", in: feeds)
    XCTAssertNil(stopped)
    let calls = await client.calls.filter { $0.method == method }
    XCTAssertEqual(calls.count, 3)
  }
}
