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

struct WorkerApprovalStack: View {
  let state: ChatWorkerState
  let callbacks: ChatCallbacks
  var limit: CGFloat = 196

  var body: some View {
    WorkerScroll(limit: limit) {
      VStack(spacing: 8) {
        ForEach(state.pinned) { entry in
          WorkerApprovalCard(entry: entry, state: state, callbacks: callbacks)
        }
      }
    }
  }
}

struct WorkerApprovalCard: View {
  let entry: WorkerApprovalEntry
  let state: ChatWorkerState
  let callbacks: ChatCallbacks
  @State private var expired = false
  @Environment(\.glassPalette) private var glass

  private var approval: WorkerApproval { entry.approval }
  private var active: Bool {
    !expired && (approval.expiresAt == nil || approval.expiration.map { $0 > Date() } == true)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 6) {
        WorkerAvatar(agent: entry.worker.agentKind, callbacks: callbacks, size: 14)
        Text(verbatim: entry.worker.label).font(.chat(12, medium: true)).lineLimit(1).truncationMode(.tail)
        if approval.fromHelper { Text("Helper").foregroundStyle(glass.secondary) }
        if let host = entry.worker.hostLabel {
          Text(verbatim: host).foregroundStyle(glass.secondary).lineLimit(1).truncationMode(.tail)
        }
        Spacer(minLength: 0)
        if let confirmed = state.confirmed[entry.id] {
          Text(verbatim: confirmed.result).foregroundStyle(glass.secondary)
        } else if state.submitting.contains(entry.id) {
          Text("Submitting…").foregroundStyle(glass.secondary)
        } else if !active {
          Text("Expired").foregroundStyle(glass.secondary)
        } else {
          WorkerStatus(badge: .needsYou, compact: true)
        }
      }
      Text(verbatim: approval.summary.title).font(.chat(12, medium: true)).lineLimit(2)
        .textSelection(.enabled).help(approval.summary.title)
      if approval.summary.detail != nil || approval.summary.reason != nil {
        WorkerScroll(limit: 54) {
          VStack(alignment: .leading, spacing: 4) {
            if let detail = approval.summary.detail {
              Text(verbatim: detail).font(.chatMono(11))
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            if let reason = approval.summary.reason {
              Text(verbatim: reason).foregroundStyle(glass.secondary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
          }
        }
      }
      if state.failed.contains(entry.id) {
        Text("Answer unconfirmed").foregroundStyle(glass.error)
      }
      if state.confirmed[entry.id] == nil { actions }
    }
    .font(.chat(11)).foregroundStyle(glass.primary)
    .padding(11).frame(maxWidth: .infinity, alignment: .leading)
    .glassBox(glass.needsYouSoft, radius: 12, stroke: glass.needsYouBorder, width: 1)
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
        HStack(spacing: 6) { decisions(answer) }.fixedSize()
        VStack(alignment: .leading, spacing: 5) { decisions(answer) }
      }.disabled(state.submitting.contains(entry.id))
    } else if let open = callbacks.openWorker, let link = WorkerLink(dispatch: entry.id.dispatchId),
      approval.outcome?.by == .terminalOnly
    {
      WorkerAction(title: "Open terminal") { open(link) }
    } else {
      WorkerAction(title: "Open in Orca", action: callbacks.openOrca)
    }
  }

  @ViewBuilder
  private func decisions(_ answer: @escaping (WorkerApprovalEntry, WorkerApprovalDecision) async -> Void)
    -> some View
  {
    ForEach(approval.decisions, id: \.rawValue) { decision in
      WorkerAction(title: decision.title, prominent: decision == .allow, destructive: decision == .deny) {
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
    HStack(spacing: 7) {
      WorkerAvatar(agent: entry.worker.agentKind, callbacks: callbacks, size: 14)
      Text(verbatim: entry.worker.label).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
      Text(verbatim: entry.approval.summary.tool ?? entry.approval.summary.title)
        .foregroundStyle(glass.secondary).lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 0)
      Text(verbatim: entry.receiptText).foregroundStyle(glass.secondary).layoutPriority(1)
    }.font(.chat(11)).foregroundStyle(glass.primary)
      .padding(.horizontal, 10).padding(.vertical, 7)
      .glassBox(glass.card, radius: 8, stroke: glass.subtle)
      .help(entry.approval.outcome?.reason ?? entry.approval.summary.title)
  }
}
