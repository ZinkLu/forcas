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

  private var expanded: Bool {
    disclosure ?? (workers.tree.runningTotal > 0 || workers.activity == .unread)
  }

  var body: some View {
    VStack(spacing: 1) {
      SidebarLeaf(
        ui: ui, row: row, selected: selected,
        disclosure: SidebarWorkerDisclosure(workers: workers, expanded: expanded) {
          withAnimation(reduce ? nil : .easeInOut(duration: 0.18)) { disclosure = !expanded }
        }
      ).id(row.id)
      if expanded {
        SidebarWorkersView(ui: ui, row: row, workers: workers, source: source)
      }
    }
  }
}

struct SidebarWorkerDisclosure: View {
  let workers: SidebarWorkers
  let expanded: Bool
  let toggle: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let tree = workers.tree
    Button(action: toggle) {
      HStack(spacing: 3) {
        Text(verbatim: String(tree.runningTotal > 0 ? tree.runningTotal : tree.finishedTotal))
          .font(CompanionType.micro.mono)
        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .medium))
      }
      .foregroundStyle(Glass(scheme).secondary).padding(.horizontal, 4).frame(minWidth: 24, minHeight: 22)
    }
    .glassControl().fixedSize()
    .accessibilityLabel(expanded ? "Collapse workers" : "Expand workers")
    .accessibilityValue(summary).help(summary)
  }

  private var summary: String {
    let tree = workers.tree
    var labels: [String] = []
    if tree.runningTotal > 0 { labels.append("\(tree.runningTotal) active") }
    if tree.finishedTotal > 0 { labels.append("\(tree.finishedTotal) finished") }
    if tree.failedTotal > 0 { labels.append("\(tree.failedTotal) failed") }
    return labels.joined(separator: " · ")
  }
}

struct SidebarWorkersView: View {
  let ui: CompanionUI
  let row: CompanionRow
  let workers: SidebarWorkers
  let source: String
  @State private var runningLimit = 5
  @State private var pages = SidebarWorkerPages()
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let tree = workers.tree
    let active = tree.running.prefix(max(runningLimit, tree.running.prefix { $0.state == .needsYou }.count))
    let finished = pages.finished(for: row)
    VStack(alignment: .leading, spacing: 1) {
      ForEach(active) { worker in workerRow(worker) }
      if active.count < tree.runningTotal {
        more("\(tree.runningTotal - active.count) more active") {
          if active.count < tree.running.count {
            runningLimit += 8
          } else {
            ui.openOrca()
          }
        }
      }
      ForEach(finished) { worker in workerRow(worker) }
      if finished.count < tree.finishedTotal {
        if pages.exhausted {
          more("Open in Orca", action: ui.openOrca)
        } else {
          more(
            pages.reading
              ? "Loading…" : pages.failed ? "Retry" : "\(tree.finishedTotal - finished.count) earlier"
          ) {
            Task { await pages.more(for: row, in: ui.store) }
          }.disabled(pages.reading)
        }
      }
    }
    .padding(.leading, 4)
    .overlay(alignment: .leading) {
      Capsule().fill(Glass(scheme).subtle).frame(width: 1).allowsHitTesting(false)
    }
    .padding(.leading, 14)
  }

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
      HStack(spacing: 7) {
        Image(systemName: "ellipsis").frame(width: 12)
        Text(verbatim: title).lineLimit(1)
      }
      .font(CompanionType.micro.regular).foregroundStyle(Glass(scheme).secondary)
      .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 23, alignment: .leading)
    }.glassControl()
  }
}

struct SidebarWorkerRow: View {
  let worker: BotChatTreeWorker
  let activity: CompanionActivity
  let open: () -> Void
  @State private var hover = false
  @Environment(\.colorScheme) private var scheme

  private var description: String {
    switch worker.state {
    case .needsYou: "Needs you"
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
    let glass = Glass(scheme)
    let icon = CommandIcons.agent(worker.agent).map(CompanionIcon.asset) ?? .symbol("person.crop.circle")
    Button(action: open) {
      HStack(spacing: 7) {
        IdentityGlyph(icon: icon, size: 12).foregroundStyle(glass.agent)
        Text(verbatim: worker.title.isEmpty ? worker.agent ?? "Worker" : worker.title)
          .font(activity == .unread ? CompanionType.caption.medium : CompanionType.caption.regular)
          .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .leading)
          .foregroundStyle(activity == .unread || hover ? glass.primary : glass.secondary)
        Group {
          if activity != .idle {
            ActivityDot(activity.mark)
          } else if worker.state == .failed {
            Image(systemName: "exclamationmark.circle").foregroundStyle(glass.error)
          } else if worker.state == .unreachable {
            Image(systemName: "questionmark.circle")
          } else if worker.state == .askingBot {
            Image(systemName: "bubble.left")
          } else if hover && !worker.neverStarted {
            Image(systemName: "arrow.up.forward")
          } else {
            Color.clear
          }
        }.font(.system(size: 10)).foregroundStyle(glass.tertiary).frame(width: 20, height: 20)
      }
      .padding(.horizontal, 8).frame(height: 25).glassBox(hover ? glass.hover : .clear, radius: 6)
    }
    .glassControl().disabled(worker.neverStarted).help(hint)
    .accessibilityValue(description).onHover { hover = $0 }
  }
}
