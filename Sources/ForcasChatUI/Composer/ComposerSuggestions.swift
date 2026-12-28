import OrcaProtocol
import SwiftUI

/// What the draft's `/`, `$` or `@` can become.
struct ComposerSuggestions: View {
  static let width: CGFloat = 288
  let token: ComposerToken?
  let items: [OrcaComposerCommand]
  @Binding var highlighted: OrcaComposerCommand.ID?
  let insert: (OrcaComposerCommand) -> Void
  @Environment(\.glassPalette) private var glass

  static func title(_ token: ComposerToken?) -> String {
    switch token?.category {
    case .file: "Files"
    case .skill: "Skills"
    case .command, nil: "Commands and Skills"
    }
  }

  /// Arrow keys and hover follow a row by identity. The default follows the best available match.
  static func selection(
    _ id: OrcaComposerCommand.ID?, in items: [OrcaComposerCommand], for token: ComposerToken?
  ) -> Int? {
    if let id, let index = items.firstIndex(where: { $0.isAvailable && $0.id == id }) { return index }
    guard let token, token.category != .file else { return items.firstIndex(where: \.isAvailable) }
    return OrcaComposerCatalog.preferred(items, query: token.query)
  }

  static func icon(for command: OrcaComposerCommand) -> String {
    if command.isMCP { return "plug" }
    switch command.category {
    case .skill: return "sparkles"
    case .file: return "file-text"
    case .command:
      return switch command.name {
      case "resume": "history"
      case "plan": "list-checks"
      case "goal": "flag"
      case "compact": "fold-vertical"
      default: "terminal"
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ComposerPanelTitle(text: Self.title(token))
      if items.isEmpty {
        ComposerPanelNote(text: "Loading…", isLoading: true)
      } else {
        rows
      }
    }.padding(12).frame(width: Self.width).glassSurface(.panel)
  }

  private var rows: some View {
    let selectedID = Self.selection(highlighted, in: items, for: token).map { items[$0].id }
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          // A position can refer to a different command on every keystroke.
          ForEach(items) { item in
            Button {
              insert(item)
            } label: {
              row(item, isHighlighted: item.id == selectedID)
            }.composerControl(disabled: 0.45).disabled(!item.isAvailable)
              .help(item.unavailableReason ?? item.description ?? "")
              .onHover { if $0, item.isAvailable { highlighted = item.id } }
          }
        }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .onChange(of: selectedID, initial: true) { if let selectedID { proxy.scrollTo(selectedID) } }
    }.frame(height: CGFloat(min(6, items.count) * 28))
  }

  private func row(_ item: OrcaComposerCommand, isHighlighted: Bool) -> some View {
    HStack(spacing: 8) {
      DesignIcon(Self.icon(for: item)).foregroundStyle(glass.secondary)
      Text(verbatim: item.token).font(.chat(11)).foregroundStyle(glass.primary)
        .lineLimit(1).truncationMode(.middle).layoutPriority(1)
      Spacer(minLength: 0)
      if let note = item.unavailableNote ?? item.argumentHint ?? item.description {
        Text(verbatim: note).font(.chat(10)).foregroundStyle(glass.secondary)
          .lineLimit(1).truncationMode(.tail)
      }
    }.padding(.horizontal, 8).frame(height: 28)
      .glassBox(isHighlighted && item.isAvailable ? glass.active : .clear, radius: 8)
  }
}

struct ComposerPanelTitle: View {
  let text: String
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Text(verbatim: text).font(.chat(11)).foregroundStyle(glass.secondary)
      .padding(.horizontal, 8).frame(height: 24)
  }
}

/// One line in place of the rows.
struct ComposerPanelNote: View {
  let text: String
  let isLoading: Bool
  @Environment(\.glassPalette) private var glass

  var body: some View {
    HStack(spacing: 8) {
      if isLoading { ProgressView().controlSize(.mini).frame(width: 12, height: 12) }
      Text(verbatim: text).font(.chat(11)).foregroundStyle(glass.secondary).lineLimit(1)
    }.padding(.horizontal, 8).frame(height: 28)
  }
}

/// The past chats of this workspace and Agent. What follows `/resume` in the composer searches them.
struct PastChatsPanel: View {
  let chats: ComposerPastChats
  /// Nil: the first row.
  @Binding var highlighted: String?
  let actions: ChatComposerActions
  let open: (String) -> Void
  @Environment(\.glassPalette) private var glass

  static func row(_ id: String?, in rows: [ComposerPastChats.Row]) -> ComposerPastChats.Row? {
    rows.first { $0.id == id } ?? rows.first
  }

  static func step(_ id: String?, by delta: Int, in rows: [ComposerPastChats.Row]) -> String? {
    guard let current = row(id, in: rows), let index = rows.firstIndex(of: current) else { return nil }
    return rows[(index + delta + rows.count) % rows.count].id
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ComposerPanelTitle(text: "Past Chats")
      if let note = chats.note {
        HStack(spacing: 0) {
          ComposerPanelNote(text: note, isLoading: chats.isLoading && !chats.canRetry)
          Spacer(minLength: 0)
          if chats.canRetry {
            Button("Retry") { Task { await actions.retryPastChats() } }.buttonStyle(ChatActionStyle(.compact))
          }
        }
      } else {
        rows
      }
      if let problem = chats.problem {
        Text(verbatim: problem).font(.chat(10)).foregroundStyle(glass.error)
          .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8).padding(.top, 8)
      }
    }.padding(12).frame(width: ComposerSuggestions.width).glassSurface(.panel)
      .accessibilityElement(children: .contain).accessibilityLabel("Past Chats")
  }

  private var rows: some View {
    let current = Self.row(highlighted, in: chats.rows)?.id
    return ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(chats.rows) { item in
            Button {
              open(item.id)
            } label: {
              row(item, isHighlighted: item.id == current)
            }.composerControl(disabled: 1).disabled(chats.opening != nil)
              .opacity(chats.opening == nil || chats.opening == item.id ? 1 : 0.45)
              .onHover { if $0 { highlighted = item.id } }.id(item.id)
          }
        }
      }.scrollIndicators(.never, axes: [.vertical, .horizontal])
        .onChange(of: current) { if let current { proxy.scrollTo(current) } }
    }.frame(height: CGFloat(min(6, chats.rows.count) * 28))
  }

  private func row(_ item: ComposerPastChats.Row, isHighlighted: Bool) -> some View {
    HStack(spacing: 8) {
      if chats.opening == item.id {
        ProgressView().controlSize(.mini).frame(width: 12, height: 12)
      } else {
        AgentIcon(agent: item.agent, load: actions.agentIcon)
      }
      Text(verbatim: item.title).font(.chat(11)).foregroundStyle(glass.primary)
        .lineLimit(1).truncationMode(.tail)
      Spacer(minLength: 0)
      if let time = item.time {
        Text(verbatim: time).font(.chat(10)).foregroundStyle(glass.secondary).lineLimit(1).fixedSize()
      }
    }.padding(.horizontal, 8).frame(height: 28).glassBox(isHighlighted ? glass.active : .clear, radius: 8)
  }
}
