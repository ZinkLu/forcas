import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import ForcasChatUI

/// The form that answers a Bot's item.
@MainActor
final class ItemQuestionTests: XCTestCase {
  private typealias Decision = BotItemQuestion.Decision
  private typealias Reply = BotItemQuestion.Reply

  private func question(_ decisions: [Decision], text: String = "All of it") -> BotItemQuestion {
    BotItemQuestion(eventId: "e1", text: text, decisions: decisions)
  }

  private let replies = [Reply(label: "Now", recommended: true), Reply(label: "Friday", detail: "Together")]

  func testNothingIsChosenForThePerson() {
    var draft = ItemQuestionDraft(question([Decision(question: "When?", replies: replies)]))
    XCTAssertEqual(draft.prompt, "When?", "the text repeats every option")
    XCTAssertEqual(draft.pick, BotItemPick())
    XCTAssertFalse(draft.canSubmit)
    draft.choose(1)
    XCTAssertEqual(draft.pick.picks, [1])
    XCTAssertTrue(draft.canSubmit)
    draft.choose(0)
    XCTAssertEqual(draft.pick.picks, [0], "one answer")
    draft.choose(0)
    XCTAssertFalse(draft.canSubmit)
    draft.choose(7)
    XCTAssertEqual(draft.pick.picks, [])
  }

  func testOwnWordsReplaceASingleChoiceAndJoinSeveral() {
    var one = ItemQuestionDraft(question([Decision(question: "When?", replies: replies)]))
    one.choose(0)
    one.write("  ")
    XCTAssertEqual(one.pick.picks, [0])
    one.write("Monday")
    XCTAssertEqual(one.pick, BotItemPick(reply: "Monday"))
    one.choose(1)
    XCTAssertEqual(one.pick, BotItemPick(picks: [1]))

    var several = ItemQuestionDraft(question([Decision(question: "What?", replies: replies, multi: true)]))
    several.choose(1)
    several.choose(0)
    several.write("Docs")
    XCTAssertEqual(several.pick, BotItemPick(picks: [0, 1], reply: "Docs"))
  }

  func testSeveralQuestionsTakeTurns() {
    var draft = ItemQuestionDraft(
      question([
        Decision(question: "When?", replies: replies), Decision(question: "Where?", replies: replies)
      ]))
    XCTAssertEqual(draft.place, "1 of 2")
    XCTAssertFalse(draft.isLast)
    draft.turn(-1)
    XCTAssertEqual(draft.page, 0)
    draft.choose(0)
    draft.turn(1)
    draft.turn(1)
    XCTAssertEqual(draft.prompt, "Where?")
    XCTAssertTrue(draft.isLast)
    XCTAssertTrue(draft.canSubmit, "a question may be left out")
    XCTAssertEqual(draft.picks, [BotItemPick(picks: [0]), BotItemPick()])
  }

  func testPlainTextTakesPlainWords() {
    var draft = ItemQuestionDraft(question([], text: "Which name?"))
    XCTAssertNil(draft.decision)
    XCTAssertEqual(draft.prompt, "Which name?")
    draft.choose(0)
    XCTAssertFalse(draft.canSubmit)
    draft.write("Forcas")
    XCTAssertTrue(draft.canSubmit)
  }

  func testTheFormFitsTheDrawerInEveryState() {
    let ask = question([Decision(question: "Which changes go out today?", replies: replies)])
    let states: [(BotItemAnswerStatus?, Bool)] = [
      (nil, true), (.sending, true), (.failed(.changed), true), (.failed(.unsent(nil)), true),
      (.failed(.needsUpdate), true), (nil, false)
    ]
    for (status, canAnswer) in states {
      let form = ItemQuestionForm(
        question: ask, status: status, canAnswer: canAnswer, submit: { _ in }, openOrca: {})
      let host = NSHostingView(rootView: form.frame(width: 192))
      XCTAssertEqual(host.fittingSize.width, 192, accuracy: 0.5)
      // Two choices of 40 pt, the prompt and the buttons.
      XCTAssertGreaterThan(host.fittingSize.height, 130)
      XCTAssertLessThan(host.fittingSize.height, 240)
    }
  }

  func testLongContextAndRecommendedChoiceGrowInsteadOfTruncating() {
    let context = String(repeating: "改动摘要与审批说明。\n", count: 6)
    let label = String(repeating: "Review and merge the branch. ", count: 4)
    let detail = String(repeating: "审批通过后归档实验记录并清理工作树。", count: 6)
    for canAnswer in [false, true] {
      for width: CGFloat in [208, 360] {
        func height(_ context: String?, _ label: String, _ detail: String) -> CGFloat {
          let choice = Reply(label: label, detail: detail, recommended: true)
          let ask = question([
            Decision(question: "How should we proceed?", replies: [choice]), Decision(question: "Notes?")
          ])
          let form = ItemQuestionForm(
            question: ask, context: context, status: nil, canAnswer: canAnswer, submit: { _ in },
            openOrca: {})
          let host = NSHostingView(rootView: form.padding(.horizontal, 8).frame(width: width))
          return host.fittingSize.height
        }
        let short = height(nil, "Merge", "After approval")
        let withLabel = height(nil, label, "After approval")
        let withDetail = height(nil, label, detail)
        XCTAssertGreaterThan(withLabel, short + 12)
        XCTAssertGreaterThan(withDetail, withLabel + 24)
        XCTAssertGreaterThan(height(context, label, detail), withDetail + 60)
      }
    }
  }
}
