import OrcaProtocol
import SwiftUI

let disclosureSpring = Animation.spring(response: 0.22, dampingFraction: 0.9)

struct ChatChevron: View {
  let expanded: Bool
  @Environment(\.glassPalette) private var glass
  var body: some View {
    Image(systemName: "chevron.right").font(.system(size: 9))
      .frame(width: 12, height: 12)
      .rotationEffect(.degrees(expanded ? 90 : 0))
      .foregroundStyle(glass.tertiary).accessibilityHidden(true)
  }
}

enum DisclosureKey {
  static func reasoning(_ id: String) -> String { "reasoning:" + id }
  static func run(_ id: String) -> String { "run:" + id }
  static func user(_ id: String) -> String { "user-message:" + id }
}

extension EnvironmentValues {
  @Entry var chatDisclosures: Binding<[String: Bool]>?
}

struct ThinkingStrip: View {
  let actions: [OrcaChatItem]
  let working: Bool
  @State var expanded = false
  @Environment(\.chatDisclosures) private var disclosures
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce
  private var streaming: Bool {
    if case .reasoning(_, true) = actions.last?.kind { return working }
    return false
  }
  private var label: String {
    var result = streaming ? "Thinking" : "Thought"
    if !streaming, let start = actions.first?.observedAt, let end = actions.last?.detail.completedAt,
      start > 0, end >= start
    {
      result += String(format: " for %.1fs", (end - start) / 1000)
    }
    return result
  }

  var body: some View {
    let key = DisclosureKey.reasoning(actions.first?.id ?? "")
    let open = disclosures?.wrappedValue[key] ?? expanded
    VStack(alignment: .leading, spacing: 4) {
      Button {
        withAnimation(reduce ? nil : disclosureSpring) {
          if let disclosures { disclosures.wrappedValue[key] = !open } else { expanded.toggle() }
        }
      } label: {
        HStack(spacing: 8) {
          if streaming {
            ActivityDot(.working)
          } else {
            Image(systemName: "sparkles").font(.system(size: 12, weight: .light)).frame(width: 16)
              .foregroundStyle(open ? glass.accent : glass.tertiary)
          }
          Text(label).font(.chat(12, medium: true)).lineLimit(1).truncationMode(.tail)
            .foregroundStyle(glass.secondary)
          Spacer(minLength: 0)
          if actions.count > 1 {
            Text(verbatim: "\(actions.count) steps").font(.chat(11)).foregroundStyle(glass.secondary)
          }
          ChatChevron(expanded: open)
        }.frame(height: 16)
      }.glassControl().accessibilityValue(open ? "Expanded" : "Collapsed")
      if streaming, !open, case .reasoning(let text, _) = actions.last?.kind, !text.isEmpty {
        Text(verbatim: text).font(.chat(12)).foregroundStyle(glass.secondary)
          .lineLimit(2).truncationMode(.tail).padding(.leading, 24)
      }
      if open {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(actions) { item in
            if case .reasoning(let text, _) = item.kind {
              Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
          }
        }.padding(.leading, 12).transition(.opacity)
      }
    }.font(.chat(11)).lineSpacing(1).foregroundStyle(glass.tertiary)
      .padding(.vertical, open ? 8 : 6).padding(.horizontal, 12)
      .glassBox(glass.sheetSubtle, radius: open ? 12 : 8)
      .animation(reduce ? nil : disclosureSpring, value: open)
  }
}

struct ToolRun {
  let title: String
  let status: String
  let failed: Bool
  let stopped: Bool
  let running: Bool
  let succeeded: Bool

  init(_ actions: [OrcaChatItem], working: Bool) {
    let summary = ExecutionSummary(actions)
    var labels: [String] = []
    var counts: [String: Int] = [:]
    var exits: [Int] = []
    var hasFailure = false
    var interrupted = false
    var allFinished = true
    for item in actions {
      guard case .toolCall(let name, _, _, _) = item.kind else { continue }
      let label = Self.displayName(name)
      counts[label, default: 0] += 1
      if !labels.contains(label), labels.count < 4 { labels.append(label) }
      if item.toolStatus == .stopped {
        interrupted = true
      } else if case .tool(let metadata) = item.annotation, let exit = metadata.exitCode {
        exits.append(exit)
      }
      if item.toolStatus == .failed { hasFailure = true }
      if item.toolStatus != .completed { allFinished = false }
    }
    running = working && summary.running
    let code = exits.first(where: { $0 != 0 }) ?? exits.last
    stopped = interrupted
    failed = hasFailure
    succeeded = !failed && !running && allFinished
    var meta: [String] = []
    if stopped { meta.append("Stopped") }
    if let code, code != 0 || !failed { meta.append("exit \(code)") }
    if failed && (code ?? 0) == 0 { meta.append("Failed") }
    if summary.duration > 0 { meta.append(String(format: "%.1fs", Double(summary.duration) / 1000)) }
    status = meta.joined(separator: " · ")
    title = labels.map { [running, failed] label in
      let count = counts[label] ?? 0
      let multiple = count != 1
      switch label {
      case "read": return "Read \(count) file" + (multiple ? "s" : "")
      case "edit": return "Edited \(count)"
      case "search": return "\(count) search" + (multiple ? "es" : "")
      case "shell":
        return (running ? "Running" : allFinished || failed ? "Ran" : "Shell") + " \(count) command"
          + (multiple ? "s" : "")
      default: return multiple ? "\(label) × \(count)" : label
      }
    }.joined(separator: " · ")

  }

  static func displayName(_ name: String) -> String {
    switch name.lowercased() {
    case "read_file", "readfile": "read"
    case "bash", "exec_command", "terminal": "shell"
    case "write", "edit_file", "write_file", "apply_patch", "multiedit": "edit"
    case "grep", "glob": "search"
    default: name.lowercased()
    }
  }
}

struct ExecutionCard: View {
  let actions: [OrcaChatItem]
  let callbacks: ChatCallbacks
  let working: Bool
  var images: [OrcaChatImage] = []
  @State var disclosure: Bool?
  @Environment(\.chatDisclosures) private var disclosures
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    let summary = ToolRun(actions, working: working)
    let key = DisclosureKey.run(actions.first?.id ?? "")
    let expanded = disclosures?.wrappedValue[key] ?? disclosure ?? false
    VStack(alignment: .leading, spacing: 0) {
      Button {
        withAnimation(reduce ? nil : disclosureSpring) {
          if let disclosures { disclosures.wrappedValue[key] = !expanded } else { disclosure = !expanded }
        }
      } label: {
        HStack(spacing: 8) {
          if summary.running {
            ActivityDot(.working)
          } else {
            Image(systemName: "square.3.layers.3d").font(.system(size: 14))
              .frame(width: 16).foregroundStyle(glass.secondary)
          }
          Text(summary.title).font(.chat(12, medium: true))
            .lineLimit(1).truncationMode(.tail).foregroundStyle(expanded ? glass.primary : glass.secondary)
          Spacer(minLength: 0)
          HStack(spacing: 4) {
            if summary.succeeded { Image(systemName: "checkmark").foregroundStyle(glass.added) }
            if summary.failed { Image(systemName: "exclamationmark.circle").foregroundStyle(glass.error) }
            if !summary.status.isEmpty {
              Text(summary.status).foregroundStyle(summary.failed ? glass.error : glass.tertiary)
            }
          }.font(.chat(11)).fixedSize()
          ChatChevron(expanded: expanded)
        }.padding(.horizontal, 12).frame(height: 32)
      }.glassControl().accessibilityValue(expanded ? "Expanded" : "Collapsed")
      if expanded {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(actions) { action in
            ToolMember(item: action, callbacks: callbacks)
          }
          if !images.isEmpty { ChatGallery(images: images, callbacks: callbacks).padding(.horizontal, 12) }
        }.padding(.bottom, 8).transition(.opacity)
      }
    }.glassBox(glass.sheetSubtle, radius: expanded ? 12 : 8)
      .animation(reduce ? nil : disclosureSpring, value: expanded)
  }
}

/// Cache fetched output only for the matching journal revision, producer and preview.
struct ToolDetail: Equatable {
  let item: OrcaChatItem
  let output: String?
  init?(_ result: OrcaChatItem?, for item: OrcaChatItem) {
    guard let result, result.id == item.id, result.origin == item.origin, result.scope == item.scope,
      result.revision == item.revision, case .toolCall(let name, _, _, let output) = result.kind,
      case .toolCall(let requested, _, _, _) = item.kind, name == requested
    else { return nil }
    self.item = item
    self.output = output
  }
}

private struct ToolMember: View {
  let item: OrcaChatItem
  let callbacks: ChatCallbacks
  @State private var expanded = false
  @State private var detailed: ToolDetail?
  @State private var failed = false
  @Environment(\.glassPalette) private var glass
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    if case .toolCall(let name, let state, let input, let preview) = item.kind {
      let output = detailed?.item == item ? detailed?.output ?? preview : preview
      let error = item.toolStatus == .failed
      let tool = ToolRun.displayName(name)
      let label =
        tool == "shell" && input != nil
        ? input ?? "" : [tool, input].compactMap { $0 }.joined(separator: "  ")
      VStack(alignment: .leading, spacing: 4) {
        Button {
          withAnimation(reduce ? nil : disclosureSpring) { expanded.toggle() }
        } label: {
          HStack(spacing: 8) {
            if !error && tool == "shell" {
              Image(systemName: "terminal").font(.chat(10)).fixedSize().frame(width: 12).foregroundStyle(
                glass.tertiary)
            } else {
              Image(systemName: error ? "exclamationmark.triangle" : symbol(tool))
                .font(.system(size: 10)).frame(width: 12).foregroundStyle(
                  error ? glass.error : glass.tertiary)
            }
            Text(verbatim: label).lineLimit(1).truncationMode(.middle).foregroundStyle(
              tool == "shell" ? glass.primary : glass.secondary)
            Spacer(minLength: 0)
            Text(verbatim: metadataText(preview: preview, state: state, name: tool)).font(.chat(11))
              .foregroundStyle(error ? glass.error : tool == "shell" ? glass.primary : glass.tertiary)
              .lineLimit(1).truncationMode(.tail)
          }.frame(minHeight: 20)
        }.glassControl()
        if expanded {
          if let input { Text(verbatim: input).textSelection(.enabled).foregroundStyle(glass.primary) }
          if let output, !output.isEmpty {
            ScrollView([.vertical, .horizontal]) {
              Text(verbatim: output).textSelection(.enabled).fixedSize()
            }.scrollIndicators(.never, axes: [.vertical, .horizontal])
              .frame(height: CGFloat(min(192, output.prefix(8192).filter(\.isNewline).count * 16 + 20)))
              .padding(8).glassBox(glass.code)
          }
          if failed { OpenInOrca(action: callbacks.openOrca) }
        }
      }.font(.chatMono(10)).foregroundStyle(glass.secondary)
        .padding(.leading, 32).padding(.trailing, 16)
        .task(id: expanded ? item : nil) {
          failed = false
          guard expanded, detailed?.item != item, metadata?.detailID != nil else { return }
          let full = await callbacks.viewDetails?(item)
          guard !Task.isCancelled else { return }
          detailed = ToolDetail(full, for: item)
          failed = detailed?.output == nil
        }
    }
  }

  private var metadata: OrcaToolBlock? {
    guard case .tool(let m) = item.annotation else { return nil }
    return m
  }

  private func metadataText(preview: String?, state: String, name: String) -> String {
    if expanded { return "Hide details" }
    var result: [String] = []
    if let exit = metadata?.exitCode, exit != 0 { result.append("exit \(exit)") }
    if let preview, preview.count <= 24, !preview.contains(where: \.isNewline),
      preview.first?.isNumber == true,
      [" lines", " passed", " failed", " matches"].contains(where: preview.hasSuffix)
    {
      result.append(preview)
    }
    if preview != nil || metadata?.detailID != nil {
      if name != "read" || result.isEmpty || metadata?.clipped == true { result.append("Show output") }
    } else {
      result.append(state.capitalized)
    }
    return result.joined(separator: " · ")
  }

  private func symbol(_ name: String) -> String {
    switch name {
    case "read", "search": "magnifyingglass"
    case "edit", "write", "apply_patch": "pencil"
    default: "wrench"
    }
  }
}
