import Foundation
import OrcaProtocol

extension CompanionStore {
  /// Only the foreground project's tab registry is live. Other worktrees use
  /// worktree.ps summaries, and a selection always checks the actual host tab.
  func observeProjectTabs() {
    guard running, case .worktree(let id, let key, _)? = detailTarget,
      let store = source(id)?.session, !store.workspaceSuspended, let client = store.wsClient,
      store.navigation.routeIssue(for: key) == nil, store.navigation.worktreeID == key
    else { return }
    let route = routeID
    let epoch = store.connectionID
    tabTask?.cancel()
    tabTask = Task { [weak self, weak store] in
      let (frames, sink) = AsyncStream.makeStream(
        of: JSONValue.self, bufferingPolicy: .bufferingNewest(1))
      guard
        let stream = try? await client.subscribe(
          method: "session.tabs.subscribe", params: ["worktree": .string(key.worktree)],
          onFrame: { frame in
            guard frame.ok, let raw = frame.result, raw["type"] != "end" else {
              sink.finish()
              return
            }
            // No tab-delta capability advertised. Orca sends full, replaceable snapshots.
            if raw["type"] == "snapshot" || raw["type"] == "updated" { sink.yield(raw) }
          })
      else { return }
      for await raw in frames {
        guard let self, let store, !Task.isCancelled, routeID == route,
          epoch == store.connectionID, detailTarget != nil, !store.workspaceSuspended,
          let tree = tree(id, key)?.workspace, store.navigation.worktreeID == key
        else { break }
        guard raw["worktree"]?.stringValue == key.worktree else { continue }
        if raw["removed"] == true {
          store.scheduleCatalogRefresh(metadata: false)
          continue
        }
        guard tree.acceptsTabSnapshot(raw) else { continue }
        let terminals =
          inventory(id, epoch: epoch) ?? store.navigation.currentTabs.compactMap(\.terminal)
        let rows = store.outline.mergingNames(tree.tabs(snapshot: raw, agents: nil, terminals: terminals))
        if rows != store.navigation.currentTabs || store.outline.tabs[key] != rows {
          // Keep the last observed label (including a reset) if a later list only has a PTY handle.
          let reported = Dictionary(uniqueKeysWithValues: rows.compactMap(\.terminal).map { ($0.id, $0) })
          for (index, tty) in (inventories[id] ?? []).enumerated() where tty.workspace == key {
            if let tab = reported[tty.id], tab.knowsCustomTitle, tty.isSameProcess(as: tab) {
              inventories[id]?[index].customTitle = tab.customTitle
            }
          }
          store.outline.install(rows, tree: key)
          store.navigation.currentTabs = rows
          store.navigation.sessionIssue = nil
          store.reconcileSelection(in: rows, complete: true)
          rebuild()
          reconcileRoute()
        }
      }
      await client.cancelLocalStream(requestId: stream)
      // Cancellation must not cancel the scoped remote unsubscribe itself.
      _ = await Task {
        try? await client.call(
          method: "session.tabs.unsubscribe",
          params: [
            "worktree": .string(key.worktree), "subscriptionId": .string(stream)
          ], timeoutSeconds: 3)
      }.value
    }
  }
}
