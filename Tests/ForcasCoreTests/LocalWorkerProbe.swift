import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

extension LocalRuntimeProbe {
  /// Use the Unix history projection and, if available, an existing local WebSocket pairing.
  /// No seeding, pairing, viewing acknowledgements, worker controls or session writes.
  func testWorkerSnapshot() async throws {
    guard ProcessInfo.processInfo.environment["FORCAS_LOCAL_PROBE"] == "read-only" else {
      throw XCTSkip("Run make probe with a local Orca runtime.")
    }
    guard let found = SystemLocalRuntimeDiscoverer().discoverLocal(),
      let socket = found.metadata.unixSocketPath, let proof = found.metadata.authToken
    else { throw XCTSkip("No local Orca runtime.") }
    let client = LiveOrcaTransportFactory().makeUnixClient(socketPath: socket, authToken: proof)
    do {
      let bots = try await client.call(method: "bots.list", timeoutSeconds: 6)
      var sessions: [(id: String, live: Bool)] = []
      var sidebarCount = 0
      for bot in (bots["bots"]?.arrayValue ?? []).compactMap(OrcaBot.parse) where bot.hostId == "local" {
        let tree = try await client.call(method: "bots.chatTree", params: ["botId": .string(bot.id)])
        for chat in tree["chats"]?.arrayValue ?? [] {
          guard let chatId = chat["chatId"]?.stringValue else { continue }
          let children = BotChatWorkers(chatId: chatId, raw: chat)
          XCTAssertEqual(children.running.count, chat["running"]?.arrayValue?.count ?? 0)
          XCTAssertEqual(children.finished.count, chat["finished"]?.arrayValue?.count ?? 0)
          sidebarCount += children.running.count + children.finished.count
          guard chat["closed"] != true else { continue }
          let live = children.runningTotal > 0
          let session = chat["liveSessionId"]?.stringValue ?? chatId
          guard live || children.finishedTotal > 0, WorkerParty.address(session: session) != nil
          else { continue }
          sessions.append((session, live))
        }
      }
      print("Worker probe decoded \(sidebarCount) sidebar rows.")
      var attempts = 0
      for session in sessions.sorted(by: { $0.live && !$1.live }).prefix(12) {
        let id = JSONValue.string(session.id)
        let list = try await client.call(method: "orchestration.sessionWorkers", params: ["session": id])
        guard let roster = SessionWorkers(list), !roster.workers.isEmpty else { continue }
        XCTAssertEqual(roster.workers.count, list["workers"]?.arrayValue?.count)
        let history = try await client.call(
          method: "agentSession.history", params: ["sessionId": id, "direction": "tail", "limit": 1])
        attempts += 1
        guard let page = history["page"], page["sessionId"] == id,
          let raw = page["backgroundTasks"], raw != .null
        else { continue }
        guard let state = BackgroundTaskState(raw) else {
          XCTFail("Undecodable background task snapshot")
          return
        }
        XCTAssertTrue(OrcaHistoryPage.parse(page).backgroundTasks == state)
        XCTAssertEqual(state.tasks.count, raw["tasks"]?.arrayValue?.count ?? 0)
        XCTAssertEqual(state.settledTasks.count, raw["settledTasks"]?.arrayValue?.count ?? 0)
        XCTAssertEqual(state.children.count, raw["children"]?.arrayValue?.count ?? 0)
        guard let presence = state.workerDock else { continue }
        XCTAssertFalse(presence.revision.isEmpty)
        print(
          "Worker probe decoded history.backgroundTasks. Workers \(roster.workers.count), dock open \(presence.open), tasks \(state.tasks.count), settled \(state.settledTasks.count), children \(state.children.count)."
        )
        if ProcessInfo.processInfo.environment["FORCAS_LOCAL_STREAM_PROBE"] == "read-only" {
          try await checkLocalStream(
            session: session.id, runtime: found.metadata.runtimeId, workers: roster.workers)
        }
        return
      }
      throw XCTSkip("No current Bot worker presence in \(attempts) dispatched chat snapshots.")
    } catch let error as XCTSkip {
      throw error
    } catch OrcaRpcError.rpcError(let code, _, _) {
      XCTFail("Worker snapshot RPC refused (\(code))")
    } catch {
      XCTFail("Could not read worker snapshot")
    }
  }

  private func checkLocalStream(session: String, runtime: String, workers: [SessionWorker]) async throws {
    guard let offer = FileCredentialStore(directory: FileCredentialStore.defaultDirectory).loadPairingOffer(),
      let host = URL(string: offer.endpoint)?.host,
      ["127.0.0.1", "::1", "[::1]", "localhost"].contains(host)
    else {
      print("Subscription probe unavailable without an existing local pairing.")
      return
    }
    let client = LiveOrcaTransportFactory().makeWebSocketClient(offer: offer)
    do {
      try await client.connect()
      let status = try await client.call(method: "status.get", timeoutSeconds: 5)
      guard status["runtimeId"]?.stringValue == runtime else { throw OrcaRpcError.invalidResponse }
      let (frames, sink) = AsyncStream.makeStream(
        of: OrcaRpcStreamFrame.self, bufferingPolicy: .bufferingOldest(1))
      let stream = try await client.subscribe(
        method: "agentSession.subscribe", params: ["sessionId": .string(session)]
      ) { frame in
        sink.yield(frame)
        sink.finish()
      }
      let timeout = Task {
        try await Task.sleep(for: .seconds(10))
        sink.finish()
      }
      let first = await frames.first { _ in true }
      timeout.cancel()
      await client.cancelLocalStream(requestId: stream)
      _ = try? await client.call(
        method: "agentSession.unsubscribe",
        params: [
          "sessionId": .string(session), "subscriptionId": .string(stream)
        ])
      guard let frame = first?.result, frame["sessionId"]?.stringValue == session,
        frame["type"] == "snapshot"
      else {
        XCTFail("Expected a stream snapshot from the requested session")
        await client.disconnect()
        return
      }
      guard let raw = frame["backgroundTasks"], let state = BackgroundTaskState(raw),
        let presence = state.workerDock
      else {
        XCTFail(
          "Missing snapshot worker presence. Field absent \(frame["backgroundTasks"] == nil), null \(frame["backgroundTasks"] == .null)."
        )
        await client.disconnect()
        return
      }
      XCTAssertEqual(state.tasks.count, raw["tasks"]?.arrayValue?.count ?? 0)
      XCTAssertEqual(state.settledTasks.count, raw["settledTasks"]?.arrayValue?.count ?? 0)
      XCTAssertEqual(state.children.count, raw["children"]?.arrayValue?.count ?? 0)
      print("Subscription decoded snapshot.backgroundTasks. Dock open \(presence.open).")
      checkMail(frame["page"] ?? .null, workers: workers)
      if let party = WorkerParty.address(session: session) {
        let flags = OrcaModelCapabilities(status: status)
        print(
          "Host advertises paired owner \(flags.pairedWorkerDockOwner), approvals \(flags.pairedWorkerApprovals)."
        )
        if presence.open {
          try await checkWorkers(client, party: party, approvals: false)
        }
        if flags.pairedWorkerApprovals {
          try await checkWorkers(client, party: party, approvals: true)
        }
      }
      await client.disconnect()
    } catch {
      await client.disconnect()
      throw error
    }
  }

  private func checkMail(_ page: JSONValue, workers: [SessionWorker]) {
    let items = OrcaHistoryPage.parse(page).items
    var mail = 0
    var slices = 0
    var results = 0
    var matched = 0
    var reports = 0
    for item in items {
      guard let source = item.detail.agentSource, let notice = source.mail,
        item.detail.textBlocks.count == 1, let text = item.detail.textBlocks[0]["text"]?.stringValue
      else { continue }
      for member in notice.messages {
        mail += 1
        guard let fields = member.content?.fields(in: text, shortened: item.detail.shortened) else {
          continue
        }
        slices += 1
        if fields.messageType == "worker_done" {
          results += 1
          let sender = source.senders.filter { $0.party?.address == member.from }
          if let worker = SessionWorker.matching(sender, at: item.observedAt, in: workers),
            fields.dispatchId == nil || fields.dispatchId == worker.dispatchId
          {
            matched += 1
            if fields.reportPath != nil { reports += 1 }
          }
        }
      }
    }
    print(
      "Stream page decoded \(items.count) items, \(mail) mail members, \(slices) ranges, \(results) worker results, \(matched) matched senders, \(reports) reports."
    )
  }

  /// A non-current view avoids the current-only delegation backfill. Stop after the first publication.
  private func checkWorkers(_ client: any OrcaStreamingRpcTransport, party: String, approvals: Bool)
    async throws
  {
    let method = approvals ? "orchestration.workerApprovalsSubscribe" : "orchestration.workerDockSubscribe"
    var params: [String: JSONValue] = ["party": .string(party)]
    if !approvals { params["includeRows"] = true }
    let (frames, sink) = AsyncStream.makeStream(
      of: OrcaRpcStreamFrame.self, bufferingPolicy: .bufferingOldest(256))
    let id = try await client.subscribe(method: method, params: params) { frame in
      if case .dropped = sink.yield(frame) { sink.finish() }
      if !approvals || !frame.ok || frame.result?["type"] == "end" || frame.result?["type"] == "complete" {
        sink.finish()
      }
    }
    let timeout = Task {
      try await Task.sleep(for: .seconds(10))
      sink.finish()
    }
    var complete = false
    var began = false
    var count = 0
    for await frame in frames {
      guard frame.ok, let raw = frame.result else { break }
      if approvals {
        switch WorkerApprovalsFrame(raw) {
        case .begin: began = true
        case .approval: count += 1
        case .complete: complete = began
        case .end, nil: XCTFail("Invalid approval publication")
        }
      } else if let dock = WorkerDockSnapshot(raw) {
        XCTAssertEqual(dock.identities.count, raw["identities"]?.arrayValue?.count)
        XCTAssertEqual(dock.rows.count, raw["rows"]?.arrayValue?.count)
        count = dock.currentRows(cached: []).count
        XCTAssertEqual(count, dock.rows.count)
        complete = true
      }
    }
    timeout.cancel()
    await client.cancelLocalStream(requestId: id)
    _ = try await client.call(
      method: "orchestration.workerApprovalsUnsubscribe", params: ["subscriptionId": .string(id)])
    XCTAssertTrue(complete, "Incomplete \(method) publication")
    if complete { print("Decoded \(method) with \(count) entries.") }
  }
}
