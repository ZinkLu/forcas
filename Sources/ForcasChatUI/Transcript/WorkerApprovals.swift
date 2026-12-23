import Foundation
import OrcaProtocol
import SwiftUI

extension WorkerApprovalDecision {
  var title: String {
    switch self {
    case .allow: "Allow"
    case .allowForSession: "Allow for Session"
    case .deny: "Deny"
    }
  }

  var result: String {
    switch self {
    case .allow: "Allowed"
    case .allowForSession: "Allowed for Session"
    case .deny: "Denied"
    }
  }
}

extension WorkerApprovalEntry {
  var receiptText: String {
    if approval.state == .expired { return "Expired" }
    guard let outcome = approval.outcome else { return "Closed" }
    if outcome.by == .workerEnded { return "Worker ended" }
    if outcome.by == .terminalOnly { return "Waiting in terminal" }
    let decision: WorkerApprovalDecision? =
      outcome.forSession && outcome.decision == .allow ? .allowForSession : outcome.decision
    let label = decision?.result ?? "Closed"
    switch outcome.by {
    case .coordinator: return "\(label) by coordinator"
    case .workerChat: return "\(label) in chat"
    case .workerTerminal: return "\(label) in terminal"
    case .auto: return "\(label) automatically"
    default: return label
    }
  }

  var orderTime: Double {
    let when = askedAt ?? at
    let parsed =
      (try? Date(when, strategy: .iso8601.time(includingFractionalSeconds: true)))
      ?? (try? Date(when, strategy: .iso8601))
    return parsed.map { $0.timeIntervalSince1970 * 1000 } ?? .greatestFiniteMagnitude
  }
}

enum WorkerApprovalTimeline {
  /// Insert at the time the worker asked. Keep journal IDs, revisions and relative order intact.
  static func applying(_ receipts: [WorkerApprovalEntry], to rows: [ChatRow]) -> [ChatRow] {
    guard !receipts.isEmpty else { return rows }
    var result: [ChatRow] = []
    var pending = receipts.map { entry in
      let id = entry.id
      var row = ChatRow(
        item: .init(
          itemId: "\u{1f}receipt:\(id.dispatchId):\(id.approvalId)", sequence: 0, observedAt: entry.orderTime,
          kind: .systemNote(text: entry.receiptText)))
      row.workerReceipt = entry
      return row
    }.sorted { $0.item.observedAt > $1.item.observedAt }
    for row in rows {
      while let next = pending.last, next.item.observedAt <= row.item.observedAt {
        result.append(pending.removeLast())
      }
      result.append(row)
    }
    result.append(contentsOf: pending.reversed())
    return result
  }
}

struct ApprovalSelection {
  var selected: WorkerApprovalEntry.ID?

  func current(in entries: [WorkerApprovalEntry]) -> WorkerApprovalEntry.ID? {
    if let selected, entries.contains(where: { $0.id == selected }) { return selected }
    return entries.first?.id
  }
}

struct WorkerApprovalStack: View {
  let state: ChatWorkerState
  let callbacks: ChatCallbacks
  var limit: CGFloat = 196
  @State private var selection = ApprovalSelection()
  @Environment(\.chatReveal) private var reveal
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let entries = state.pinned
    let current = selection.current(in: entries)
    ScrollViewReader { proxy in
      WorkerScroll(limit: limit) {
        VStack(spacing: 4) {
          ForEach(entries) { entry in
            if entry.id == current {
              WorkerApprovalCard(entry: entry, state: state, callbacks: callbacks)
                .id(entry.id)
            } else {
              Button {
                selection.selected = entry.id
              } label: {
                ApprovalHeading(entry: entry, callbacks: callbacks, queued: true)
                  .padding(.horizontal, 12).frame(height: 40)
                  .glassBox(glass.sheetSubtle, radius: 12, stroke: glass.subtle)
              }.glassControl().id(entry.id)
            }
          }
        }
      }.onChange(of: reveal) { _, request in
        guard case .approval(let id) = request?.destination, entries.contains(where: { $0.id == id }) else {
          return
        }
        selection.selected = id
        proxy.scrollTo(id, anchor: .top)
      }.onChange(of: current) { _, id in
        if let id { proxy.scrollTo(id, anchor: .top) }
      }
    }
  }
}

private struct ApprovalHeading: View {
  let entry: WorkerApprovalEntry
  let callbacks: ChatCallbacks
  var queued = false
  var status: String?
  var submitting = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let worker = entry.worker
    let summary = entry.approval.summary
    let identity = [worker.label, worker.agentKind?.capitalized, entry.approval.fromHelper ? "Helper" : nil]
      .compactMap { $0 }.joined(separator: " · ")
    let task =
      queued
      ? [summary.title, summary.detail].compactMap { $0 }.joined(separator: " · ")
      : worker.taskTitle ?? summary.title
    HStack(spacing: 8) {
      WorkerAvatar(agent: worker.agentKind, callbacks: callbacks)
      Text(verbatim: identity).font(.chat(12, medium: true)).help(identity).layoutPriority(1)
      if let host = worker.hostLabel {
        Text(verbatim: host).font(.chatMono(11)).foregroundStyle(glass.secondary).help(host)
      }
      Text(verbatim: task).foregroundStyle(glass.secondary).help(task)
      Spacer(minLength: 0)
      if DecisionAppearance(submitting: submitting).showsStatus {
        if let status {
          Text(verbatim: status).foregroundStyle(glass.secondary).fixedSize()
        } else {
          WorkerStatus(
            badge: queued ? WorkerBadge(label: "1 queued", mark: .needsYou) : .needsYou, compact: true
          ).fixedSize()
        }
      }
      ChatChevron(expanded: !queued)
    }.lineLimit(1).truncationMode(.tail).font(.chat(11)).foregroundStyle(glass.primary).frame(height: 24)
  }
}

struct WorkerApprovalCard: View {
  let entry: WorkerApprovalEntry
  let state: ChatWorkerState
  let callbacks: ChatCallbacks
  @State private var expired = false
  @Environment(\.glassPalette) private var glass

  private var approval: WorkerApproval { entry.approval }
  private var submitting: Bool { state.submitting.contains(entry.id) }
  private var active: Bool {
    !expired && (approval.expiresAt == nil || approval.expiration.map { $0 > Date() } == true)
  }

  var body: some View {
    let summary = approval.summary
    let confirmed = state.confirmed[entry.id]?.result
    VStack(alignment: .leading, spacing: 8) {
      ApprovalHeading(
        entry: entry, callbacks: callbacks,
        status: confirmed ?? (active ? nil : "Expired"), submitting: submitting)
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Image(systemName: "shield").frame(width: 16)
          if let tool = summary.tool { Text(verbatim: tool).fontWeight(.medium) }
          Text(verbatim: summary.detail ?? summary.title)
            .font(summary.detail == nil ? .chat(12) : .chatMono(11))
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }.frame(minHeight: 16)
        if let description = summary.reason ?? (summary.detail == nil ? nil : summary.title) {
          Text(verbatim: description).foregroundStyle(glass.secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).frame(minHeight: 16)
        }
      }
      if state.failed.contains(entry.id) {
        Text("Answer unconfirmed").foregroundStyle(glass.error)
      }
      if confirmed == nil { actions }
    }
    .font(.chat(12)).foregroundStyle(glass.primary)
    .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .decisionSurface(glass, submitting: submitting)
    .task(id: approval.expiresAt) {
      expired = false
      guard let date = approval.expiration else { return }
      let delay = date.timeIntervalSinceNow
      if delay > 0 {
        do { try await Task.sleep(for: .seconds(min(delay, 31_557_600))) } catch { return }
      }
      expired = date <= Date()
    }
  }

  @ViewBuilder
  private var actions: some View {
    if let answer = callbacks.answerWorker, active, !approval.decisions.isEmpty {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          decisions(answer)
          scope
        }.fixedSize()
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 8) { decisions(answer) }
          scope
        }
      }.disabled(state.submitting.contains(entry.id))
    } else if let open = callbacks.openWorker, let link = WorkerLink(dispatch: entry.id.dispatchId),
      approval.outcome?.by == .terminalOnly
    {
      WorkerAction(title: "Open terminal") { open(link) }
    } else {
      OpenInOrca(size: .regular, action: callbacks.openOrca)
    }
  }

  @ViewBuilder private var scope: some View {
    if approval.decisions.contains(.allowForSession) {
      Text(verbatim: "Session access is limited to \(entry.worker.label).")
        .font(.chat(11)).foregroundStyle(glass.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder
  private func decisions(_ answer: @escaping (WorkerApprovalEntry, WorkerApprovalDecision) async -> Void)
    -> some View
  {
    ForEach(approval.decisions, id: \.rawValue) { decision in
      WorkerAction(title: decision.title, prominent: decision == .allow, size: .regular) {
        Task { await answer(entry, decision) }
      }.accessibilityLabel("\(decision.title), \(entry.worker.label)")
    }
  }
}

struct WorkerApprovalReceipt: View {
  let entry: WorkerApprovalEntry
  let callbacks: ChatCallbacks
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      WorkerAvatar(agent: entry.worker.agentKind, callbacks: callbacks, size: 16)
      Text(verbatim: entry.worker.label).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
      Text(verbatim: entry.approval.summary.tool ?? entry.approval.summary.title)
        .foregroundStyle(glass.secondary).lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 0)
      Text(verbatim: entry.receiptText).foregroundStyle(glass.secondary).layoutPriority(1)
    }.font(.chat(11)).foregroundStyle(glass.primary)
      .padding(.horizontal, 12).frame(height: 32)
      .glassBox(glass.card, radius: 8, stroke: glass.subtle)
      .help(entry.approval.outcome?.reason ?? entry.approval.summary.title)
  }
}

/// One line for the Workers that wait. Their approvals need more room than a small panel has.
struct CompactApprovals: View {
  let state: ChatWorkerState
  let open: () -> Void
  @Environment(\.glassPalette) private var glass

  /// `Mira and Atlas · 2 approvals`
  static func title(_ entries: [WorkerApprovalEntry]) -> String {
    var names: [String] = []
    for entry in entries where !names.contains(entry.worker.label) { names.append(entry.worker.label) }
    let who: String
    switch names.count {
    case 0, 1: who = names.first ?? "Worker"
    case 2: who = names.joined(separator: " and ")
    default: who = "\(names[0]) and \(names.count - 1) others"
    }
    return "\(who) · \(entries.count) approval" + (entries.count == 1 ? "" : "s")
  }

  var body: some View {
    HStack(spacing: 8) {
      ActivityDot(.needsYou)
      Text(verbatim: Self.title(state.pinned)).font(.chat(12, medium: true)).foregroundStyle(glass.primary)
        .lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 0)
      Button("Open Full Window", action: open).buttonStyle(ChatActionStyle(.compact)).fixedSize()
    }.padding(.horizontal, 8).frame(height: 44).glassBox(glass.groupInset)
  }
}
