import OrcaProtocol
import SwiftUI

struct WorkerDetails: View {
  let presenter: WorkerPanelPresenter
  let turn: ChatTurnIndicator
  let threads: SubagentThreads
  let parentKey: String
  let isCompact: Bool
  let slotActive: Bool
  let callbacks: ChatCallbacks

  private var roster: WorkerRoster { WorkerRoster(turn, source: .provider) }

  /// Whether the open detail sheet currently owns the shared `CanvasPagePool` slot.
  @MainActor
  static func claimsCanvas(
    presenter: WorkerPanelPresenter, turn: ChatTurnIndicator, threads: SubagentThreads
  ) -> Bool {
    switch presenter.detail {
    case .report: return presenter.reportClaimsCanvas
    case .subagent(let agent):
      guard let head = threads.heads[agent] else { return false }
      return SubagentSheet.hasCanvasContent(head: head, rows: threads.children[head.id] ?? [])
    case .task(let id, _):
      let roster = WorkerRoster(turn, source: .provider)
      guard let row = roster.rows.first(where: { $0.id == id }),
        let agent = row.subagent, let head = threads.heads[agent]
      else { return false }
      return SubagentSheet.hasCanvasContent(head: head, rows: threads.children[head.id] ?? [])
    case .stop, .stopTask, .stopAll, nil:
      return false
    }
  }

  @ViewBuilder
  var body: some View {
    switch presenter.detail {
    case .report(let dispatch):
      WorkerReport(
        dispatch: dispatch, presenter: presenter, parentKey: parentKey, isCompact: isCompact,
        slotActive: slotActive, callbacks: callbacks, close: presenter.close
      ).id(dispatch)
    case .task(let id, let generation):
      if let row = roster.rows.first(where: { $0.id == id }) {
        if let agent = row.subagent, let head = threads.heads[agent] {
          sheet(head)
        } else {
          WorkerTaskDetails(
            row: row, current: generation == turn.workerState.commandGeneration, isCompact: isCompact,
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
      head: head, rows: threads.children[head.id] ?? [], parentKey: parentKey, isCompact: isCompact,
      slotActive: slotActive, callbacks: callbacks, close: presenter.close)
  }

  private func stopConfirmation(
    _ title: String, message: String, _ stop: @escaping @MainActor () async -> Void
  ) -> some View {
    WorkerPanel(title: title, isCompact: isCompact, close: presenter.close) {
      WorkerConfirmation(message: message, confirm: "Stop", cancel: presenter.close) {
        presenter.close()
        Task { await stop() }
      }
    }
  }

  private var unavailable: some View {
    WorkerPanel(title: "Worker changed", isCompact: isCompact, close: presenter.close) {
      WorkerAction(title: "Close", action: presenter.close)
    }
  }
}

private struct WorkerReport: View {
  let dispatch: String
  let presenter: WorkerPanelPresenter
  let parentKey: String
  let isCompact: Bool
  let slotActive: Bool
  let callbacks: ChatCallbacks
  let close: () -> Void
  @Environment(\.canvasPagePool) private var injectedPool
  @Environment(\.glassPalette) private var glass
  @State private var report: WorkerDockResult?
  @State private var loaded = false
  @State private var nestedPresenter = WorkerPanelPresenter()

  private func markdownSource(_ body: String) -> CanvasProjection.Source {
    let item = OrcaChatItem(
      itemId: "\u{1f}report:" + dispatch, sequence: 0, observedAt: 0,
      kind: .assistantMessage(text: body, isStreaming: false))
    var turn = ChatTurnIndicator(working: false)
    turn.suppressBotMarkers = false
    return CanvasProjection.Source(
      segments: [.item(item)], rows: [ChatRow(item: item)], turn: turn, heads: [:],
      queue: QueuePresentation([], transcript: true), queueActions: .init(), callbacks: callbacks)
  }

  var body: some View {
    WorkerPanel(title: report?.title ?? "Worker result", isCompact: isCompact, close: close) {
      if let report {
        HStack {
          Text(verbatim: report.name)
          Spacer()
          WorkerStatus(badge: .outcome(report.outcome))
        }
        if report.report {
          let pool = injectedPool ?? .shared
          let key = parentKey + "\u{1f}report:" + dispatch
          let entry = pool.entry(forKey: key)
          ChatCanvas(
            source: markdownSource(report.body), session: key, isLoaded: true,
            insets: CanvasBridge.Insets(top: 8, bottom: 8), isCompact: true, isActive: slotActive,
            entry: entry, details: nestedPresenter
          )
          .frame(height: isCompact ? 200 : 320)
          .clipShape(.rect(cornerRadius: 10, style: .continuous))
          .glassBox(glass.sheetSubtle, radius: 10, stroke: glass.subtle)
        } else {
          WorkerScroll(limit: isCompact ? 200 : 360) {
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
      presenter.reportClaimsCanvas = false
      let value = await callbacks.workerResult?(dispatch)
      guard !Task.isCancelled else { return }
      report = value
      loaded = true
      presenter.reportClaimsCanvas = (value?.report == true)
    }
    .onDisappear { presenter.reportClaimsCanvas = false }
  }
}

private struct WorkerTaskDetails: View {
  let row: WorkerRosterRow
  let current: Bool
  let isCompact: Bool
  let callbacks: ChatCallbacks
  let close: () -> Void
  @State private var command: String?
  @State private var loaded = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    WorkerPanel(title: row.title, isCompact: isCompact, close: close) {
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
        WorkerScroll(limit: isCompact ? 180 : 260) {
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
