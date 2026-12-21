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
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Group {
      if let image {
        image.resizable().renderingMode(.template).interpolation(.high).scaledToFit()
      } else {
        Image(systemName: fallback).font(.system(size: size - 1))
      }
    }
    .frame(width: size, height: size).foregroundStyle(glass.agent)
    .padding(tile ? 4 : 0).glassBox(
      tile ? glass.sheet : .clear, radius: 8, stroke: tile ? glass.subtle : .clear
    )
    .accessibilityHidden(true)
    .task(id: agent) {
      image = nil
      guard let agent, let icon = await callbacks.workerIcon?(agent, size), !Task.isCancelled else { return }
      image = icon
    }
  }
}

extension WorkerBadge {
  func foreground(in glass: Glass) -> Color {
    failure ? glass.error : mark == .needsYou ? glass.primary : glass.secondary
  }

  func fill(in glass: Glass, compact: Bool = false) -> Color {
    compact || mark == .needsYou ? .clear : failure ? glass.errorSoft : glass.groupInset
  }
}

struct WorkerStatus: View {
  let badge: WorkerBadge
  var compact = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let attention = badge.mark == .needsYou
    HStack(spacing: 4) {
      if compact || badge.mark != .idle { ActivityDot(badge.mark) }
      Text(verbatim: badge.label).lineLimit(1).truncationMode(.tail)
    }
    .font(.chat(compact || attention ? 11 : 10, medium: attention || !compact)).foregroundStyle(
      compact && !attention ? glass.secondary : badge.foreground(in: glass)
    )
    .padding(.horizontal, compact || attention ? 0 : 8).frame(height: compact ? 16 : 20)
    .glassBox(badge.fill(in: glass, compact: compact), radius: 10)
    .accessibilityElement(children: .combine)
  }
}

public struct WorkerDuration: View {
  public enum Style: Sendable { case clock, units }
  private let style: Style
  public init(start: Double?, end: Double? = nil, live: Bool = true, style: Style = .clock) {
    self.style = style
    self.start = start
    self.end = end
    self.live = live
  }
  let start: Double?
  var end: Double?
  var live = true

  func time(_ seconds: Double) -> String {
    let elapsed = seconds.isFinite ? Int(max(0, min(seconds, 315_576_000))) : 0
    if style == .units {
      if elapsed >= 3600 { return "\(elapsed / 3600)h \(elapsed / 60 % 60)m" }
      if elapsed >= 60 { return String(format: "%dm %02ds", elapsed / 60, elapsed % 60) }
      return "\(elapsed)s"
    }
    return elapsed >= 3600
      ? String(format: "%d:%02d:%02d", elapsed / 3600, elapsed / 60 % 60, elapsed % 60)
      : String(format: "%d:%02d", elapsed / 60, elapsed % 60)
  }

  public var body: some View {
    if let start, start > 0 {
      if let end {
        Text(verbatim: time((end - start) / 1000))
      } else if live {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          Text(verbatim: time(context.date.timeIntervalSince1970 - start / 1000))
        }
      }
    }
  }
}

struct WorkerTokens: View {
  let count: Int?
  @Environment(\.glassPalette) private var glass
  var body: some View {
    if let count, count >= 0 {
      Text(verbatim: count > 999 ? String(format: "%.1fk tok", Double(count) / 1000) : "\(count) tok")
        .font(.chat(10)).foregroundStyle(glass.secondary).lineLimit(1).truncationMode(.tail)
    }
  }
}

struct WorkerAction: View {
  let title: String
  var prominent = false
  var destructive = false
  var size: ChatActionStyle.Size = .compact
  let action: () -> Void
  var body: some View {
    Button(action: action) { Text(verbatim: title) }
      .buttonStyle(ChatActionStyle(size, prominent: prominent, destructive: destructive)).fixedSize()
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
    .scrollIndicators(.never, axes: [.vertical, .horizontal])
    .scrollBounceBehavior(.basedOnSize)
  }
}

struct LiveStrip: View {
  let turn: ChatTurnIndicator
  @Environment(\.glassPalette) private var glass

  var body: some View {
    if turn.working {
      HStack(spacing: 4) {
        ActivityDot(.working)
        Text(verbatim: ["Working", turn.activity].compactMap { $0 }.joined(separator: " · "))
          .font(.chat(12, medium: true)).lineLimit(1).truncationMode(.tail)
        WorkerDuration(start: turn.start.map { $0.timeIntervalSince1970 * 1000 })
          .font(.chat(11)).padding(.leading, 16)
        WorkerTokens(count: turn.tokens)
        Spacer(minLength: 0)
      }.frame(height: 28).foregroundStyle(glass.secondary)
    }
  }
}

struct ProviderTasks: View {
  let roster: WorkerRoster
  let state: ChatWorkerState
  let callbacks: ChatCallbacks
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  @State private var expanded = false

  var body: some View {
    VStack(spacing: 0) {
      Button {
        withAnimation(reduce ? nil : disclosureSpring) { expanded.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "square.stack.3d.up").frame(width: 16)
          Text(verbatim: roster.label).lineLimit(1).truncationMode(.tail)
          Spacer(minLength: 0)
          if roster.incomplete { Text("Incomplete") }
          WorkerTokens(count: roster.tokens)
          ChatChevron(expanded: expanded)
        }.font(.chat(12)).foregroundStyle(glass.secondary).padding(.horizontal, 12).frame(height: 32)
      }.glassControl()
      if expanded { WorkerDockRoster(roster: roster, state: state, callbacks: callbacks) }
    }.glassBox(glass.sheetSubtle, radius: 8)
  }
}
