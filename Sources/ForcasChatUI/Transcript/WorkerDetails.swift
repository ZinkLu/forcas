import OrcaProtocol
import SwiftUI

struct WorkerDetails: View {
  let presenter: WorkerPanelPresenter
  let turn: ChatTurnIndicator
  let threads: SubagentThreads
  let callbacks: ChatCallbacks

  private var roster: WorkerRoster { WorkerRoster(turn, source: .provider) }

  @ViewBuilder
  var body: some View {
    switch presenter.detail {
    case .report(let dispatch):
      WorkerReport(dispatch: dispatch, callbacks: callbacks, close: presenter.close).id(dispatch)
    case .task(let id, let generation):
      if let row = roster.rows.first(where: { $0.id == id }) {
        if let agent = row.subagent, let head = threads.heads[agent] {
          sheet(head)
        } else {
          WorkerTaskDetails(
            row: row, current: generation == turn.workerState.commandGeneration,
            callbacks: callbacks, close: presenter.close)
        }
      } else {
        unavailable
      }
    case .stop(let selected, let generation):
      if generation == turn.workerState.dockGeneration, let stop = callbacks.stopWorker,
        let row = turn.workerState.dock.first(where: {
          $0.id == selected.id && $0.dispatchId == selected.dispatchId && $0.canStop
        })
      {
        stopConfirmation(row.title, message: "Stop this worker and its helpers?") { await stop(row) }
      } else {
        unavailable
      }
    case .stopTask(let id, let target):
      if let stop = callbacks.stopBackgroundTask,
        let row = roster.rows.first(where: { $0.id == id && $0.providerTarget == target })
      {
        stopConfirmation(row.title, message: "Stop this background task?") { await stop(target) }
      } else {
        unavailable
      }
    case .stopAll:
      if let stop = callbacks.stopAllBackgroundTasks {
        stopConfirmation("Stop background tasks?", message: "Stop all background tasks in this chat.") {
          await stop()
        }
      } else {
        unavailable
      }
    case .subagent(let agent):
      if let head = threads.heads[agent] { sheet(head) } else { unavailable }
    case nil: EmptyView()
    }
  }

  private func sheet(_ head: SubagentHead) -> some View {
    SubagentSheet(
      head: head, rows: threads.children[head.id] ?? [], callbacks: callbacks, close: presenter.close)
  }

  private func stopConfirmation(
    _ title: String, message: String, _ stop: @escaping @MainActor () async -> Void
  ) -> some View {
    WorkerPanel(title: title, close: presenter.close) {
      WorkerConfirmation(message: message, confirm: "Stop", cancel: presenter.close) {
        presenter.close()
        Task { await stop() }
      }
    }
  }

  private var unavailable: some View {
    WorkerPanel(title: "Worker changed", close: presenter.close) {
      WorkerAction(title: "Close", action: presenter.close)
    }
  }
}

private struct WorkerReport: View {
  let dispatch: String
  let callbacks: ChatCallbacks
  let close: () -> Void
  @State private var report: WorkerDockResult?
  @State private var loaded = false

  var body: some View {
    WorkerPanel(title: report?.title ?? "Worker result", close: close) {
      if let report {
        HStack {
          Text(verbatim: report.name)
          Spacer()
          WorkerStatus(badge: .outcome(report.outcome))
        }
        WorkerScroll(limit: 360) {
          if report.report {
            ChatMarkdownView(text: report.body, assistant: false, streaming: false, callbacks: callbacks)
          } else {
            Text(verbatim: report.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
        }
        WorkerAction(title: "Copy") { callbacks.copy(report.body) }
      } else if loaded {
        Text("Result unavailable")
        WorkerAction(title: "Open in Orca", action: callbacks.openOrca)
      } else {
        Text("Loading…")
      }
    }
    .task(id: dispatch) {
      let value = await callbacks.workerResult?(dispatch)
      guard !Task.isCancelled else { return }
      report = value
      loaded = true
    }
  }
}

private struct WorkerTaskDetails: View {
  let row: WorkerRosterRow
  let current: Bool
  let callbacks: ChatCallbacks
  let close: () -> Void
  @State private var command: String?
  @State private var loaded = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    WorkerPanel(title: row.title, close: close) {
      HStack(spacing: 8) {
        WorkerStatus(badge: row.badge)
        if let model = row.model { Text(verbatim: model).lineLimit(1).truncationMode(.tail) }
        Spacer(minLength: 0)
        WorkerTokens(count: row.tokens)
        WorkerDuration(start: row.start, end: row.end, live: !row.settled)
          .font(.chat(10)).foregroundStyle(glass.secondary)
      }
      if let note = row.note, note != row.detail { Text(verbatim: note).textSelection(.enabled) }
      if current && command != nil || row.detail != nil {
        WorkerScroll(limit: 260) {
          Text(verbatim: (current ? command : nil) ?? row.detail ?? "")
            .font(row.command ? .chatMono(11) : .chat(12))
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
      }
      if row.invocation != nil && callbacks.backgroundCommand != nil && current && !loaded {
        Text("Loading command…")
      } else if row.link == nil {
        WorkerAction(title: "Open in Orca", action: callbacks.openOrca)
      }
    }.task(id: row.invocation) {
      command = nil
      guard current, let invocation = row.invocation, let read = callbacks.backgroundCommand else { return }
      let value = await read(invocation)
      guard !Task.isCancelled else { return }
      command = value
      loaded = true
    }
  }
}
