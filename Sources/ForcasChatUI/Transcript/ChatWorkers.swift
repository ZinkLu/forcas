import OrcaProtocol
import SwiftUI

public struct ChatWorker: Identifiable, Equatable, Sendable {
  public let id: String
  public let name: String
  let tokens: Int?
  let operation: String?

  public static func active(in items: [OrcaChatItem]) -> [Self] {
    var seen: Set<String> = []
    var active: [Self] = []
    for item in items.reversed() {
      for block in item.blocks.reversed() {
        guard let card = block.card, card.name == "subagent",
          let id = card.body["id"]?.stringValue, !id.isEmpty,
          seen.insert(id).inserted, card.state == "working", let name = card.title
        else { continue }
        active.append(
          Self(
            id: id, name: name, tokens: card.body["tokens"]?.intValue,
            operation: card.body["operation"]?["toolName"]?.stringValue ?? card.body["agentType"]?.stringValue
          ))
      }
    }
    return active.reversed()
  }
}

/// Small outlined bot matching the transcript dock, independent of the host's asset bundle.
private struct WorkerGlyph: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    path.addRoundedRect(
      in: CGRect(x: 2, y: 4, width: 8, height: 6), cornerSize: CGSize(width: 1.6, height: 1.6))
    for x in [4.5, 7.5] {
      path.move(to: CGPoint(x: x, y: 6.5))
      path.addLine(to: CGPoint(x: x, y: 7.8))
    }
    for x in [0.6, 11.4] {
      path.move(to: CGPoint(x: x, y: 6))
      path.addLine(to: CGPoint(x: x, y: 8))
    }
    path.move(to: CGPoint(x: 4.5, y: 2))
    path.addLine(to: CGPoint(x: 6, y: 2))
    path.addLine(to: CGPoint(x: 6, y: 4))
    return path
  }
}

struct LiveStrip: View {
  let turn: ChatTurnIndicator
  let callbacks: ChatCallbacks
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var expanded = false
  @State private var stopping = Set<String>()

  var body: some View {
    let glass = Glass(scheme)
    VStack(spacing: 4) {
      HStack(spacing: 8) {
        ActivityDot(.working)
        TimelineView(.periodic(from: .now, by: 1)) { context in
          let seconds = turn.start.map { min(86_400, max(0, context.date.timeIntervalSince($0))) }
          let time = seconds.map { "Working for \(Int($0))s" } ?? "Working"
          Text(verbatim: [time, turn.activity].compactMap { $0 }.joined(separator: " · "))
            .font(.chat(11)).lineLimit(1).foregroundStyle(glass.secondary)
        }
        Spacer(minLength: 0)
        if let workers = turn.workers {
          Button {
            if turn.roster.isEmpty {
              callbacks.openOrca()
            } else {
              withAnimation(reduce ? nil : disclosureSpring) { expanded.toggle() }
            }
          } label: {
            HStack(spacing: 8) {
              WorkerGlyph().stroke(style: .init(lineWidth: 1, lineCap: .round, lineJoin: .round))
                .frame(width: 12, height: 12)
              Text(verbatim: workers).lineLimit(1).truncationMode(.middle)
              tokens(turn.tokens)
            }.font(.chat(10, medium: true)).foregroundStyle(glass.primary)
              .padding(.horizontal, 8).frame(height: 26).glassBox(
                glass.sheetSubtle, radius: 13, stroke: glass.subtle)
          }.glassControl()
        }
      }.frame(height: 26)
      if expanded, !turn.roster.isEmpty {
        VStack(spacing: 0) {
          ForEach(turn.roster) { worker in
            HStack(spacing: 8) {
              ActivityDot(.working)
              Text(worker.name).lineLimit(1)
              if let operation = worker.operation {
                Text(operation).lineLimit(1).foregroundStyle(glass.secondary)
              }
              Spacer(minLength: 0)
              tokens(worker.tokens)
              if let stop = callbacks.stopWorker {
                Button("Stop") {
                  let id = worker.id
                  guard stopping.insert(id).inserted else { return }
                  Task {
                    await stop(id)
                    stopping.remove(id)
                  }
                }.glassControl().disabled(stopping.contains(worker.id))
              } else {
                Button("Stop in Orca ↗", action: callbacks.openOrca).glassControl()
              }
              Button("Open") {
                if let open = callbacks.openWorker { open(worker.id) } else { callbacks.openOrca() }
              }.glassControl()
            }.padding(.horizontal, 12).frame(height: 30)
          }
        }.font(.chat(11)).foregroundStyle(glass.primary)
          .glassBox(glass.sheetSubtle, stroke: glass.subtle).transition(.opacity)
      }
    }
  }

  @ViewBuilder
  private func tokens(_ count: Int?) -> some View {
    if let count, count >= 0 {
      Text(verbatim: count > 999 ? String(format: "%.1fk tok", Double(count) / 1000) : "\(count) tok")
        .font(.chatMono(10)).foregroundStyle(Glass(scheme).tertiary)
    }
  }
}

struct AgentMail: View {
  let messages: [OrcaChatItem]
  @State private var expanded = false
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let glass = Glass(scheme)
    let sender = messages.last?.detail.sender ?? "Agent mail"
    VStack(alignment: .leading, spacing: 8) {
      Button {
        withAnimation(reduce ? nil : disclosureSpring) { expanded.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "envelope").font(.system(size: 12))
          if messages.count > 1 { Text("\(messages.count) messages").fontWeight(.medium) }
          Text(sender).lineLimit(1)
          if case .userMessage(let text) = messages.last?.kind, !expanded {
            Text(verbatim: text).lineLimit(1).foregroundStyle(glass.secondary)
          }
          Spacer(minLength: 0)
          ChatChevron(expanded: expanded)
        }.frame(height: 18)
      }.glassControl()
      if expanded {
        ForEach(messages) { message in
          if case .userMessage(let body) = message.kind {
            VStack(alignment: .leading, spacing: 4) {
              if messages.count > 1 { Text(message.detail.sender ?? "Agent").fontWeight(.medium) }
              Text(verbatim: body).foregroundStyle(glass.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }.padding(.leading, 20)
          }
        }
      }
    }.font(.chat(11)).foregroundStyle(glass.primary)
      .padding(.horizontal, 12).padding(.vertical, 8)
      .glassBox(glass.sheetSubtle, radius: 12, stroke: glass.subtle)
  }
}
