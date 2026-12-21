import OrcaProtocol
import SwiftUI

/// Starts stay on the activity side. Agent replies share the user's side, with the sender
/// and result visible before disclosure, including in a finished coordinator turn.
struct AgentMessageCard: View {
  let parts: [AgentMessagePart]
  let items: [BotItemNote.Entry]
  let callbacks: ChatCallbacks
  var waiting = false
  @State var expanded = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.showWorkerDetail) private var show

  var body: some View {
    if let latest = parts.last {
      VStack(alignment: .leading, spacing: 8) {
        if latest.start {
          started(latest)
        } else {
          header(latest)
        }
        if !items.isEmpty
          && (expanded || latest.start || items.count > 1 || latest.sourceLabel(items: items) == latest.label)
        {
          ForEach(items, id: \.uid) { entry in
            BotItemChip(entry: entry, open: callbacks.openOrca)
          }
        }
        if expanded || !latest.start {
          content(latest, expanded: expanded)
        } else if !latest.body.isEmpty {
          Text(preview(latest.body)).lineLimit(1).truncationMode(.tail)
        }
        if expanded {
          ForEach(parts.dropLast().reversed()) { older in
            Rectangle().fill(glass.strong).frame(height: 0.5)
            HStack(spacing: 8) {
              WorkerAvatar(agent: older.agent, callbacks: callbacks, size: 14)
              Text(verbatim: older.sourceLabel(items: items)).foregroundStyle(glass.secondary)
              Text(verbatim: older.name).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
              Spacer(minLength: 0)
              if let badge = older.badge, !older.start { WorkerStatus(badge: badge, compact: true) }
            }
            content(older, expanded: true)
          }
        }
      }
      .font(.chat(12)).foregroundStyle(glass.primary)
      .padding(.horizontal, 12).padding(.vertical, latest.start ? 8 : 12)
      .frame(maxWidth: latest.start ? .infinity : 456, alignment: .leading)
      .glassBox(
        latest.start ? glass.sheetSubtle : glass.lens, radius: 12, stroke: latest.start ? .clear : glass.focus
      )
      .padding(.leading, latest.start ? 0 : 16)
      .frame(maxWidth: .infinity, alignment: latest.start ? .leading : .trailing)
      .contextMenu {
        Button("Copy") { copy(latest) }
        if let link = latest.link, let open = callbacks.openWorker {
          Button("Open worker") { open(link) }
        }
      }
    }
  }

  private func toggle() {
    withAnimation(reduce ? nil : disclosureSpring) { expanded.toggle() }
  }

  private func started(_ part: AgentMessagePart) -> some View {
    HStack(spacing: 8) {
      Button(action: toggle) {
        HStack(spacing: 8) {
          WorkerAvatar(agent: part.agent, callbacks: callbacks, tile: true)
          Text(verbatim: part.label).foregroundStyle(glass.secondary).fixedSize()
          Text(verbatim: part.name).fontWeight(.medium).lineLimit(1).truncationMode(.tail)
          Spacer(minLength: 0)
          if let badge = part.badge { WorkerStatus(badge: badge, compact: true).fixedSize() }
          ChatChevron(expanded: expanded)
        }.frame(minHeight: 24)
      }.glassControl()
      if let link = part.link, let open = callbacks.openWorker {
        Button {
          open(link)
        } label: {
          Image(systemName: "arrow.up.forward").frame(width: 24, height: 24)
            .foregroundStyle(glass.secondary)
        }.glassControl().accessibilityLabel("Open worker").help("Open worker")
      }
    }
  }

  private func tag(_ part: AgentMessagePart) -> some View {
    let source = part.sourceLabel(items: items)
    let count = parts.filter { !$0.start }.count
    return Text(verbatim: count > 1 ? "\(source) · \(count) messages" : source)
      .font(.chat(10)).foregroundStyle(glass.secondary).lineLimit(1).truncationMode(.tail)
  }

  private func header(_ part: AgentMessagePart) -> some View {
    Button(action: toggle) {
      HStack(spacing: 8) {
        WorkerAvatar(agent: part.agent, callbacks: callbacks, tile: true)
        Text(verbatim: part.name).font(.chat(12, medium: true)).lineLimit(1).truncationMode(.tail)
          .layoutPriority(1)
        ViewThatFits(in: .horizontal) {
          if let agent = part.agent, agent.lowercased() != part.name.lowercased() {
            HStack(spacing: 8) {
              Text(verbatim: "· \(agent.capitalized)").lineLimit(1).truncationMode(.tail).font(.chat(11))
                .foregroundStyle(
                  glass.secondary)
              tag(part)
            }.fixedSize()
          }
          tag(part).fixedSize()
          Color.clear.frame(width: 0, height: 0)
        }
        Spacer(minLength: 0)
        if waiting {
          WorkerStatus(badge: WorkerBadge(label: "Queued")).fixedSize()
        } else if let badge = part.badge {
          WorkerStatus(badge: badge).fixedSize()
        }
        ChatChevron(expanded: expanded)
      }
    }.glassControl()
  }

  @ViewBuilder
  private func content(_ part: AgentMessagePart, expanded: Bool) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if let subject = part.subject, !subject.isEmpty {
        Text(verbatim: subject).font(.chat(12, medium: true))
          .lineLimit(expanded ? nil : 1).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
      }
      if !part.body.isEmpty {
        if expanded {
          ChatMarkdownView(text: part.body, assistant: false, streaming: false, callbacks: callbacks)
        } else {
          Text(preview(part.body)).foregroundStyle(glass.secondary)
            .lineLimit(1).truncationMode(.tail).fixedSize(horizontal: false, vertical: true).textSelection(
              .enabled)
        }
      }
    }
    if expanded, let payload = part.payload, !payload.isEmpty {
      Text(verbatim: payload).font(.chatMono(11)).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true).padding(8)
        .frame(maxWidth: .infinity, alignment: .leading).glassBox(glass.code, radius: 8)
    }
    if part.shortened {
      OpenInOrca(action: callbacks.openOrca)
    }
    if expanded || part.report != nil || part.reportName != nil {
      HStack(spacing: 8) {
        if part.report != nil || part.reportName != nil {
          Button {
            if let id = part.report, callbacks.workerResult != nil, let show {
              show(.report(id))
            } else {
              callbacks.openOrca()
            }
          } label: {
            Label(part.reportName ?? "View result", systemImage: "doc.text")
              .font(part.reportName == nil ? .chat(11) : .chatMono(11)).lineLimit(1).truncationMode(.middle)
              .frame(height: 24)
          }.glassControl()
        }
        if expanded {
          Spacer(minLength: 0)
          if !part.start, let link = part.link, let open = callbacks.openWorker {
            WorkerAction(title: "Open") { open(link) }
          }
          WorkerAction(title: "Copy") { copy(part) }
        }
      }.font(.chat(11, medium: true)).foregroundStyle(glass.secondary)
    }
  }

  /// Previews format emphasis and code only. Live URLs, images and directives belong to the expanded view.
  private func preview(_ text: String) -> AttributedString {
    let source = String(text.prefix(800))
    var rendered =
      (try? AttributedString(
        markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(source)
    rendered.link = nil
    return rendered
  }

  private func copy(_ part: AgentMessagePart) {
    callbacks.copy(
      [part.subject, part.body, part.payload].compactMap { $0 }.filter { !$0.isEmpty }
        .joined(separator: "\n\n"))
  }
}

struct BotItemChip: View {
  let entry: BotItemNote.Entry
  let open: () -> Void
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Button(action: open) {
      HStack(spacing: 4) {
        Text(verbatim: "#\(entry.number)").font(.chat(10)).foregroundStyle(glass.secondary)
        Text(verbatim: entry.title).font(.chat(11, medium: true)).lineLimit(1).truncationMode(.tail)
        Image(systemName: "arrow.up.forward").font(.system(size: 9)).foregroundStyle(glass.tertiary)
      }
      .padding(.horizontal, 8).frame(height: 24).glassBox(glass.hover, radius: 8, stroke: glass.subtle)
    }.glassControl().help("Open in Orca")
  }
}
