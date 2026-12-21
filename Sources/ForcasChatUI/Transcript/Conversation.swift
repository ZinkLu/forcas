import OrcaProtocol
import SwiftUI

@MainActor
public struct ChatFeedback {
  public let text: String
  public let error: Bool
  public let actions: [Action]
  public struct Action {
    let label: String
    let perform: () -> Void
    public init(_ label: String, perform: @escaping () -> Void) {
      self.label = label
      self.perform = perform
    }
  }
  public init(_ text: String, error: Bool = false, actions: [Action] = []) {
    self.text = text
    self.error = error
    self.actions = actions
  }
}

/// A complete chat surface with an optional host-owned queue editor. Only the embedding
/// adapter knows how to acquire an edit lease, navigate files or communicate with a runtime.
public struct Conversation<Editor: View>: View {
  private let rows: [ChatRow]
  private let turn: ChatTurnIndicator
  private let callbacks: ChatCallbacks
  @Binding private var text: String
  private let composer: ChatComposerState
  private let actions: ChatComposerActions
  private let queue: [OrcaQueueCard]
  private let queueActions: QueueActions
  private let taskItem: OrcaChatItem?
  private let feedback: ChatFeedback?
  private let transcriptID: String?
  private let tailReady: Bool
  private let editor: Editor
  @Environment(\.colorScheme) private var scheme

  public init(
    rows: [ChatRow], turn: ChatTurnIndicator = .init(), callbacks: ChatCallbacks = .init(),
    text: Binding<String>, composer: ChatComposerState, actions: ChatComposerActions = .init(),
    queue: [OrcaQueueCard] = [], queueActions: QueueActions = .init(), feedback: ChatFeedback? = nil,
    transcriptID: String? = nil, tailReady: Bool = true,
    @ViewBuilder editor: () -> Editor
  ) {
    self.rows = rows
    self.turn = turn
    self.callbacks = callbacks
    _text = text
    self.composer = composer
    self.actions = actions
    self.queue = queue
    self.queueActions = queueActions
    taskItem = ChatRow.dockedTaskItem(in: rows)
    self.feedback = feedback
    self.transcriptID = transcriptID
    self.tailReady = tailReady
    self.editor = editor()
  }

  public var body: some View {
    let presentation = QueuePresentation(queue, editing: queueActions.editingID, transcript: tailReady)
    VStack(spacing: 0) {
      if let goal = composer.currentOptions.goal {
        GoalBanner(text: goal).padding(.horizontal, 16).padding(.top, 12)
      }
      // Mount the scroll view with its first tail. The editor stays alive while history loads.
      if tailReady {
        ChatTranscript(
          rows: rows, turn: turn, callbacks: callbacks, dockedTaskID: taskItem?.id,
          queue: presentation, queueActions: queueActions
        )
        .id(transcriptID)
        .transition(.identity)
      } else {
        Color.clear
      }
      VStack(spacing: 8) {
        if let feedback { FeedbackStrip(note: feedback) }
        if let tasks = taskItem?.acceptedTasks { ChatTasks(list: tasks, docked: true) }
        if !presentation.composer.isEmpty {
          QueueStrip(presentation.composer, working: turn.working, actions: queueActions)
        }
        editor
        ChatComposer(
          text: $text, state: composer, actions: actions,
          promptOwnsFocus: rows.contains { ChatPrompt.ownsFocus($0) })
      }.padding(.horizontal, 16).padding(.bottom, 12)
    }
  }
}

public struct GoalBanner: View {
  let text: String
  @Environment(\.colorScheme) private var scheme
  @State private var expanded = false
  public init(text: String) {
    self.text = text
  }
  public var body: some View {
    let glass = Glass(scheme)
    Button {
      withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) { expanded.toggle() }
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: "target")
        Text("Goal").fontWeight(.medium)
        Text(verbatim: text).foregroundStyle(glass.secondary).lineLimit(expanded ? 8 : 1)
          .frame(maxWidth: .infinity, alignment: .leading)
        ChatChevron(expanded: expanded)
      }.font(.chat(11)).padding(.vertical, 8).padding(.horizontal, 12)
        .foregroundStyle(glass.primary).glassBox(glass.card, stroke: glass.subtle)
    }.glassControl()
  }
}

public struct FeedbackStrip: View {
  let note: ChatFeedback
  @Environment(\.colorScheme) private var scheme
  public init(note: ChatFeedback) {
    self.note = note
  }
  public var body: some View {
    let glass = Glass(scheme)
    HStack(spacing: 8) {
      if note.error {
        Image(systemName: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(glass.error)
      }
      Text(verbatim: note.text).font(.chat(11)).foregroundStyle(
        note.error ? glass.error : glass.secondary
      )
      .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).help(note.text)
      ForEach(Array(note.actions.enumerated()), id: \.offset) { _, item in
        Button(action: item.perform) {
          Text(verbatim: item.label).font(.chat(10, medium: true)).foregroundStyle(glass.primary)
            .padding(.horizontal, 8).frame(height: 24).glassBox(glass.sheet, radius: 12, stroke: glass.strong)
        }.glassControl()
      }
    }.padding(.vertical, 4).padding(.horizontal, 8)
      .glassBox(
        note.error ? glass.errorSoft.opacity(0.6) : glass.sheetSubtle,
        stroke: note.error ? glass.error.opacity(0.18) : glass.subtle)
  }
}
