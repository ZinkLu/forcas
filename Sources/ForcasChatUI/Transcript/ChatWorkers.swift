import OrcaProtocol
import SwiftUI

public struct ChatWorker: Identifiable, Equatable, Sendable {
  public let id: String
  public let name: String
  let tokens: Int?
  let operation: String?
  let agent: String?
  let model: String?
  let message: String?
  let startedAt: Double?

  public static func active(in items: [OrcaChatItem], roster: [SubagentRosterEntry] = []) -> [Self] {
    var latest: [String: SubagentEntry] = [:]
    var order: [String] = []
    var positions: [String: (Int, Int, Int)] = [:]
    func update(_ entry: SubagentEntry, _ position: (Int, Int, Int)) {
      if let prior = positions[entry.id], prior > position { return }
      if latest[entry.id] == nil { order.append(entry.id) }
      latest[entry.id] = entry
      positions[entry.id] = position
    }
    for row in roster { update(row.entry, (row.sequence, row.sequenceIndex ?? 0, row.revision)) }
    for item in items {
      for block in item.blocks {
        guard let card = block.card, card.name == "subagent",
          let entry = SubagentEntry(card.body)
        else { continue }
        update(entry, (item.sequence, item.sequenceIndex, item.revision))
      }
    }
    return order.compactMap { id in
      guard let entry = latest[id], entry.state == .working else { return nil }
      return Self(
        id: id, name: entry.label, tokens: entry.tokens, operation: entry.operation?.toolName,
        agent: entry.agentType, model: entry.model, message: entry.lastMessage, startedAt: entry.startedAt)
    }
  }
}

struct WorkerAvatar: View {
  let agent: String?
  let callbacks: ChatCallbacks
  var size: CGFloat = 16
  var tile = false
  var fallback = "person.crop.circle"
  @State private var image: Image?
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    Group {
      if let image {
        image.resizable().renderingMode(.template).interpolation(.high).scaledToFit()
      } else {
        Image(systemName: fallback).font(.system(size: size - 1))
      }
    }
    .frame(width: size, height: size).foregroundStyle(glass.agent)
    .padding(tile ? 4 : 0).glassBox(
      tile ? glass.sheet : .clear, radius: 7, stroke: tile ? glass.subtle : .clear
    )
    .accessibilityHidden(true)
    .task(id: agent) {
      image = nil
      guard let agent, let icon = await callbacks.workerIcon?(agent, size), !Task.isCancelled else { return }
      image = icon
    }
  }
}

struct WorkerStatus: View {
  let badge: WorkerBadge
  var compact = false
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    let color = badge.failure ? glass.error : badge.mark == .needsYou ? glass.amber : glass.secondary
    HStack(spacing: 3) {
      if badge.mark != .idle {
        ActivityDot(badge.mark)
      } else if badge.failure || badge.completed {
        Image(systemName: badge.failure ? "exclamationmark.circle" : "checkmark.circle")
      }
      Text(verbatim: badge.label).lineLimit(1)
    }
    .font(.chat(10, medium: true)).foregroundStyle(color)
    .padding(.horizontal, compact ? 0 : 6).frame(height: 18)
    .glassBox(compact ? .clear : color.opacity(0.075), radius: 9)
    .accessibilityElement(children: .combine)
  }
}

struct WorkerDuration: View {
  let start: Double?
  var end: Double?
  var live = true

  static func time(_ seconds: Double) -> String {
    let elapsed = seconds.isFinite ? Int(max(0, min(seconds, 315_576_000))) : 0
    return elapsed >= 3600
      ? String(format: "%d:%02d:%02d", elapsed / 3600, elapsed / 60 % 60, elapsed % 60)
      : String(format: "%d:%02d", elapsed / 60, elapsed % 60)
  }

  var body: some View {
    if let start, start > 0 {
      if let end {
        Text(verbatim: Self.time((end - start) / 1000))
      } else if live {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Text(verbatim: Self.time(context.date.timeIntervalSince1970 - start / 1000))
        }
      }
    }
  }
}

struct WorkerTokens: View {
  let count: Int?
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    if let count, count >= 0 {
      Text(verbatim: count > 999 ? String(format: "%.1fk tok", Double(count) / 1000) : "\(count) tok")
        .font(.chatMono(10)).foregroundStyle(Glass(scheme).secondary).lineLimit(1)
    }
  }
}

struct WorkerAction: View {
  let title: String
  var prominent = false
  var destructive = false
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let glass = Glass(scheme)
    Button(action: action) {
      Text(verbatim: title).font(.chat(11, medium: true)).lineLimit(1).fixedSize()
        .foregroundStyle(prominent ? glass.inverted : destructive ? glass.error : glass.primary)
        .padding(.horizontal, 9).frame(height: 24)
        .glassBox(prominent ? glass.accent : glass.sheet, radius: 8, stroke: glass.strong)
    }.glassControl()
  }
}

/// A bound keeps an expanded list from pushing the composer or all history out of the panel.
struct WorkerScroll<Content: View>: View {
  let limit: CGFloat
  @ViewBuilder let content: () -> Content
  @State private var height: CGFloat = 0

  var body: some View {
    ScrollView {
      content().frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) {
          $0.size.height
        } action: {
          height = $0
        }
    }
    .frame(height: height == 0 ? limit : min(limit, height))
    .scrollDisabled(height > 0 && height <= limit)
  }
}

struct LiveStrip: View {
  let turn: ChatTurnIndicator
  let callbacks: ChatCallbacks
  var maxRosterHeight: CGFloat = 204
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var expanded = false

  var body: some View {
    let glass = Glass(scheme)
    let roster = WorkerRoster(turn)
    VStack(spacing: 6) {
      HStack(spacing: 8) {
        if turn.working {
          ActivityDot(.working)
          Text(verbatim: ["Working", turn.activity].compactMap { $0 }.joined(separator: " · "))
            .font(.chat(11, medium: true)).lineLimit(1)
          WorkerDuration(start: turn.start.map { $0.timeIntervalSince1970 * 1000 }).font(.chatMono(10))
        }
        Spacer(minLength: 0)
        if roster.visible {
          WorkerDockChip(roster: roster, expanded: expanded) {
            withAnimation(reduce ? nil : disclosureSpring) { expanded.toggle() }
          }.layoutPriority(1)
        }
      }.frame(height: 28).foregroundStyle(glass.secondary)
      if expanded, roster.visible {
        WorkerDockRoster(
          roster: roster, state: turn.workerState, callbacks: callbacks, limit: maxRosterHeight
        )
        .transition(.opacity)
      }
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
