import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

extension LocalRuntimeProbe {
  /// Opens real chats the way a polling Forcas does, then follows the running ones by their pages alone.
  /// The ring must keep up with the count Orca itself resolves. No session writes or acknowledgements.
  /// Prints percentages and counts only.
  @MainActor
  func testContextUsageFollowsTheHost() async throws {
    guard ProcessInfo.processInfo.environment["FORCAS_LOCAL_PROBE"] == "read-only" else {
      throw XCTSkip("Run make probe with a local Orca runtime.")
    }
    guard let found = SystemLocalRuntimeDiscoverer().discoverLocal(),
      let socket = found.metadata.unixSocketPath, let proof = found.metadata.authToken
    else { throw XCTSkip("No local Orca runtime.") }
    let client = LiveOrcaTransportFactory().makeUnixClient(socketPath: socket, authToken: proof)
    let listed = try await client.call(method: "agent.list", params: [:], timeoutSeconds: 6)
    let agents = (listed["agents"]?.arrayValue ?? []).filter { $0["kind"] == "chat" }
    let all = Set(agents.compactMap { $0["orcaSessionId"]?.stringValue })
    let busy = Set(agents.filter { $0["state"] == "working" }.compactMap { $0["orcaSessionId"]?.stringValue })

    func options(_ session: String) async -> OrcaComposerOptions? {
      let reply = try? await client.call(
        method: "agentSession.options", params: ["sessionId": .string(session)], timeoutSeconds: 7)
      guard let reply, reply["ok"] != false else { return nil }
      return OrcaComposerOptions(reply)
    }

    /// Nil while the host's own answer moves, so there is nothing fixed to compare with.
    func agrees(_ store: ForcasStore, _ session: String) async throws -> Bool? {
      guard let before = await options(session)?.context else { return nil }
      await store.reloadActiveChatHistory(sessionId: session)
      // A turn that opens without a count asks for the last one on its own.
      for _ in 0..<20 where store.activeDraft.contextUsage != before.usage {
        try await Task.sleep(for: .milliseconds(50))
      }
      guard let after = await options(session)?.context, before == after else { return nil }
      return store.activeDraft.contextUsage == before.usage
    }

    var running: [(session: String, store: ForcasStore)] = []
    var opened = 0
    var counted = 0
    var pageAlone = 0
    for session in busy.sorted().prefix(3) + all.subtracting(busy).sorted().prefix(6) {
      let store = ForcasStore(credentialStore: SessionCredentials())
      store.connection.unixClient = client
      store.activeSessionId = session
      await store.reloadActiveChatHistory(sessionId: session)
      guard store.chatReady, let answer = await options(session), let facts = answer.context else { continue }
      opened += 1
      if facts.usage != nil { counted += 1 }
      let draft = store.activeDraft
      if facts.usage != nil, draft.contextUsage == facts.usage { pageAlone += 1 }
      draft.contextLedger.answer(answer, asked: draft.contextLedger.epoch)
      if let same = try await agrees(store, session) {
        XCTAssertTrue(same, "An opened chat must show the host's count")
      }
      if busy.contains(session) { running.append((session, store)) }
    }
    guard opened > 0 else { throw XCTSkip("No local chat reports its context.") }
    print(
      "Context probe opened \(opened) chats, \(counted) with a count, \(pageAlone) from the page alone.")

    for (index, chat) in running.enumerated() {
      var compared = 0
      var seen: [OrcaContextUsage?] = [chat.store.activeDraft.contextUsage]
      for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(500))
        guard let same = try await agrees(chat.store, chat.session) else { continue }
        compared += 1
        XCTAssertTrue(same, "The ring of a running chat fell behind the host")
        let usage = chat.store.activeDraft.contextUsage
        if seen.last != usage { seen.append(usage) }
      }
      let path = seen.map { $0.map { "\($0.percent)%" } ?? "none" }.joined(separator: " → ")
      print("Running chat \(index + 1): \(compared) comparisons, \(seen.count - 1) changes, \(path).")
    }
  }
}
