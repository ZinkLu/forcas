import OrcaProtocol
import SwiftUI

/// What was chosen so far for the question of an item.
public struct ItemQuestionDraft: Equatable {
  public let question: BotItemQuestion
  public private(set) var picks: [BotItemPick]
  /// Which of several questions is on screen.
  public private(set) var page = 0

  public init(_ question: BotItemQuestion) {
    self.question = question
    picks = Array(repeating: BotItemPick(), count: max(1, question.decisions.count))
  }

  /// Nil when the Bot wrote plain text without options.
  public var decision: BotItemQuestion.Decision? {
    question.decisions.indices.contains(page) ? question.decisions[page] : nil
  }

  public var prompt: String { decision?.question ?? question.text }
  public var pick: BotItemPick { picks[page] }
  public var isLast: Bool { page == picks.count - 1 }
  public var canSubmit: Bool { BotItemAnswer(question, picks: picks) != nil }
  /// `1 of 2`
  public var place: String? { picks.count > 1 ? "\(page + 1) of \(picks.count)" : nil }

  public mutating func choose(_ index: Int) {
    guard let decision, decision.replies.indices.contains(index) else { return }
    if picks[page].picks.contains(index) {
      picks[page].picks.removeAll { $0 == index }
    } else if decision.multi {
      picks[page].picks = (picks[page].picks + [index]).sorted()
    } else {
      picks[page] = BotItemPick(picks: [index])
    }
  }

  /// Own words take the place of a single choice, and go along with several.
  public mutating func write(_ text: String) {
    guard text != picks[page].reply else { return }
    picks[page].reply = text
    if decision?.multi != true, text.contains(where: { !$0.isWhitespace }) { picks[page].picks = [] }
  }

  public mutating func turn(_ step: Int) { page = min(picks.count - 1, max(0, page + step)) }
}

/// The question of a Bot's item, answered where it is shown. It hands back only what was chosen.
// elyx: blocks/bot-item-detail.elyx#itemQuestion
public struct ItemQuestionForm: View {
  private let question: BotItemQuestion
  private let context: String?
  private let status: BotItemAnswerStatus?
  private let canAnswer: Bool
  private let submit: ([BotItemPick]) -> Void
  private let openOrca: () -> Void
  @State private var draft: ItemQuestionDraft
  @FocusState private var writing: Bool
  @Environment(\.glassPalette) private var glass

  /// - Parameter canAnswer: False on a host that can't tell which question an answer is for.
  public init(
    question: BotItemQuestion, context: String? = nil, status: BotItemAnswerStatus?, canAnswer: Bool,
    submit: @escaping ([BotItemPick]) -> Void, openOrca: @escaping () -> Void
  ) {
    self.question = question
    self.context = context
    self.status = status
    self.canAnswer = canAnswer
    self.submit = submit
    self.openOrca = openOrca
    _draft = State(initialValue: ItemQuestionDraft(question))
  }

  private var isLocked: Bool { status?.isLocked == true }
  private var needsOrca: Bool { !canAnswer || status?.problem == .needsUpdate }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let context {
        Text(verbatim: context).font(.chat(11)).foregroundStyle(glass.secondary)
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      }
      Text(verbatim: draft.prompt).font(.chat(12, medium: true)).foregroundStyle(glass.primary)
        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      if draft.decision?.replies.isEmpty == false || !needsOrca {
        VStack(spacing: 4) {
          ForEach(Array((draft.decision?.replies ?? []).enumerated()), id: \.offset) { index, reply in
            ItemChoice(
              number: index + 1, reply: reply, isChosen: draft.pick.picks.contains(index),
              isMulti: draft.decision?.multi == true
            ) { draft.choose(index) }
          }
          if !needsOrca { field }
        }.opacity(isLocked ? 0.55 : 1).allowsHitTesting(!isLocked && !needsOrca)
      }
      foot
    }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
      .glassBox(glass.sheet, radius: 12, stroke: glass.needsYouBorder, width: glass.increased ? 1 : 0.5)
      // The Bot can put other options under the same question. A choice from the old ones says nothing then.
      .onChange(of: question) { _, next in draft = ItemQuestionDraft(next) }
  }

  private var field: some View {
    HStack(spacing: 4) {
      DesignIcon("edit").foregroundStyle(glass.secondary)
      TextField(
        draft.decision?.replies.isEmpty == false ? "Something else…" : "Your answer",
        text: Binding(get: { draft.pick.reply }, set: { draft.write($0) }), axis: .vertical
      ).glassInput(size: 11).lineLimit(1...6).focused($writing).disabled(isLocked)
        .onSubmit(advance).onExitCommand { writing = false }
    }.padding(.horizontal, 8).padding(.vertical, 4).frame(minHeight: 28).contentShape(Rectangle())
      .glassBox(.clear, stroke: writing ? glass.borderDropSlot : glass.strong)
      .onTapGesture { writing = true }
  }

  /// Return in the field does what the main button does.
  private func advance() {
    if !draft.isLast {
      draft.turn(1)
    } else if draft.canSubmit, !isLocked {
      submit(draft.picks)
    }
  }

  private var hint: String {
    if isLocked { return "Submitting…" }
    if needsOrca { return "Update Orca to answer" }
    return status?.problem?.text(short: true) ?? ""
  }

  @ViewBuilder private var foot: some View {
    if !hint.isEmpty {
      Text(verbatim: hint).font(.chat(10))
        .foregroundStyle(status?.problem == nil ? glass.secondary : glass.primary)
        .fixedSize(horizontal: false, vertical: true)
    }
    HStack(spacing: 4) {
      Text(verbatim: draft.place ?? "").font(.chat(10)).foregroundStyle(glass.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      if draft.page > 0 {
        Button("Back") { draft.turn(-1) }.buttonStyle(ChatActionStyle(.compact)).fixedSize()
          .disabled(isLocked)
      }
      if !draft.isLast {
        Button("Next") { draft.turn(1) }
          .buttonStyle(ChatActionStyle(.compact, prominent: true)).fixedSize().disabled(isLocked)
      } else if needsOrca {
        Button("Open", action: openOrca).buttonStyle(ChatActionStyle(.compact)).fixedSize()
          .help("Open in Orca")
      } else {
        Button(status?.problem?.canRetry == true ? "Retry" : "Submit") { submit(draft.picks) }
          .buttonStyle(ChatActionStyle(.compact, prominent: true)).fixedSize()
          .disabled(isLocked || !draft.canSubmit)
      }
    }.frame(minHeight: 24)
  }
}

/// The number stays, so an answer reads the same here, in the chat and in Orca.
// elyx: blocks/bot-item-detail.elyx#itemChoice
private struct ItemChoice: View {
  let number: Int
  let reply: BotItemQuestion.Reply
  let isChosen: Bool
  let isMulti: Bool
  let choose: () -> Void
  @State private var hovered = false
  @Environment(\.glassPalette) private var glass

  private var detail: String? {
    let parts = [reply.recommended ? "Recommended" : nil, reply.detail].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  var body: some View {
    Button(action: choose) {
      HStack(spacing: 4) {
        Group {
          if isChosen {
            DesignIcon("check").foregroundStyle(glass.primary)
          } else {
            Text(verbatim: "\(number)").font(.chat(10, medium: true)).monospacedDigit()
              .foregroundStyle(glass.secondary)
          }
        }.frame(width: 12, height: 16)
        VStack(alignment: .leading, spacing: 0) {
          Text(verbatim: reply.label).font(.chat(11, medium: true)).foregroundStyle(glass.primary)
          if let detail {
            Text(verbatim: detail).font(.chat(10)).foregroundStyle(glass.secondary)
          }
        }.fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
      }.padding(.horizontal, 8).padding(.vertical, 4).frame(minHeight: 40)
        .contentShape(Rectangle())
        .glassBox(
          isChosen ? glass.accentPrimarySoft : hovered ? glass.hover : .clear,
          stroke: isChosen ? glass.accentPrimaryBorder : glass.strong, width: isChosen ? 1 : 0.5)
    }.glassControl().onHover { hovered = $0 }
      .help([reply.label, detail].compactMap { $0 }.joined(separator: "\n"))
      .accessibilityAddTraits(isChosen ? .isSelected : [])
      .accessibilityHint(isMulti ? "Several can be chosen" : "")
  }
}
