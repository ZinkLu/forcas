import OrcaProtocol
import SwiftUI

/// The composer of a small panel: one line of text and Send. Everything else is in the full window.
public struct QuickComposer: View {
  @Binding private var text: String
  private let state: ChatComposerState
  private let promptOwnsFocus: Bool
  private let send: (OrcaChatDelivery) async -> Void
  private let escape: () -> Void
  private let focusHandled: (ChatFocusRequest) -> Void
  @State private var editor = ComposerEditorHandle()
  @State private var isFocused = false
  @State private var handledFocus: Int?
  @Environment(\.glassPalette) private var glass

  /// - Parameters:
  ///   - promptOwnsFocus: A question in the chat takes the keyboard for its answers.
  ///   - escape: What Escape does. It never stops the Agent.
  ///   - focusHandled: The request of `state` is settled. Clear it, so it never applies twice.
  public init(
    text: Binding<String>, state: ChatComposerState, promptOwnsFocus: Bool = false,
    send: @escaping (OrcaChatDelivery) async -> Void, escape: @escaping () -> Void,
    focusHandled: @escaping (ChatFocusRequest) -> Void = { _ in }
  ) {
    _text = text
    self.state = state
    self.promptOwnsFocus = promptOwnsFocus
    self.send = send
    self.escape = escape
    self.focusHandled = focusHandled
  }

  private struct FocusKey: Equatable {
    let request: Int?
    let writable: Bool
    let prompt: Bool
  }

  private var focusKey: FocusKey {
    FocusKey(request: state.focusRequest?.id, writable: writable, prompt: promptOwnsFocus)
  }

  private var writable: Bool { state.editable && (state.canSend || state.canQueue || state.canSteer) }
  private var hasWords: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  /// What Return does with the draft now.
  private var delivery: OrcaChatDelivery? {
    hasWords && state.editable ? state.delivery(command: false) : nil
  }

  private var label: String {
    switch state.working ? state.delivery(command: false) : .message {
    case .steer: "Steer"
    case .queue: "Queue"
    case .message, nil: "Send"
    }
  }

  public var body: some View {
    HStack(alignment: .bottom, spacing: 8) {
      ComposerEditor(
        text: $text, handle: editor, editable: state.editable, placeholder: "Message", maxLines: 4,
        onFocus: { isFocused = $0 }, onKey: handle
      ).padding(.vertical, 11)
      Button {
        submit(command: false)
      } label: {
        DesignIcon("send-up").foregroundStyle(delivery == nil ? glass.secondary : glass.inverted)
          .frame(width: 28, height: 28)
          .background(delivery == nil ? glass.strong : glass.accent, in: Circle())
      }.glassControl(disabled: 1).disabled(delivery == nil).padding(.vertical, 6)
        .help(label).accessibilityLabel(Text(verbatim: label))
    }.padding(.leading, 12).padding(.trailing, 6)
      .liquidGlass(
        in: RoundedRectangle(cornerRadius: 16, style: .continuous),
        interactive: false,
        focused: isFocused,
        fallback: .composer(focused: isFocused)
      )
      .task(id: focusKey) { await claimFocus() }
  }

  private func handle(_ key: ComposerKey) -> Bool {
    switch key {
    case .submit(let command):
      submit(command: command)
      return true
    case .escape:
      escape()
      return true
    case .up, .down, .tab, .steerHead: return false
    }
  }

  private func submit(command: Bool) {
    guard hasWords, state.editable, editor.view?.hasMarkedText() != true,
      let delivery = state.delivery(command: command)
    else { return }
    Task { await send(delivery) }
  }

  private func claimFocus() async {
    guard let request = state.focusRequest,
      await ComposerFocus.settle(
        request, handled: handledFocus, writable: writable, promptOwnsFocus: promptOwnsFocus, editor: editor)
    else { return }
    handledFocus = request.id
    focusHandled(request)
  }
}
