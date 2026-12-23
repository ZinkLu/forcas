import OrcaProtocol
import SwiftUI

extension DisclosureKey {
  static func strip(_ id: String) -> String { "strip:" + id }
}

/// Steps in a row as one quiet line, drawn natively. The chat page has the same line.
struct ActivityStrip: View {
  let stack: ActivityStack
  let callbacks: ChatCallbacks
  @State private var isOpen = false
  @State private var isHovering = false
  @Environment(\.chatDisclosures) private var disclosures
  @Environment(\.transcriptReader) private var reader
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  private var key: String { DisclosureKey.strip(stack.id) }
  private var opened: Bool { disclosures?.wrappedValue[key] ?? isOpen }

  /// When the step under way began, in milliseconds.
  private var since: Double? {
    if case .writing(let item) = stack.transient { return item.observedAt }
    return stack.current?.item.observedAt
  }

  var body: some View {
    let failures = Set(stack.failures.map(\.id))
    VStack(alignment: .leading, spacing: 4) {
      Button(action: toggle) {
        HStack(spacing: 8) {
          icons(failures)
          words(failures.count)
          ChatChevron(expanded: opened)
        }
        .padding(.leading, 4).padding(.trailing, 8).frame(height: 28)
        .glassBox(isHovering ? glass.sheetHover : glass.sheetSubtle)
      }
      .glassControl().onHover { isHovering = $0 }
      .accessibilityLabel(Text(verbatim: "\(stack.summary). \(stack.totals)"))
      .accessibilityValue(opened ? "Expanded" : "Collapsed")
      if opened {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(stack.steps) { step in
            ActivityEvent(step: step, isFailed: failures.contains(step.id), callbacks: callbacks)
          }
        }.transition(.opacity)
      }
    }
  }

  private func toggle() {
    reader?.release()
    withAnimation(reduce ? nil : disclosureSpring) {
      if let disclosures { disclosures.wrappedValue[key] = !opened } else { isOpen.toggle() }
    }
  }

  private func icons(_ failures: Set<String>) -> some View {
    HStack(spacing: 0) {
      if stack.foldedCount > 0 {
        Text(verbatim: "+\(stack.foldedCount)").font(.chat(11, medium: true)).foregroundStyle(glass.secondary)
          .padding(.horizontal, 4).fixedSize()
      }
      ForEach(stack.icons) { step in
        StepIcon(
          kind: step.kind, isRunning: step.id == stack.current?.id, isFailed: failures.contains(step.id)
        ).transition(.opacity.combined(with: .scale(scale: 0.8)))
      }
      if let kind = transient {
        StepIcon(kind: kind, isRunning: true).transition(.opacity)
      }
    }.animation(reduce ? nil : .easeOut(duration: 0.18), value: stack.steps.count)
      .animation(reduce ? nil : .linear(duration: 0.09), value: transient)
  }

  private var transient: ActivityStep.Kind? {
    switch stack.transient {
    case .writing: .text
    case .compacting: .compaction
    case nil: nil
    }
  }

  private func words(_ failed: Int) -> some View {
    HStack(spacing: 8) {
      if failed > 0 {
        Text(verbatim: "\(failed) failed").font(.chat(12, medium: true)).foregroundStyle(glass.error)
          .fixedSize()
      }
      if let current = stack.current {
        StepWords(step: current, isRunning: true).foregroundStyle(glass.primary)
      } else {
        Text(verbatim: CanvasProjection.summary(stack)).font(.chat(12)).foregroundStyle(glass.secondary)
      }
      if stack.isRunning {
        WorkerDuration(start: since).font(.chat(11)).foregroundStyle(glass.secondary).fixedSize()
      }
    }.lineLimit(1).truncationMode(.tail)
  }
}

/// `Running` and the command, in the type of each.
private struct StepWords: View {
  let step: ActivityStep
  let isRunning: Bool

  var body: some View {
    HStack(spacing: 4) {
      Text(verbatim: CanvasProjection.verb(step.kind, running: isRunning)).font(.chat(12, medium: isRunning))
        .fixedSize()
      if let subject = step.subject, step.kind != .thought, step.kind != .text {
        Text(verbatim: subject).font(.chatMono(11)).lineLimit(1).truncationMode(.tail)
      }
    }
  }
}

/// One step of an opened strip. The small panel says what happened. The whole output is in the window.
private struct ActivityEvent: View {
  let step: ActivityStep
  let isFailed: Bool
  let callbacks: ChatCallbacks
  @Environment(\.glassPalette) private var glass

  var body: some View {
    let isRunning = step.state == .running
    HStack(alignment: .top, spacing: 8) {
      DesignIcon(StepMotion.icon(step.kind))
        .foregroundStyle(isFailed ? glass.error : isRunning ? glass.accentRunning : glass.secondary)
        .frame(width: 20, height: 28)
      VStack(alignment: .leading, spacing: 0) {
        if case .assistantMessage(let text, _) = step.item.kind {
          ChatMarkdownView(text: text, assistant: true, streaming: false, callbacks: callbacks)
            .padding(.vertical, 6)
        } else {
          HStack(spacing: 8) {
            StepWords(step: step, isRunning: isRunning)
              .foregroundStyle(isRunning ? glass.primary : glass.secondary)
            Spacer(minLength: 0)
            result
          }.frame(height: 28)
          if let words, !words.isEmpty {
            Text(verbatim: words)
              .font(isFailed ? .chatMono(11) : .chat(12)).foregroundStyle(glass.secondary)
              .lineLimit(6).truncationMode(.tail).textSelection(.enabled).padding(.bottom, 8)
          }
        }
      }
    }.padding(.leading, 4).padding(.trailing, 8)
  }

  /// What a thought said, or the end of what a failed step printed.
  private var words: String? {
    switch step.item.kind {
    case .reasoning(let text, _): return text.trimmingCharacters(in: .whitespacesAndNewlines)
    case .toolCall(_, _, _, let output?) where isFailed:
      return output.split(whereSeparator: \.isNewline).suffix(6).joined(separator: "\n")
    default: return nil
    }
  }

  private var result: some View {
    HStack(spacing: 8) {
      if let changes = step.changes {
        Text(verbatim: "+\(changes.added)").foregroundStyle(glass.added)
        Text(verbatim: "−\(changes.removed)").foregroundStyle(glass.deleted)
      }
      if case .tool(let tool) = step.item.annotation, let exit = tool.exitCode, exit != 0 {
        Text(verbatim: "Exit \(exit)").foregroundStyle(isFailed ? glass.error : glass.secondary)
      }
      if step.state == .stopped { Text("Stopped") }
      if let time = ActivityStack.time(step.duration) { Text(verbatim: time) }
    }.font(.chat(11)).foregroundStyle(glass.secondary).lineLimit(1).fixedSize()
  }
}
