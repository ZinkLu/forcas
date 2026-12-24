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
    XCTAssertEqual(display.body, " Check punctuation.")
    XCTAssertEqual(display.prefix + display.body, draft)
    XCTAssertEqual(display.removing(0), "$review  Check punctuation.")
    XCTAssertEqual(display.removing(1), escaped + " Check punctuation.")
    for text in ["$", "@look", "$(test) run", "@\"incomplete path", "one @two ", "@file\nend"] {
      XCTAssertEqual(ChatReferences(text).body, text)
    }
    XCTAssertEqual(ChatReferences("@foo\n$bar\ntext", editing: false).parts.count, 2)
    XCTAssertEqual(ChatReferences("$review", editing: false).body, "")
  }

  func testMarkdownTablesAndEscapedDelimiters() {
    let input = "# Title\n\n|left|right|\n|:---|---:|\n|a\\|b|c|\n\n- [x] Done\n> Note"
    XCTAssertEqual(
      ChatMarkdown.parse(input),
      [
        .heading(1, "Title"),
        .table(["left", "right"], [.leading, .trailing], [["a|b", "c"]]), .list("☑", "Done"), .quote("Note")
      ])
  }
  func testVisualDirectiveGrammarAndFenceIsolation() {
    let directive = "::orca-visual{file=\"a.html\" title=\" Chart \"}"
    XCTAssertEqual(
      ChatMarkdown.directive("  " + directive + " \r\n"), .visual(file: "a.html", title: "Chart"))
    XCTAssertNil(ChatMarkdown.directive("    " + directive))
    XCTAssertNil(ChatMarkdown.directive("x " + directive))
    XCTAssertNil(ChatMarkdown.directive("::orca-visual{file=\"valid.html\" file=\"two.html\"}"))
    XCTAssertNil(ChatMarkdown.directive("::orca-visual{file=\"a.html\"title=\"Chart\"}"))
    XCTAssertEqual(
      ChatMarkdown.parse("```txt\n" + directive + "\n```"), [.code(language: "txt", text: directive)])
    XCTAssertEqual(ChatMarkdown.parse(directive, assistant: false), [.prose(directive)])
    XCTAssertEqual(ChatMarkdown.parse("Hello\n::orca-vis", streaming: true), [.prose("Hello")])
    XCTAssertEqual(ChatMarkdown.parse("Hello\n::orca-vis"), [.prose("Hello\n::orca-vis")])
    for bad in [
      "../a.html", "a..html", "a/ok.html", "NUL.html", "com0.HTML", "Lpt7.x.html", "name.txt", "🤔.html"
    ] {
      XCTAssertFalse(ChatMarkdown.validVisualFile(bad))
    }
    let repeated = Array(repeating: directive, count: 10).joined(separator: "\n")
    XCTAssertEqual(
      ChatMarkdown.parse(repeated).filter { if case .visual = $0 { true } else { false } }.count, 8)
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
    XCTAssertEqual(try XCTUnwrap(ComposerToken("/")).filter(many).count, 50)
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
  }
}
