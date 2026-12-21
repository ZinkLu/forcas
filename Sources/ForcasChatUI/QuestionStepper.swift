import Foundation
import OrcaProtocol

public struct QuestionStepper: Equatable, Sendable {
  public let questions: [OrcaQuestion]
  public private(set) var index = 0
  public private(set) var answers: [OrcaQuestionAnswer]
  public var current: OrcaQuestion? { questions.indices.contains(index) ? questions[index] : nil }
  public var answer: OrcaQuestionAnswer? { answers.indices.contains(index) ? answers[index] : nil }
  public var last: Bool { index == questions.count - 1 }
  public var canSubmit: Bool { OrcaQuestionAnswer.valid(answers, for: questions) }
  public var canAdvance: Bool {
    guard let current, let answer else { return false }
    return last ? canSubmit : answer.valid(for: current)
  }
  public init(_ questions: [OrcaQuestion]) {
    self.questions = questions
    answers = questions.map {
      .init(
        questionID: $0.id,
        other: $0.acceptsText && (!$0.initialText.isEmpty || ($0.options.isEmpty && $0.allowEmpty))
          ? $0.initialText : nil)
    }
  }

  public mutating func select(_ id: String) {
    guard let current, current.options.contains(where: { $0.id == id }) else { return }
    if current.multiple {
      if answers[index].optionIDs.contains(id) {
        answers[index].optionIDs.removeAll { $0 == id }
      } else {
        let selected = Set(answers[index].optionIDs + [id])
        answers[index].optionIDs = current.options.map(\.id).filter { selected.contains($0) }
      }
    } else {
      answers[index].optionIDs = [id]
      answers[index].other = nil
    }
  }

  public mutating func type(_ text: String) {
    guard let current, current.acceptsText else { return }
    if !current.multiple { answers[index].optionIDs = [] }
    answers[index].other = text.isEmpty && !current.allowEmpty ? nil : text
  }

  public enum Shortcut: Equatable, Sendable {
    case option(String)
    case text
  }
  public func shortcut(_ digit: Int) -> Shortcut? {
    guard let current, (1...9).contains(digit) else { return nil }
    if current.options.indices.contains(digit - 1) { return .option(current.options[digit - 1].id) }
    return current.acceptsText && digit == current.options.count + 1 ? .text : nil
  }

  @discardableResult
  public mutating func advance(skipping: Bool = false) -> [OrcaQuestionAnswer]? {
    if skipping {
      guard let current, current.skippable else { return nil }
      answers[index] = .init(questionID: current.id)
    }
    guard canAdvance else { return nil }
    if last { return answers }
    index += 1
    return nil
  }
  public mutating func back() { index = max(0, index - 1) }
}
