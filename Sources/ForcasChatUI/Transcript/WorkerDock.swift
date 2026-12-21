import OrcaProtocol
import SwiftUI

struct WorkerDockChip: View {
  let roster: WorkerRoster
  let expanded: Bool
  let toggle: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    Button(action: toggle) {
      HStack(spacing: 6) {
        if roster.mark == .idle {
          Image(systemName: "person.2").font(.system(size: 11)).foregroundStyle(glass.agent)
        } else {
          ActivityDot(roster.mark)
        }
        Text(verbatim: roster.label).font(.chat(11, medium: true)).lineLimit(1)
        WorkerTokens(count: roster.tokens)
        ChatChevron(expanded: expanded)
      }.padding(.horizontal, 10).frame(height: 28).foregroundStyle(glass.primary)
        .glassBox(glass.sheetSubtle, radius: 14, stroke: glass.strong)
    }.glassControl().accessibilityLabel("Workers, \(roster.label)")
      .accessibilityValue(expanded ? "Expanded" : "Collapsed")
  }
}

struct WorkerDockRoster: View {
  let roster: WorkerRoster
  let state: ChatWorkerState
  let callbacks: ChatCallbacks
  var limit: CGFloat = 204
  @Environment(\.colorScheme) private var scheme
  @Environment(\.showWorkerDetail) private var showDetail

  var body: some View {
    let glass = Glass(scheme)
    WorkerScroll(limit: limit) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(roster.rows) { row in
          WorkerDockRow(row: row, state: state, callbacks: callbacks)
        }
        ForEach(roster.elsewhere) { other in
          HStack(spacing: 8) {
            Image(systemName: "bubble.left.and.bubble.right")
            Text(verbatim: other.title.map { "Elsewhere · " + $0 } ?? "Elsewhere").lineLimit(1)
            Spacer(minLength: 0)
            Text("\(other.running) running").foregroundStyle(glass.secondary)
            if let address = WorkerParty.address(session: other.sessionId),
              let link = WorkerLink(address: address), let open = callbacks.openWorker
            {
              WorkerAction(title: "Open") { open(link) }
            } else {
              WorkerAction(title: "Open in Orca", action: callbacks.openOrca)
            }
          }.frame(minHeight: 32).padding(.horizontal, 10)
        }
        if roster.incomplete || (roster.rows.isEmpty && roster.elsewhere.isEmpty) {
          HStack {
            Text(roster.incomplete ? "Some tasks unavailable" : "Worker status unavailable")
              .foregroundStyle(glass.secondary)
            Spacer(minLength: 0)
            WorkerAction(title: "Open in Orca", action: callbacks.openOrca)
          }.frame(minHeight: 32).padding(.horizontal, 10)
        }
        if callbacks.stopAllBackgroundTasks != nil {
          WorkerAction(title: "Stop all background tasks", destructive: true) { showDetail?(.stopAll) }
            .disabled(state.stoppingProvider)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
      }.padding(.vertical, 4)
    }
    .font(.chat(11)).foregroundStyle(glass.primary)
    .glassBox(glass.sheetSubtle, radius: 10, stroke: glass.subtle)
  }
}

private struct WorkerDockRow: View {
  let row: WorkerRosterRow
  let state: ChatWorkerState
  let callbacks: ChatCallbacks
  @Environment(\.colorScheme) private var scheme
  @Environment(\.showWorkerDetail) private var showDetail
  @State private var hovering = false

  var body: some View {
    let glass = Glass(scheme)
    HStack(alignment: .top, spacing: 8) {
      WorkerAvatar(
        agent: row.agent, callbacks: callbacks, fallback: row.command ? "terminal" : "person.crop.circle"
      )
      .frame(height: 24)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(verbatim: row.title).font(.chat(11, medium: true)).lineLimit(1)
            .help(row.title).layoutPriority(1)
          WorkerStatus(badge: row.badge, compact: true)
          Spacer(minLength: 0)
          WorkerTokens(count: row.tokens)
          WorkerDuration(start: row.start, end: row.end, live: !row.settled)
            .font(.chatMono(10)).foregroundStyle(glass.secondary).lineLimit(1)
        }.frame(minHeight: 24)
        if let note = row.note, !note.isEmpty {
          Text(verbatim: note).font(.chat(11)).foregroundStyle(glass.secondary).lineLimit(2)
            .fixedSize(horizontal: false, vertical: true).help(note).padding(.bottom, 3)
        }
      }
      HStack(spacing: 5) {
        controls
        if let link = row.link, let open = callbacks.openWorker {
          WorkerAction(title: "Open") { open(link) }
        } else if row.link == nil {
          WorkerAction(title: "Details") { showDetail?(.task(row.id, state.commandGeneration)) }
        } else {
          WorkerAction(title: "Open in Orca", action: callbacks.openOrca)
        }
      }.fixedSize()
    }
    .padding(.horizontal, 10).padding(.vertical, 4)
    .background(hovering ? glass.hover : .clear)
    .onHover { hovering = $0 }
  }

  @ViewBuilder
  private var controls: some View {
    if let worker = row.dock {
      let pending = state.pending.contains(worker.dispatchId)
      if worker.resultId != nil || worker.settlement != nil, callbacks.workerResult != nil {
        WorkerAction(title: "Result") { showDetail?(.report(worker.dispatchId)) }
      }
      if worker.canClear, callbacks.clearWorker != nil {
        WorkerAction(title: pending ? "Clearing…" : "Clear") {
          Task { await callbacks.clearWorker?(worker) }
        }.disabled(pending)
      } else if worker.canStop, callbacks.stopWorker != nil {
        WorkerAction(title: pending ? "Stopping…" : "Stop") {
          showDetail?(.stop(worker, state.dockGeneration))
        }.disabled(pending)
      }
    } else if let target = row.providerTarget, callbacks.stopBackgroundTask != nil {
      WorkerAction(title: "Stop") { showDetail?(.stopTask(row.id, target)) }
        .disabled(state.stoppingProvider)
    }
  }
}

enum WorkerDetail {
  case report(String)
  case task(String, Int)
  case stop(WorkerDockEntry, Int)
  case stopTask(String, String)
  case stopAll
  case subagent(String)
}

@Observable
@MainActor
final class WorkerPanelPresenter {
  var detail: WorkerDetail?
  func callAsFunction(_ detail: WorkerDetail) { self.detail = detail }
  func close() { detail = nil }
}

extension EnvironmentValues {
  @Entry var showWorkerDetail: WorkerPanelPresenter?
}

struct WorkerPanel<Content: View>: View {
  let title: String
  let close: () -> Void
  @ViewBuilder let content: () -> Content
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    ZStack {
      glass.scrim.contentShape(Rectangle()).onTapGesture(perform: close)
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          Text(verbatim: title).font(.chat(13, medium: true)).lineLimit(2)
          Spacer(minLength: 0)
          Button(action: close) {
            Image(systemName: "xmark").font(.system(size: 11, weight: .medium))
              .frame(width: 24, height: 24).glassBox(glass.hover, radius: 12)
          }.glassControl().keyboardShortcut(.cancelAction).accessibilityLabel("Close")
        }
        content()
      }.font(.chat(12)).foregroundStyle(glass.primary)
        .padding(14).frame(maxWidth: 480, alignment: .leading)
        .glassBox(glass.overlay, radius: 14, stroke: glass.strong)
        .shadow(color: glass.sheetShadow, radius: 14, y: 5)
        .padding(16)
    }
  }
}

struct WorkerConfirmation: View {
  let message: String
  let confirm: String
  let cancel: () -> Void
  let perform: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(verbatim: message).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        Spacer()
        WorkerAction(title: "Cancel", action: cancel)
        WorkerAction(title: confirm, prominent: true, action: perform)
      }
    }
  }
}

public struct ChatRewindConfirmation: View {
  let cancel: () -> Void
  let perform: () -> Void

  public init(cancel: @escaping () -> Void, perform: @escaping () -> Void) {
    self.cancel = cancel
    self.perform = perform
  }

  public var body: some View {
    WorkerPanel(title: "Rewind chat?", close: cancel) {
      WorkerConfirmation(
        message:
          "Remove this message and everything after it from the chat. The message returns to your draft. File changes stay.",
        confirm: "Rewind", cancel: cancel, perform: perform)
    }
  }
}
