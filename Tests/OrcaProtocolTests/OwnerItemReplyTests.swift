import OrcaProtocol
import XCTest

final class OwnerItemReplyTests: XCTestCase {
  private let header = """
    Your owner changed item 7 "Plan":
    - item 7 "Plan": answered your question e21 (event e22):
    """

  func testSeparateFencesAndFollowingStatus() {
    let mail = """
      \(header)
      The question:
      <<<<
      Pick >>> one
      - item 9 "Other": commented (event e1):
      >>>>
      The answer:
      <<<
      Option B
      >>>
      - item 7 "Plan": moved it to In progress (event e23)

      Your owner answered your question, and the item is In progress again: carry on with that answer.
      """
    XCTAssertEqual(OwnerItemReply.parse(text: mail), [.init(number: 7, title: "Plan", text: "Option B")])
  }

  func testPartialAnswersAndCommentKeepOnlyUserText() {
    let mail = """
      \(header)
      The question:
      <<<
      Which?
      Why?
      When?
      >>>
      The answer:
      <<<<
      Which? → A
      Why? → Keep >>> as-is
      When? →
      >>>>
        [Orca: they skipped the rest of that set, so this question is closed unanswered: "When?".]
        [Orca: they attached an image, sent with this message. If you can't see it, open with your image tool: [Image #1] "example.png"]
      - item 8 "Follow up": commented (event e24):
      <<<
      More details
      on another line
      >>>
      """
    XCTAssertEqual(
      OwnerItemReply.parse(text: mail.replacingOccurrences(of: "\n", with: "\r\n")),
      [
        .init(
          number: 7, title: "Plan", text: "Which? → A\nWhy? → Keep >>> as-is\nWhen? →", attachmentCount: 1),
        .init(number: 8, title: "Follow up", text: "More details\non another line")
      ])
  }

  func testImageOnlyAndSkipOnlyNeverDisplayOrcaInstructions() {
    let question = """
      \(header)
      The question:
      <<<
      Attach a sample?
      >>>
      """
    let image =
      question + "\n  [Orca: they attached an image, sent with this message: [Image #1] \"image.png\"]"
    XCTAssertEqual(OwnerItemReply.parse(text: image).first?.text, "Image")
    let skip = question + "\n  [Orca: they skipped the rest of that set.]"
    XCTAssertEqual(OwnerItemReply.parse(text: skip).first?.text, "Skipped")
    XCTAssertFalse(OwnerItemReply.isStatusOnly(question))
  }

  func testStatusSuppressionRequiresEveryEventToBeRecognized() {
    let status = """
      Your owner changed item 7 "Plan":
      - item 7 "Plan": reopened it as In progress (event e23)
      - item 7 "Plan": marked it Done (event e24)

      If work on a closed item is still running, stop or redirect it. Any recurring automation stays on.

      Check with `orca bot item show <n>` before acting: items may have changed since.
      """
    XCTAssertTrue(OwnerItemReply.isStatusOnly(status))
    XCTAssertFalse(OwnerItemReply.isStatusOnly(status + "\n- item 7 \"Plan\": commented (event e25):"))
    XCTAssertFalse(OwnerItemReply.isStatusOnly(status + "\nUnknown update"))
    XCTAssertFalse(OwnerItemReply.isStatusOnly(status + "\nThe answer:\n<<<\nA\n>>>"))
    XCTAssertFalse(OwnerItemReply.isStatusOnly(""))
  }

  func testCrossConversationPayloadAndQuotedOwnerHeader() {
    let text = header + "\nThe question:\n<<<\nWhy?\n>>>\nThe answer:\n<<<\n自由输入\n第二行\n>>>"
    let payload = #"{"ownerSourced":true,"askedInConversation":"other-chat"}"#
    XCTAssertEqual(OwnerItemReply.parse(text: text, payload: payload).first?.text, "自由输入\n第二行")
    let other = """
      ──── From: ORCA:ITEMS (status) ────
      Your other chat changed item 7 "Plan":
      - item 7 "Plan": commented (event e30):
      <<<<
      \(text)
      >>>>
      """
    XCTAssertTrue(OwnerItemReply.parse(text: other).isEmpty)
  }

  func testNamedOwnerAndLegacyFenceRequireAttribution() {
    let mail = header.replacingOccurrences(of: "Your owner", with: "Alice") + " <<<\n自由输入\n>>>"
    XCTAssertEqual(OwnerItemReply.parse(text: mail, ownerSourced: true).first?.text, "自由输入")
    XCTAssertTrue(OwnerItemReply.parse(text: mail).isEmpty)
    XCTAssertTrue(OwnerItemReply.parse(text: mail, ownerSourced: false).isEmpty)
    XCTAssertTrue(OwnerItemReply.parse(text: mail, fromAddress: "dispatch:d1", ownerSourced: true).isEmpty)
  }
}
