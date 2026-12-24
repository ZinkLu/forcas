import OrcaProtocol
import XCTest

final class VisualPageTests: XCTestCase {
  func testEveryAnswerOfTheHostHasItsOwnState() {
    XCTAssertEqual(OrcaVisualPage(["ok": true, "html": "<p>Plot</p>"]), .page("<p>Plot</p>"))
    for reason in ["not_found", "not_a_file", "outside_folder", "session_not_found"] {
      XCTAssertEqual(OrcaVisualPage(["ok": false, "error": .string(reason)]), .missing, reason)
    }
    XCTAssertEqual(OrcaVisualPage(["ok": false, "error": "too_large"]), .tooLarge)
    XCTAssertEqual(OrcaVisualPage(["ok": false, "error": "not_text"]), .failed)
    XCTAssertEqual(OrcaVisualPage(["ok": true]), .failed)
    XCTAssertEqual(OrcaVisualPage(nil), .failed)
  }

  func testAHostThatSendsTooMuchIsNotShown() {
    let most = String(repeating: "a", count: OrcaVisualPage.limit)
    XCTAssertEqual(OrcaVisualPage(["ok": true, "html": .string(most)]).html, most)
    XCTAssertEqual(OrcaVisualPage(["ok": true, "html": .string(most + "a")]), .tooLarge)
  }
}
