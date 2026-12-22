import Foundation
import OrcaProtocol
import XCTest

/// Which items a `botsChanged` notice makes stale, and where a Bot's links may lead.
final class BotItemNoticeTests: XCTestCase {
  private typealias Rows = OrcaBotChange.Rows

  private func rows(_ notice: JSONValue, _ bot: String = "b") -> OrcaBotChange.Rows {
    OrcaBotChange(notice).rows(of: bot)
  }

  func testNamedItemsAreReadAloneAndOnlyForTheirBot() {
    let notice: JSONValue = [
      "type": "botsChanged", "kinds": ["items"], "botIds": ["b", "c"],
      "itemUids": ["b": ["u1", "u2"], "c": ["u9"]]
    ]
    XCTAssertEqual(rows(notice), .some(["u1", "u2"], workers: false))
    XCTAssertEqual(rows(notice, "c"), .some(["u9"], workers: false))
    XCTAssertEqual(rows(notice, "other"), .none)
  }

  func testWhateverANoticeLeavesOutWidensIt() {
    XCTAssertEqual(rows([:]), .all)
    XCTAssertEqual(rows(["botIds": ["c"]]), .none)
    XCTAssertEqual(rows(["kinds": ["items"]]), .all)
    XCTAssertEqual(rows(["kinds": ["items"], "itemUids": ["c": ["u1"]]]), .all)
    // A kind this build does not know may be about items too.
    XCTAssertEqual(rows(["kinds": ["items", "moods"], "itemUids": ["b": ["u1"]]]), .all)
    XCTAssertEqual(rows(["kinds": ["status", "chats", "lookAround"]]), .none)
  }

  func testAWorkerChangeReadsOnlyLinkedRowsWhenTheHostCanNameItems() {
    XCTAssertEqual(rows(["kinds": ["workers"]]), .all)
    XCTAssertEqual(rows(["kinds": ["workers"], "namesItems": true]), .some([], workers: true))
    XCTAssertEqual(
      rows(["kinds": ["workers", "items"], "namesItems": true, "itemUids": ["b": ["u1"]]]),
      .some(["u1"], workers: true))
  }

  func testEachKindCanNameItsOwnBots() {
    let notice: JSONValue = [
      "kinds": ["items", "workers"], "botIds": ["b", "c"], "namesItems": true,
      "kindBots": ["items": ["c"], "workers": ["b"]], "itemUids": ["c": ["u9"]]
    ]
    XCTAssertEqual(rows(notice), .some([], workers: true))
    XCTAssertEqual(rows(notice, "c"), .some(["u9"], workers: false))
    XCTAssertTrue(OrcaBotChange(notice).concerns("b", [.workers]))
    XCTAssertFalse(OrcaBotChange(notice).concerns("b", [.items]))
  }

  func testNoticesReadTogetherAddUp() {
    XCTAssertEqual(Rows.none.joined(with: .some(["a"], workers: false)), .some(["a"], workers: false))
    XCTAssertEqual(
      Rows.some(["a"], workers: false).joined(with: .some(["b"], workers: true)),
      .some(["a", "b"], workers: true))
    XCTAssertEqual(Rows.some(["a"], workers: true).joined(with: .all), .all)
  }

  func testAReaderWithoutBotsStillTellsItsItemsApart() {
    XCTAssertTrue(OrcaBotChange([:]).touches(["u1"]))
    XCTAssertTrue(OrcaBotChange(["kinds": ["items"]]).touches(["u1"]))
    XCTAssertFalse(OrcaBotChange(["kinds": ["workers"]]).touches(["u1"]))
    let named: JSONValue = ["kinds": ["items"], "botIds": ["b"], "itemUids": ["b": ["u1"]]]
    XCTAssertTrue(OrcaBotChange(named).touches(["u1", "u2"]))
    XCTAssertFalse(OrcaBotChange(named).touches(["u2"]))
    // One of the Bots did not say which.
    let partly: JSONValue = ["kinds": ["items"], "botIds": ["b", "c"], "itemUids": ["b": ["u1"]]]
    XCTAssertTrue(OrcaBotChange(partly).touches(["u2"]))
  }

  // MARK: - Links

  func testOnlyPathsInsideTheBotFolderOpenDirectly() {
    XCTAssertEqual(BotItemPath("notes/plan.md"), .inside(["notes", "plan.md"]))
    XCTAssertEqual(BotItemPath("./notes/plan.md:12"), .inside(["notes", "plan.md"]))
    XCTAssertEqual(BotItemPath("notes\\plan.md:12:3"), .inside(["notes", "plan.md"]))
    XCTAssertEqual(BotItemPath("run:me.md"), .inside(["run:me.md"]))
    for path in [
      "", ".", "../secrets", "notes/../../x", "a\\..\\b", "~root/x", "~", "C:notes", "\\share", "a\u{0}b",
      "a\nb"
    ] {
      XCTAssertEqual(BotItemPath(path), .outside, path)
    }
  }

  func testOnlyTheHostCanPlaceAnAbsolutePath() {
    XCTAssertEqual(BotItemPath("/home/me/.orca/bots/b/a.md:3"), .ask("/home/me/.orca/bots/b/a.md"))
    XCTAssertEqual(BotItemPath("~/notes.md"), .ask("~/notes.md"))
    XCTAssertEqual(BotItemPath("C:\\bots\\a.md"), .ask("C:\\bots\\a.md"))
    XCTAssertEqual(BotItemPath("/etc/../etc/passwd"), .outside)
  }

  func testAFileElsewhereOnTheHostIsNotTheBots() async throws {
    let host = CompanionRPCFixture([
      "files.resolveTerminalPath": [
        ["worktree": "folder:home", "relativePath": "notes/a.md", "exists": true, "isDirectory": false],
        ["worktree": "other", "relativePath": "a.md", "exists": true, "isDirectory": false],
        ["worktree": .null, "relativePath": .null, "exists": true, "isDirectory": false],
        ["worktree": "folder:home", "relativePath": "gone.md", "exists": false, "isDirectory": false]
      ]
    ])
    let files = OrcaFileClient(host, workspace: .init(host: "local", worktree: "folder:home"))
    let inside = try await files.locate("/bots/b/notes/a.md")
    XCTAssertEqual(inside, ["notes", "a.md"])
    let elsewhere = try await files.locate("/work/a.md")
    XCTAssertNil(elsewhere)
    let nowhere = try await files.locate("/etc/hosts")
    XCTAssertNil(nowhere)
    do {
      _ = try await files.locate("/bots/b/gone.md")
      XCTFail("A missing file can’t open")
    } catch {
      XCTAssertEqual(error as? OrcaFileProblem, .unavailable)
    }
    let params = await host.calls.first?.params
    XCTAssertEqual(params?["crossWorkspace"], true)
    XCTAssertEqual(params?["existenceOnly"], true)
    XCTAssertEqual(params?["worktree"], "folder:home")
  }

  func testTheDeepLinkOpensOneItem() {
    XCTAssertEqual(OrcaDeepLink.item(12, bot: "bot_1")?.absoluteString, "orca://bot/bot_1?botItem=12")
    XCTAssertNil(OrcaDeepLink.item(0, bot: "bot_1"))
    XCTAssertNil(OrcaDeepLink.item(1, bot: "a/b"))
    XCTAssertNil(OrcaDeepLink.item(1, bot: "access-request"))
    XCTAssertNil(OrcaDeepLink.item(1, bot: ""))
  }

  // MARK: - Problems

  func testARefusedAnswerSaysWhatHappenedToTheQuestion() {
    func problem(_ code: String, _ message: String = "") -> BotItemAnswerStatus.Problem {
      .init(OrcaRpcError.rpcError(code: code, message: message, refusal: nil))
    }
    XCTAssertEqual(problem("item_changed"), .changed)
    XCTAssertEqual(problem("item_closed"), .closed)
    XCTAssertEqual(problem("not_found"), .missing)
    XCTAssertEqual(problem("method_not_found"), .needsUpdate)
    XCTAssertEqual(problem("runtime_error", "Disk full"), .unsent("Disk full"))
    XCTAssertEqual(BotItemAnswerStatus.Problem(OrcaRpcError.timeout), .unsent(nil))
    XCTAssertEqual(problem("runtime_error", "Disk full").text(), "Disk full")
    XCTAssertEqual(BotItemAnswerStatus.Problem.changed.text(short: true), "Question changed")
    XCTAssertTrue(BotItemAnswerStatus.Problem.unsent(nil).canRetry)
    XCTAssertFalse(BotItemAnswerStatus.Problem.changed.canRetry)
    XCTAssertTrue(BotItemAnswerStatus.sending.isLocked)
    XCTAssertFalse(BotItemAnswerStatus.failed(.offline).isLocked)
  }
}
