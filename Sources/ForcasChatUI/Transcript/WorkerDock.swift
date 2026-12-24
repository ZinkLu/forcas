import OrcaProtocol
import SwiftUI

struct WorkerDockRoster: View {
  let roster: WorkerRoster
  let state: ChatWorkerState
  let callbacks: ChatCallbacks
  var limit: CGFloat = 280
  @Environment(\.glassPalette) private var glass
  @Environment(\.showWorkerDetail) private var showDetail

  var body: some View {
    WorkerScroll(limit: limit) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(roster.rows) { row in
          WorkerDockRow(row: row, state: state, callbacks: callbacks)
        }
        ForEach(roster.elsewhere) { other in
          HStack(spacing: 8) {
            Image(systemName: "server.rack").frame(width: 16)
            Text(verbatim: other.title.map { "Elsewhere · " + $0 } ?? "Elsewhere").lineLimit(1)
              .truncationMode(.tail)
            Spacer(minLength: 0)
            Text("\(other.running) running").foregroundStyle(glass.secondary)
            if let address = WorkerParty.address(session: other.sessionId),
              let link = WorkerLink(address: address), let open = callbacks.openWorker
            {
              WorkerAction(title: "Open") { open(link) }
            } else {
              WorkerAction(title: "Open in Orca", action: callbacks.openOrca)
            }
          }.frame(height: 40).padding(.horizontal, 12)
        }
        if roster.incomplete || (roster.rows.isEmpty && roster.elsewhere.isEmpty) {
          HStack {
            Text(roster.incomplete ? "Some tasks unavailable" : "Worker status unavailable")
              .foregroundStyle(glass.secondary)
            Spacer(minLength: 0)
            WorkerAction(title: "Open in Orca", action: callbacks.openOrca)
          }.frame(height: 40).padding(.horizontal, 12)
        }
        if roster.source == .provider, callbacks.stopAllBackgroundTasks != nil {
          WorkerAction(title: "Stop all background tasks", destructive: true) { showDetail?(.stopAll) }
            .disabled(state.stoppingProvider)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
      }
    }
    .font(.chat(11)).foregroundStyle(glass.primary)
    .clipShape(.rect(cornerRadius: 12, style: .continuous)).glassBox(glass.sheetSubtle, radius: 12)
  }
}

private struct WorkerDockRow: View {
  let row: WorkerRosterRow
  let state: ChatWorkerState
  let callbacks: ChatCallbacks
  @Environment(\.glassPalette) private var glass
  @Environment(\.showWorkerDetail) private var showDetail
  @State private var hovering = false

  var body: some View {
    HStack(spacing: 8) {
      WorkerAvatar(
        agent: row.agent, callbacks: callbacks, tile: true,
        fallback: row.command ? "terminal" : "bot")
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 8) {
          if let name = row.name, name != row.title {
            Text(verbatim: name).font(.chat(12, medium: true)).layoutPriority(1)
          }
          Text(verbatim: row.title).font(.chat(12, medium: row.name == nil))
            .foregroundStyle(row.name == nil ? glass.primary : glass.secondary).help(row.title)
        }.frame(height: 16)
        if let note = row.note, !note.isEmpty {
          Text(verbatim: note).font(.chat(11))
            .foregroundStyle(row.badge == .needsYou ? glass.primary : glass.secondary)
            .frame(height: 16).help(note)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
      WorkerStatus(badge: row.badge, compact: true).frame(width: 100, alignment: .leading)
        .help(row.badge.label)
      ZStack(alignment: .trailing) {
        if row.tokens != nil {
          WorkerTokens(count: row.tokens)
        } else {
          WorkerDuration(start: row.start, end: row.end, live: !row.settled)
        }
      }.font(.chat(11)).foregroundStyle(glass.secondary)
        .frame(width: 44, alignment: .trailing)
      HStack(spacing: 4) {
        controls
        if let link = row.link, let open = callbacks.openWorker {
          WorkerAction(title: "Open") { open(link) }
        } else if row.link == nil && row.dock == nil {
          WorkerAction(title: "Details") { showDetail?(.task(row.id, state.commandGeneration)) }
        } else {
          OpenInOrca(action: callbacks.openOrca)
        }
      }.frame(width: 148, alignment: .trailing)
    }
    .lineLimit(1).truncationMode(.tail)
    .padding(.horizontal, 12).frame(height: 48)
    .background(hovering ? glass.hover : .clear)
    .overlay(alignment: .bottom) { Rectangle().fill(glass.hairline).frame(height: 0.5) }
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
  var detail: WorkerDetail? {
    didSet { reportClaimsCanvas = false }
  }
  /// Set by `WorkerReport` while a Markdown report is rendered in the shared `ChatCanvas` pool.
  var reportClaimsCanvas = false
  func callAsFunction(_ detail: WorkerDetail) { self.detail = detail }
  func close() {
    reportClaimsCanvas = false
    detail = nil
  }
}

extension EnvironmentValues {
  @Entry var showWorkerDetail: WorkerPanelPresenter?
}

struct WorkerPanel<Content: View>: View {
  let title: String
  var isCompact = false
  let close: () -> Void
  @ViewBuilder let content: () -> Content
  @Environment(\.glassPalette) private var glass

  var body: some View {
    ZStack {
      glass.scrim.contentShape(Rectangle()).onTapGesture(perform: close)
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          Text(verbatim: title).font(.chat(13, medium: true)).lineLimit(1).truncationMode(.tail).help(title)
          Spacer(minLength: 0)
          Button(action: close) {
            Image(systemName: "xmark").font(.system(size: 11, weight: .medium))
              .frame(width: 24, height: 24).glassBox(glass.hover, radius: 12)
          }.glassControl().keyboardShortcut(.cancelAction).accessibilityLabel("Close")
        }
        content()
      }.font(.chat(12)).foregroundStyle(glass.primary)
        .padding(isCompact ? 12 : 16).frame(maxWidth: isCompact ? .infinity : 480, alignment: .leading)
        .glassSurface(.panel)
        .padding(isCompact ? 8 : 16)
    }
  }
}

struct WorkerConfirmation: View {
  let message: String
  let confirm: String
  let cancel: () -> Void
  let perform: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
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
