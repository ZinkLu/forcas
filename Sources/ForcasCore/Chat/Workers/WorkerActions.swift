import Foundation
import OrcaProtocol

extension ForcasStore {
  func currentVisit(_ feeds: ChatWorkerFeeds) -> Bool {
    !Task.isCancelled && chat.workerFeeds === feeds && connectionID == feeds.connection
      && activeSessionId == feeds.session && chatReady && connectionStatus.isConnected
      && !workspaceSuspended && !transcriptOnly && historyProblem == nil
  }

  public var canControlWorkerDock: Bool {
    guard let feeds = chat.workerFeeds, currentVisit(feeds), allowsChatActions,
      wsClient != nil, feeds.dock.available, !feeds.rewinding
    else { return false }
    return followUps?.capabilities?.pairedWorkerDockOwner == true
  }

  public var canAnswerWorkerApproval: Bool {
    guard let feeds = chat.workerFeeds, currentVisit(feeds), allowsChatActions,
      wsClient != nil, feeds.approvals.available, !feeds.rewinding
    else { return false }
    return followUps?.capabilities?.pairedWorkerApprovals == true
  }

  public func answerWorkerApproval(
    _ entry: WorkerApprovalEntry, decision: WorkerApprovalDecision, for feeds: ChatWorkerFeeds
  ) async {
    guard currentVisit(feeds), canAnswerWorkerApproval else { return }
    await feeds.approvals.answer(entry, decision: decision)
  }

  /// Re-read the authoritative identity at activation, including settlement and ownership.
  public func stopWorker(_ row: WorkerDockEntry, for feeds: ChatWorkerFeeds) async {
    guard currentVisit(feeds), canControlWorkerDock, let client = wsClient,
      let current = feeds.dock.rows.first(where: { $0.id == row.id && $0.dispatchId == row.dispatchId }),
      row.canStop, current.canStop, feeds.pending.insert(row.dispatchId).inserted
    else { return }
    defer { feeds.pending.remove(row.dispatchId) }
    do {
      let reply = try await client.call(
        method: "orchestration.workerDockStop",
        params: [
          "party": .string(feeds.party), "dispatch": .string(row.dispatchId),
          "requestId": .string(UUID().uuidString)
        ])
      guard currentVisit(feeds) else { return }
      guard reply["dispatchId"]?.stringValue == row.dispatchId,
        reply["state"] == "stopped" || reply["alreadySettled"] == true
      else { throw OrcaRpcError.invalidResponse }
      if reply["helperStopError"]?.stringValue != nil || reply["helperWarning"]?.stringValue != nil {
        activeDraft.actionNote = "Some helpers may still be running."
      }
      feeds.sessionWorkers.refresh()
    } catch {
      if currentVisit(feeds) { activeDraft.actionError = "Worker stop unconfirmed" }
    }
  }

  public func clearWorker(_ row: WorkerDockEntry, for feeds: ChatWorkerFeeds) async {
    guard currentVisit(feeds), canControlWorkerDock, let client = wsClient,
      let current = feeds.dock.rows.first(where: { $0.id == row.id && $0.dispatchId == row.dispatchId }),
      current.canClear, row.canClear, let settlement = row.settlement, current.settlement == settlement,
      feeds.pending.insert(row.dispatchId).inserted
    else { return }
    defer { feeds.pending.remove(row.dispatchId) }
    do {
      let reply = try await client.call(
        method: "orchestration.workerDockAcknowledge",
        params: [
          "party": .string(feeds.party), "acknowledged": true,
          "settlements": [["dispatchId": .string(row.dispatchId), "settlement": .string(settlement)]]
        ])
      guard reply["acknowledged"] == true else { throw OrcaRpcError.invalidResponse }
    } catch {
      if currentVisit(feeds) { activeDraft.actionError = "Couldn’t clear worker" }
    }
  }

  public func workerResult(dispatch: String, for feeds: ChatWorkerFeeds) async -> WorkerDockResult? {
    guard currentVisit(feeds), !dispatch.isEmpty, let client = transport,
      let result = try? await client.call(
        method: "orchestration.workerDockResult",
        params: ["party": .string(feeds.party), "dispatch": .string(dispatch)]),
      let report = WorkerDockResult(result), report.dispatchId == dispatch, currentVisit(feeds)
    else { return nil }
    return report
  }

  public var canStopBackgroundRow: Bool {
    guard let feeds = chat.workerFeeds, currentVisit(feeds), allowsChatActions,
      !feeds.rewinding, let flags = followUps?.capabilities
    else { return false }
    return flags.backgroundTaskStop && flags.backgroundTaskRowStop
      && chat.backgroundTasks?.supportsTaskStop == true
  }

  public var canStopAllBackgroundTasks: Bool {
    guard let feeds = chat.workerFeeds, currentVisit(feeds), allowsChatActions,
      !feeds.rewinding, followUps?.capabilities?.backgroundTaskStop == true,
      let state = chat.backgroundTasks, state.supportsStopAll
    else { return false }
    return !state.tasks.isEmpty || state.children.contains { $0.membership == .live }
  }

  /// Never widen a rejected row target to a whole-turn or whole-session cancellation.
  public func stopBackgroundTask(_ id: String, for feeds: ChatWorkerFeeds) async {
    guard canStopBackgroundRow, chat.backgroundTasks?.canStop(taskId: id) == true else { return }
    await cancelBackgroundTasks(task: id, for: feeds)
  }

  public func stopAllBackgroundTasks(for feeds: ChatWorkerFeeds) async {
    guard canStopAllBackgroundTasks else { return }
    await cancelBackgroundTasks(task: nil, for: feeds)
  }

  private func cancelBackgroundTasks(task: String?, for feeds: ChatWorkerFeeds) async {
    guard currentVisit(feeds), let client = transport, !feeds.stoppingProvider else { return }
    feeds.stoppingProvider = true
    defer { feeds.stoppingProvider = false }
    let method = "agentSession.cancel"
    var fields: [String: JSONValue] = ["scope": "background-tasks", "turnId": "background-tasks"]
    if let task { fields["taskId"] = .string(task) }
    let params = OrcaChatMutation.parameters(
      method: method, session: feeds.session, fence: currentFence,
      operation: CanonicalFingerprint.makeOperationId(), fields: fields)
    do {
      let reply = try await client.call(method: method, params: params)
      guard reply["ok"] == true, reply["value"]?["cancelled"] == true,
        reply["value"]?["turnId"]?.stringValue.map({ $0 == "background-tasks" }) != false
      else { throw OrcaRpcError.invalidResponse }
    } catch {
      if currentVisit(feeds) { activeDraft.actionError = "Background stop unconfirmed" }
    }
  }

  public func canReadCommand(_ invocation: ChildInvocation, for feeds: ChatWorkerFeeds) -> Bool {
    currentVisit(feeds) && followUps?.capabilities?.backgroundTaskChildViews == true
      && chat.backgroundTasks?.commandDetailsAvailable.contains(invocation) == true
  }

  /// Command previews are not the command. Fetch the exact bytes only for an explicit detail request.
  public func backgroundCommand(_ invocation: ChildInvocation, for feeds: ChatWorkerFeeds) async -> String? {
    let cutoff = ContinuousClock.now + .seconds(10)
    let generation = feeds.commandGeneration
    guard canReadCommand(invocation, for: feeds), let client = transport,
      let result = try? await client.call(
        method: "agentSession.backgroundCommand",
        params: [
          "sessionId": .string(feeds.session), "childWorkId": .string(invocation.childWorkId),
          "invocation": [
            "invocationId": .string(invocation.invocationId),
            "generation": .int(Int64(invocation.generation))
          ]
        ], timeoutSeconds: 10),
      ContinuousClock.now < cutoff, generation == feeds.commandGeneration,
      canReadCommand(invocation, for: feeds)
    else { return nil }
    return result["command"]?.stringValue
  }
}
