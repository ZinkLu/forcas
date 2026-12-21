import OrcaProtocol
import SwiftUI

public enum ChatPrompt {
  /// Change display order only. Responses must carry the original, host-owned option ID.
  static func orderedApprovalOptions(_ options: [OrcaPromptOption]) -> [OrcaPromptOption] {
    let order = ["allow_once": 0, "allow_always": 1, "reject_once": 2, "reject_always": 3]
    return options.sorted { (order[$0.intent ?? ""] ?? 4) < (order[$1.intent ?? ""] ?? 4) }
  }

  public static func approvalLabel(_ option: OrcaPromptOption) -> String {
    switch option.intent {
    case "allow_once": "Allow Once"
    // Claude and Codex scope this grant to the session. It must never read as permanent.
    case "allow_always":
      option.label.localizedCaseInsensitiveContains("session") ? "Allow for Session" : "Always Allow"
    case "reject_once": "Deny"
    case "reject_always": "Always Deny"
    default: option.label
    }
  }

  /// A plan review keeps the host's own answers, such as "Approve plan" and "Keep planning".
  public static func approvalLabel(_ option: OrcaPromptOption, plan: Bool) -> String {
    plan && !option.label.isEmpty ? option.label : approvalLabel(option)
  }

  /// A question the user can answer holds the keyboard for its options or its text field (see
  /// `Questions`), so the composer leaves the keyboard alone while one is on screen.
  public static func ownsFocus(_ row: ChatRow) -> Bool {
    guard row.actionable, row.item.annotation != .needsOrca, case .question = row.item.kind else {
      return false
    }
    return receipt(row.item) == nil && !row.item.detail.questions.isEmpty
  }

  public static func receipt(_ item: OrcaChatItem) -> String? {
    switch item.kind {
    case .approval(_, _, let options, let state, let selected):
      guard state != "pending" else { return nil }
      if state == "cancelled" { return "Cancelled" }
      if case .url(_, let completed) = item.detail.subject, state == "resolved", selected == "open" {
        return completed ? "Completed" : "Page opened"
      }
      if let option = options.first(where: { $0.id == selected }) {
        return "Selected · " + approvalLabel(option, plan: item.detail.approvalSubject == "plan")
      }
    case .question(_, let options, let state, let selected):
      guard state != "pending" else { return nil }
      if state == "cancelled" { return "Cancelled" }
      var labels: [String] = []
      for answer in item.detail.answers {
        guard let question = item.detail.questions.first(where: { $0.id == answer.questionID }) else {
          continue
        }
        labels += answer.optionIDs.compactMap { id in question.options.first(where: { $0.id == id })?.label }
        if let other = answer.other, !other.isEmpty { labels.append(other) }
      }
      if labels.isEmpty, let option = options.first(where: { $0.id == selected }) {
        labels.append(option.label)
      }
      if labels.isEmpty, let selected, let split = selected.firstIndex(of: ":"),
        let id = String(selected[..<split]).removingPercentEncoding,
        item.detail.questions.contains(where: { $0.acceptsText && $0.id == id }),
        let other = String(selected[selected.index(after: split)...]).removingPercentEncoding, !other.isEmpty
      {
        labels.append(other)
      }
      if !labels.isEmpty { return "Selected · " + labels.joined(separator: " · ") }
    default: return nil
    }
    return "Resolved"
  }
}

struct ChatPromptView: View {
  let row: ChatRow
  let callbacks: ChatCallbacks
  @State private var submitting = false
  @State private var showReceipt = false
  @Environment(\.colorScheme) private var scheme
  private var glass: Glass { Glass(scheme) }
  private var enabled: Bool { row.actionable && row.item.annotation != .needsOrca && !submitting }

  var body: some View {
    if let receipt = ChatPrompt.receipt(row.item) {
      Button {
        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) { showReceipt.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: receipt == "Cancelled" ? "minus.circle" : "checkmark.circle")
          Text(receipt).lineLimit(showReceipt ? nil : 1)
          Spacer(minLength: 0)
          Image(systemName: showReceipt ? "chevron.down" : "chevron.right")
        }.foregroundStyle(glass.secondary).font(.chat(11)).padding(.horizontal, 12).padding(
          .vertical, 8
        )
        .glassBox(glass.card, radius: 12, stroke: glass.subtle)
      }.glassControl().transition(.opacity.combined(with: .scale(scale: 0.98)))
    } else {
      switch row.item.kind {
      case .approval(let title, let details, let options, _, _):
        approval(title, details, ChatPrompt.orderedApprovalOptions(options))
      case .question(let text, _, _, _):
        if row.item.annotation == .needsOrca || row.item.detail.questions.isEmpty {
          VStack(alignment: .leading, spacing: 12) {
            Text(text).font(.chat(13, medium: true)).textSelection(.enabled)
            openInOrca
          }.frame(maxWidth: .infinity, alignment: .leading).padding(16).glassBox(
            glass.card, radius: 12, stroke: glass.strong)
        } else {
          Questions(row: row, callbacks: callbacks, submitting: $submitting)
            .id(row.item.revision)
        }
      default: EmptyView()
      }
      if let cancel = callbacks.cancelPrompt, callbacks.canCancelPrompt(row.item) {
        GateButton(title: "Cancel") {
          guard !submitting else { return }
          submitting = true
          Task {
            await cancel(row.item)
            submitting = false
          }
        }.disabled(submitting)
      }
    }
  }

  private var openInOrca: some View {
    Button(action: callbacks.openOrca) {
      HStack(spacing: 4) {
        Text("Open in Orca")
        Image(systemName: "arrow.up.forward.square")
      }.font(.chat(10, medium: true)).foregroundStyle(glass.secondary)
        .padding(.horizontal, 8).frame(height: 28)
        .glassBox(glass.sheetSubtle, radius: 12, stroke: glass.subtle)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }.glassControl()
  }

  private func approvalCode(_ source: String) -> some View {
    Text(verbatim: source).font(.chatMono(10)).lineSpacing(2).foregroundStyle(glass.primary)
      .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.vertical, 8).padding(.horizontal, 12)
      .glassBox(glass.sheetSubtle, radius: 8, stroke: glass.subtle, width: 0.5)
  }

  private var approvalKind: String {
    switch row.item.detail.approvalSubject {
    case "plan": "Plan"
    case "url": "URL"
    default: "Permission"
    }
  }

  private var plan: Bool { row.item.detail.approvalSubject == "plan" }

  private func approval(_ title: String, _ details: String?, _ options: [OrcaPromptOption]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Image(systemName: "exclamationmark.circle").foregroundStyle(glass.amber).font(.chat(15))
          .frame(width: 16, height: 16)
        Text(verbatim: "\(approvalKind) · \(title)").font(.chat(13, medium: true)).foregroundStyle(
          glass.primary
        )
        .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        HStack(spacing: 4) {
          ActivityDot(.needsYou)
          Text("Needs you").font(.chat(11, medium: true))
        }.foregroundStyle(glass.amber).padding(.horizontal, 8).frame(height: 24)
          .promptPill(glass.needsYouSoft, stroke: glass.needsYouBorder).fixedSize()
      }
      if case .url(let url, _) = row.item.detail.subject {
        Text(verbatim: url?.host ?? "Invalid URL").font(.chat(12, medium: true)).textSelection(.enabled)
      }
      if let details, !details.isEmpty { approvalCode(details) }
      if let prior = row.approvalTool, case .toolCall(_, _, let input?, _) = prior.kind,
        !input.isEmpty, input != details
      {
        approvalCode(input)
      }
      if row.item.annotation != .needsOrca {
        ForEach(options) { option in
          if let preview = option.preview, !preview.isEmpty { approvalCode(preview) }
          if let description = option.description, !description.isEmpty {
            Text(verbatim: "\(ChatPrompt.approvalLabel(option, plan: plan)) · \(description)").font(.chat(11))
              .foregroundStyle(glass.secondary)
          }
        }
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          approvalButtons(options)
          Spacer(minLength: 0)
          openInOrca
        }.fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 8) {
          approvalButtons(options)
          openInOrca.frame(maxWidth: .infinity, alignment: .trailing)
        }
      }
    }.padding(13)
      .glassBox(glass.amber.opacity(glass.dark ? 0.025 : 0.012), radius: 12, stroke: glass.needsYouBorder)
      .background(glass.sheet, in: .rect(cornerRadius: 12))
  }

  @ViewBuilder
  private func approvalButtons(_ options: [OrcaPromptOption]) -> some View {
    if row.item.annotation != .needsOrca {
      ForEach(options) { option in
        let permitted = enabled && row.item.detail.subject.allows(option.id)
        GateButton(
          title: row.item.detail.approvalSubject == "url"
            ? (option.id == "open" ? "Open" : "Decline") : ChatPrompt.approvalLabel(option, plan: plan),
          primary: option.intent == "allow_once"
        ) {
          guard permitted else { return }
          submitting = true
          Task {
            await callbacks.decide(row.item, option)
            submitting = false
          }
        }.disabled(!permitted).help(option.label)
      }
    }
  }
}

private extension View {
  func promptPill(_ fill: some ShapeStyle, stroke: Color, width: CGFloat = 0.5) -> some View {
    let shape = Capsule(style: .circular)
    return background(fill, in: shape).overlay {
      shape.strokeBorder(stroke, lineWidth: width).allowsHitTesting(false)
    }.clipShape(shape)
  }
}

private struct GateButton: View {
  let title: String
  var primary = false
  var returnKey = false
  /// ⌘↩ submits while a multiline answer owns Return for line breaks.
  var command = false
  let action: () -> Void
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    let glass = Glass(scheme)
    Button(action: action) {
      HStack(spacing: 4) {
        Text(verbatim: title).lineLimit(2)
        if returnKey {
          HStack(spacing: 1) {
            if command { Image(systemName: "command") }
            Image(systemName: "return")
          }.font(.system(size: 10))
        }
      }.font(.chat(12, medium: primary)).padding(.horizontal, 16).frame(minHeight: 28)
        .foregroundStyle(primary ? glass.inverted : glass.primary)
        .promptPill(primary ? glass.accent : glass.sheet, stroke: primary ? .clear : glass.focus)
    }.glassControl().keyboardShortcut(command ? KeyboardShortcut(.return, modifiers: .command) : nil)
  }
}

struct PromptStrip: View {
  let text: String
  let open: () -> Void
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let glass = Glass(scheme)
    Button(action: open) {
      HStack(spacing: 8) {
        ActivityDot(.needsYou)
        Text(verbatim: text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        ChatChevron(expanded: false)
      }.font(.chat(11)).padding(.horizontal, 12).frame(height: 32)
        .foregroundStyle(glass.primary).glassBox(glass.sheetSubtle, stroke: glass.subtle)
    }.glassControl()
  }
}

struct Questions: View {
  let row: ChatRow
  let callbacks: ChatCallbacks
  @Binding var submitting: Bool
  @State private var stepper: QuestionStepper
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.controlActiveState) private var activation
  @FocusState private var writing: Bool
  @FocusState private var keyboard: Bool
  @State private var folded = false
  @State private var typing = false
  @State private var forward = true
  private var glass: Glass { Glass(scheme) }
  private var enabled: Bool { row.actionable && !submitting }
  private var animation: Animation? { reduce ? nil : disclosureSpring }

  init(row: ChatRow, callbacks: ChatCallbacks, submitting: Binding<Bool>, initial: QuestionStepper? = nil) {
    self.row = row
    self.callbacks = callbacks
    _submitting = submitting
    _stepper = State(initialValue: initial ?? QuestionStepper(row.item.detail.questions))
  }

  var body: some View {
    if let current = stepper.current {
      if folded {
        PromptStrip(text: current.title, open: toggleFold)
      } else {
        VStack(alignment: .leading, spacing: 12) {
          header(current)
          VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: current.title).font(.chat(14, medium: true))
              .foregroundStyle(glass.primary).textSelection(.enabled).fixedSize(
                horizontal: false, vertical: true)
            ForEach(Array(current.options.enumerated()), id: \.element.id) { index, option in
              optionRow(option, index: index)
            }
            if current.acceptsText { other(current) }
          }.id(current.id).disabled(!enabled)
            .transition(
              .asymmetric(
                insertion: .offset(x: forward ? 14 : -14).combined(with: .opacity),
                removal: .offset(x: forward ? -14 : 14).combined(with: .opacity)))
          footer(current)
        }.padding(16)
          .glassBox(glass.sheet, radius: 12, stroke: glass.focus)
          .focusable().focusEffectDisabled().focused($keyboard)
          .onChange(of: activation, initial: true) { _, state in
            if row.actionable && state == .key && !writing { takeFocus() }
          }
          .onChange(of: row.actionable) { _, ready in
            if ready, activation == .key, !writing { takeFocus() }
          }
          .onKeyPress(phases: .down, action: handleKey)
      }
    }
  }

  private func header(_ current: OrcaQuestion) -> some View {
    let count = min(9, current.options.count + (current.acceptsText ? 1 : 0))
    return HStack(spacing: 8) {
      Text(verbatim: "QUESTION \(stepper.index + 1) OF \(stepper.questions.count)")
        .font(.chatMono(10)).foregroundStyle(glass.accent)
      if let header = current.header { Text(header).font(.chat(11, medium: true)) }
      Spacer(minLength: 0)
      if current.multiple { Text("Select multiple").font(.chat(10)) }
      Button(action: toggleFold) {
        Text(count > 1 && enabled ? "Keys 1–\(count) · Esc to fold" : "Esc to fold")
          .font(.chat(10)).lineLimit(1).foregroundStyle(glass.tertiary)
      }.glassControl().accessibilityLabel("Fold question")
    }.foregroundStyle(glass.secondary)
  }

  private func footer(_ current: OrcaQuestion) -> some View {
    HStack(spacing: 8) {
      if stepper.index > 0 {
        GateButton(title: "Back") {
          forward = false
          typing = false
          writing = false
          keyboard = true
          withAnimation(animation) { stepper.back() }
        }
      }
      Spacer(minLength: 0)
      if current.skippable {
        GateButton(title: "Skip") { advance(skipping: true) }
          .disabled(
            stepper.last && !stepper.answers.dropLast().contains { !$0.optionIDs.isEmpty || $0.other != nil })
      }
      GateButton(
        title: stepper.last ? "Submit" : "Next", primary: true, returnKey: true,
        command: current.multiline && writing
      ) { advance() }
      .disabled(!canProceed)
    }.disabled(!enabled)
  }

  private var canProceed: Bool {
    guard let answer = stepper.answer, stepper.canAdvance else { return false }
    return !answer.optionIDs.isEmpty || answer.other != nil
  }

  @ViewBuilder
  private func other(_ current: OrcaQuestion) -> some View {
    let prompt = current.placeholder ?? "Other…"
    let visible = typing || stepper.answer?.other != nil || current.options.isEmpty
    HStack(alignment: current.multiline && visible ? .top : .center, spacing: 8) {
      indexLabel(current.options.count)
      if visible {
        if current.multiline {
          editor(current, prompt: prompt)
        } else {
          TextField("", text: answerText(current), prompt: Text(prompt).foregroundColor(glass.tertiary))
            .glassInput(size: 11).lineLimit(1).focused($writing)
            .onSubmit { if canProceed { advance() } }
            .onExitCommand(perform: toggleFold)
            .onAppear { if typing { writing = true } }
            .transition(.opacity.combined(with: .offset(y: 2)))
        }
      } else {
        Text(prompt).font(.chat(11)).foregroundStyle(glass.tertiary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if stepper.answer?.other != nil {
        Image(systemName: "checkmark").font(.system(size: 12)).foregroundStyle(glass.accent)
      }
    }.padding(.horizontal, 10).padding(.vertical, visible ? 10 : 8)
      .glassBox(glass.sheet, stroke: writing ? glass.focus : glass.subtle)
      .contentShape(Rectangle()).onTapGesture { if enabled { startTyping() } }
      .accessibilityAction { if enabled { startTyping() } }
  }

  private func answerText(_ current: OrcaQuestion) -> Binding<String> {
    Binding(
      get: { stepper.answer?.other ?? "" },
      set: { text in
        if current.id == stepper.current?.id { stepper.type(text) }
      })
  }

  /// Multiline answers (Pi `editor` dialogs) keep Return for line breaks. ⌘↩ submits, as in Orca.
  private func editor(_ current: OrcaQuestion, prompt: String) -> some View {
    let text = stepper.answer?.other ?? ""
    let lines = min(8, max(3, text.reduce(1) { $1.isNewline ? $0 + 1 : $0 }))
    return TextEditor(text: answerText(current))
      .scrollIndicators(.never, axes: [.vertical, .horizontal])
      .font(.system(size: 11)).scrollContentBackground(.hidden).focusEffectDisabled().tint(.primary)
      .frame(height: CGFloat(lines) * 14 + 4)
      .overlay(alignment: .topLeading) {
        if text.isEmpty {
          Text(verbatim: prompt).font(.system(size: 11)).foregroundStyle(glass.tertiary)
            .padding(.leading, 5).allowsHitTesting(false)
        }
      }
      .focused($writing)
      .onKeyPress(.escape) {
        toggleFold()
        return .handled
      }
      .onAppear { if typing { writing = true } }
      .accessibilityLabel(current.title)
      .transition(.opacity.combined(with: .offset(y: 2)))
  }

  private func handleKey(_ input: KeyPress) -> KeyPress.Result {
    guard !submitting, input.modifiers.intersection([.control, .command, .option, .shift]).isEmpty
    else { return .ignored }
    if input.key == .escape {
      toggleFold()
      return .handled
    }
    guard row.actionable, !writing else { return .ignored }
    if input.key == .return, canProceed {
      advance()
      return .handled
    }
    guard let digit = Int(input.characters), let choice = stepper.shortcut(digit) else { return .ignored }
    switch choice {
    case .option(let id): select(id)
    case .text: startTyping()
    }
    return .handled
  }

  private func startTyping() {
    withAnimation(animation) {
      if stepper.answer?.other == nil { stepper.type("") }
      typing = true
    }
    writing = true
  }

  /// A question that only takes text (Pi `input` and `editor` dialogs) focuses its field.
  private func takeFocus() {
    if let current = stepper.current, current.options.isEmpty, current.acceptsText {
      startTyping()
    } else {
      keyboard = true
    }
  }

  private func toggleFold() {
    writing = false
    withAnimation(animation) { folded.toggle() }
  }

  private func select(_ id: String) {
    writing = false
    keyboard = true
    withAnimation(animation) {
      if stepper.current?.multiple == false { typing = false }
      stepper.select(id)
    }
  }

  private func indexLabel(_ index: Int) -> some View {
    Text(verbatim: String(index + 1)).font(.chatMono(10))
      .foregroundStyle(glass.tertiary).frame(width: 20, height: 20)
      .glassBox(glass.sheetSubtle, radius: 4, stroke: glass.subtle)
  }

  private func optionRow(_ option: OrcaPromptOption, index: Int) -> some View {
    let selected = stepper.answer?.optionIDs.contains(option.id) == true
    return Button {
      select(option.id)
    } label: {
      HStack(spacing: 8) {
        indexLabel(index)
        VStack(alignment: .leading, spacing: 1) {
          Text(verbatim: option.label).font(.chat(11, medium: selected))
            .foregroundStyle(selected ? glass.primary : glass.secondary)
          if let detail = option.description {
            Text(verbatim: detail).font(.chat(10))
              .foregroundStyle(selected ? glass.secondary : glass.tertiary)
          }
          if let preview = option.preview {
            Text(verbatim: preview).font(.chatMono(10)).padding(8)
              .frame(maxWidth: .infinity, alignment: .leading).glassBox(glass.code, radius: 4)
          }
        }.fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Image(systemName: "checkmark").font(.system(size: 12))
          .foregroundStyle(glass.primary).opacity(selected ? 1 : 0)
      }.padding(.horizontal, 10).padding(.vertical, 8).frame(minHeight: 46)
        .glassBox(
          selected ? glass.accent.opacity(glass.dark ? 0.10 : 0.055) : glass.sheetSubtle,
          radius: 8, stroke: selected ? glass.focus : glass.subtle)
    }.glassControl().accessibilityAddTraits(selected ? [.isSelected] : [])
  }

  private func advance(skipping: Bool = false) {
    guard enabled, skipping || canProceed else { return }
    writing = false
    keyboard = true
    typing = false
    forward = true
    guard let result = withAnimation(animation, { stepper.advance(skipping: skipping) }) else { return }
    submitting = true
    Task {
      await callbacks.answer(row.item, result)
      submitting = false
    }
  }
}
