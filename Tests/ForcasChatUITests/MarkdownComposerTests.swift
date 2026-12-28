import OrcaProtocol
import XCTest

@testable import ForcasChatUI

final class MarkdownComposerTests: XCTestCase {
  func testReferencesPreserveDraftWhitespaceAndEscapedFileNames() throws {
    let file = try XCTUnwrap(ComposerToken("@temp"))
    let escaped = file.inserting(.init(.file, name: "Docs/Week \"one\".md"))
    let draft = escaped + "$review  Check punctuation."
    let display = ChatReferences(draft)
    XCTAssertEqual(display.parts.map(\.title), ["@Docs/Week \"one\".md", "$review"])
    XCTAssertEqual(display.parts.map(\.skill), [false, true])
    XCTAssertEqual(display.body, " Check punctuation.")
    for text in ["$", "$(test) run", "@\"incomplete path", "one @two "] {
      XCTAssertEqual(ChatReferences(text).body, text)
    }
    XCTAssertEqual(ChatReferences("@foo\n$bar\ntext").parts.count, 2)
    XCTAssertEqual(ChatReferences("$review").body, "")
    XCTAssertEqual(ChatReferences("@look").parts.map(\.title), ["@look"])
  }

  func testVisualDirectiveGrammarAndFenceIsolation() {
    let directive = "::orca-visual{file=\"a.html\" title=\" Chart \"}"
    XCTAssertEqual(
      ChatMarkdown.directive("  " + directive + " \r\n"), .visual(file: "a.html", title: "Chart"))
    XCTAssertNil(ChatMarkdown.directive("    " + directive))
    XCTAssertNil(ChatMarkdown.directive("x " + directive))
    XCTAssertNil(ChatMarkdown.directive("::orca-visual{file=\"valid.html\" file=\"two.html\"}"))
    XCTAssertNil(ChatMarkdown.directive("::orca-visual{file=\"a.html\"title=\"Chart\"}"))
    XCTAssertEqual(ChatMarkdown.mountedCount("```txt\n" + directive + "\n```"), 0)
    XCTAssertEqual(ChatMarkdown.idea("::orca-idea{text=\" Try this \"}"), "Try this")
    XCTAssertNil(ChatMarkdown.idea("::orca-idea{text=\"   \"}"))
    for bad in [
      "../a.html", "a..html", "a/ok.html", "NUL.html", "com0.HTML", "Lpt7.x.html", "name.txt", "🤔.html"
    ] {
      XCTAssertFalse(ChatMarkdown.validVisualFile(bad))
    }
    let repeated = Array(repeating: directive, count: 10).joined(separator: "\n")
    XCTAssertEqual(ChatMarkdown.mountedCount(repeated), 8)
    XCTAssertEqual(
      ChatMarkdown.directive("::orca-webhook{hook=\"wh_1234567890AbCdEf\"}"), .webhook("wh_1234567890AbCdEf"))
    XCTAssertNil(ChatMarkdown.directive("::orca-webhook{hook=\"wh_too-short\"}"))
  }
  func testComposerBoundaryAndSkills() throws {
    let token = try XCTUnwrap(ComposerToken("Apply $rev"))
    let skill = OrcaComposerCommand(.skill, name: "review", path: "/lib/review")
    XCTAssertEqual(token.filter([skill, .init(.file, name: "review")]), [skill])
    XCTAssertEqual(token.inserting(skill), "Apply $review ")
    XCTAssertEqual(ComposerToken("look /tmp")?.isLeading, false)
    XCTAssertNil(ComposerToken("look /tmp/x"))
    XCTAssertNil(ComposerToken("/usr/local"))
    XCTAssertNil(ComposerToken("echo $HOME"))
    XCTAssertNil(ComposerToken("a@b.com"))
    XCTAssertNil(ComposerToken("@done "))
    XCTAssertEqual(
      ComposerToken("@src")?.inserting(.init(.file, name: "src/My View.swift")), "@\"src/My View.swift\" ")
    XCTAssertEqual(ComposerToken("/co")?.category, .command)
  }
  func testASlashListsSkillsAndWritesThemAsTheAgentReadsThem() throws {
    let token = try XCTUnwrap(ComposerToken("/rev"))
    XCTAssertTrue(token.isLeading)
    for (agent, written) in [("codex", "$review "), ("claude", "/review "), ("pi", "/skill:review ")] {
      let name = agent == "pi" ? "skill:review" : "review"
      let reported: JSONValue = ["commands": [["name": .string(name), "kind": "skill"]]]
      let rows = token.filter(OrcaComposerCommand.parse(reported, agent: agent))
      XCTAssertEqual(rows.map { token.inserting($0) }, [written], agent)
    }
    let many = (0..<60).map { OrcaComposerCommand(.command, name: "c\($0)") }
    XCTAssertEqual(try XCTUnwrap(ComposerToken("/")).filter(many), many)
  }
  func testComposerDeliveryRequiresSeparateCapabilities() {
    var state = ChatComposerState()
    state.canSend = true
    XCTAssertEqual(state.delivery(command: false), .message)
    state.working = true
    XCTAssertNil(state.delivery(command: false))
    state.canQueue = true
    state.offersQueue = true
    XCTAssertEqual(state.delivery(command: false), .queue)
    state.offersSteer = true
    XCTAssertNil(state.delivery(command: false))
    state.canSteer = true
    XCTAssertEqual(state.delivery(command: false), .steer)
    XCTAssertEqual(state.delivery(command: true), .queue)
    state.primaryDelivery = .queue
    XCTAssertEqual(state.delivery(command: false), .queue)
    XCTAssertEqual(state.delivery(command: true), .steer)
    state.canSteer = false
    XCTAssertNil(state.delivery(command: true))
    state.offersSteer = false
    XCTAssertEqual(state.delivery(command: false), .queue)
  }
}
