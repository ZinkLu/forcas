import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

/// Keep the scroll target on the 28 pt chat row even when it has many worker children.
struct SidebarWorkerParent: View {
  let ui: CompanionUI
  let row: CompanionRow
  let workers: SidebarWorkers
  let source: String
  let selected: Bool
  @State private var disclosure: Bool?
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var expanded: Bool { disclosure ?? (selected && !workers.tree.isEmpty) }

  var body: some View {
    VStack(spacing: 0) {
      SidebarLeaf(ui: ui, row: row, selected: selected).id(row.id).padding(.bottom, 4)
      SidebarWorkerDisclosure(tree: workers.tree, expanded: expanded) {
        withAnimation(reduce ? nil : .easeInOut(duration: 0.18)) { disclosure = !expanded }
      }
      if expanded {
        SidebarWorkersView(ui: ui, row: row, workers: workers, source: source)
      }
    }.onChange(of: selected) { disclosure = nil }
  }
}

struct SidebarWorkerDisclosure: View {
  let tree: BotChatWorkers
  let expanded: Bool
  let toggle: () -> Void
  @Environment(\.glassPalette) private var glass

  static func summary(_ tree: BotChatWorkers) -> String {
    let done = tree.finishedTotal - tree.failedTotal
    return [(tree.runningTotal, "running"), (done, "done"), (tree.failedTotal, "failed")]
      .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " · ")
  }

  var body: some View {
    Button(action: toggle) {
      HStack(spacing: 4) {
        Glyph(expanded ? "chevron-down" : "chevron-right", size: 12)
        Text(verbatim: Self.summary(tree)).font(.chat(10)).lineLimit(1).truncationMode(.tail)
      }.padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading).frame(height: 24)
        .foregroundStyle(glass.secondary).highlightOnHover()
    }.glassControl().accessibilityLabel(expanded ? "Collapse workers" : "Expand workers")
      .accessibilityValue(Self.summary(tree))
  }
}

struct SidebarWorkersView: View {
  let ui: CompanionUI
  let row: CompanionRow
  let workers: SidebarWorkers
  let source: String
  @State private var all = false
  @State private var pages = SidebarWorkerPages()
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let tree = workers.tree
    let active = tree.running.prefix(all ? tree.running.count : 5)
    let history = pages.finished(for: row)
    let finished = history.prefix(all ? history.count : 2)
    let total = tree.finishedTotal + min(Int.max - tree.finishedTotal, tree.runningTotal)
    VStack(spacing: 0) {
      ForEach(active) { worker in workerRow(worker) }
      ForEach(finished) { worker in workerRow(worker) }
      if !all, active.count + finished.count < total {
        more("Show all \(total) workers") {
          all = true
          if history.count < tree.finishedTotal { load() }
        }
      } else if history.count < tree.finishedTotal && !pages.exhausted {
        more(pages.reading ? "Loading…" : pages.failed ? "Retry" : "Earlier workers", action: load)
          .disabled(pages.reading)
      } else if active.count < tree.runningTotal || pages.exhausted {
        more("Open in Orca", action: ui.openOrca)
      }
    }
  }

  private func load() { Task { await pages.more(for: row, in: ui.store) } }

  private func workerRow(_ worker: BotChatTreeWorker) -> some View {
    SidebarWorkerRow(worker: worker, activity: workers.activity(of: worker)) {
      guard let link = worker.link else {
        ui.openOrca()
        return
      }
      ui.openWorker(link, source: source)
    }
  }

  private func more(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 4) {
        Text(verbatim: title).font(.chat(11)).lineLimit(1).truncationMode(.tail)
        Glyph("chevron-right")
      }.foregroundStyle(glass.secondary).padding(.leading, 28).frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 28).highlightOnHover()
    }.glassControl()
  }
}

struct SidebarWorkerRow: View {
  let worker: BotChatTreeWorker
  let activity: CompanionActivity
  let open: () -> Void
  @State private var hover = false
  @FocusState private var focused: Bool

  static func showsOpen(hover: Bool, focused: Bool) -> Bool { hover || focused }
  @Environment(\.glassPalette) private var glass

  private var description: String {
    switch worker.state {
    case .needsYou: "Needs You"
    case .askingBot: "Waiting on bot"
    case .unreachable: "Status unavailable"
    case .done: "Completed"
    case .failed: worker.neverStarted ? "Couldn’t start" : "Failed"
    case .running: worker.idle ? "Idle" : worker.waitsOnBackground ? "Waiting on background tasks" : "Working"
    }
  }

  private var hint: String {
    var lines = [worker.title, description]
    if let branch = worker.branch { lines.append(branch) }
    if case .person(_, let name) = worker.whose, !name.isEmpty { lines.append(name) }
    if let summary = worker.summary { lines.append(summary) }
    if worker.link == nil && !worker.neverStarted { lines.append("Open in Orca") }
    return lines.joined(separator: "\n")
  }

  var body: some View {
    let showOpen = Self.showsOpen(hover: hover, focused: focused)
    Button(action: open) {
      HStack(alignment: .top, spacing: 8) {
        Group {
          if worker.state == .failed || (worker.state == .done && activity != .unread) {
            Image(systemName: worker.state == .failed ? "exclamationmark.circle" : "checkmark.circle")
              .font(.system(size: 11)).foregroundStyle(
                worker.state == .failed ? glass.error : glass.secondary)
          } else {
            ActivityDot(activity.mark)
          }
        }.frame(width: 12, height: 16)
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 4) {
            Text(verbatim: worker.title.isEmpty ? worker.agent ?? "Worker" : worker.title)
              .font(.chat(11, medium: activity.emphasized)).foregroundStyle(glass.primary)
              .frame(maxWidth: .infinity, alignment: .leading)
            if showOpen {
              Text("Open").font(.chat(10, medium: true)).padding(.horizontal, 6).frame(height: 18)
                .glassBox(glass.raised, radius: 9)
            } else {
              WorkerDuration(
                start: worker.startedAt, end: worker.settledAt,
                live: worker.state != .done && worker.state != .failed, style: .units
              )
              .font(.chat(10)).foregroundStyle(glass.tertiary).fixedSize()
            }
          }.frame(height: 16)
          Text(verbatim: worker.summary ?? description).font(.chat(10))
            .foregroundStyle(activity == .needsYou ? glass.amber : glass.secondary).frame(height: 16)
        }
      }.lineLimit(1).truncationMode(.tail)
        .padding(.horizontal, 8).frame(height: 40)
        .glassBox(showOpen ? glass.hover : .clear).contentShape(Rectangle())
    }.glassControl().focused($focused).help(hint)
      .accessibilityValue(description).onHover { hover = $0 }
  }
}
