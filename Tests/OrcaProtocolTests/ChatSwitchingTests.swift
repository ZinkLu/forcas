import XCTest

@testable import OrcaProtocol

final class ChatSwitchingTests: XCTestCase {
  func testAStagedPickSaysWhoMadeItAndWhetherItOutranksAMessage() throws {
    let pick = try XCTUnwrap(
      OrcaStagedPick([
        "agent": "claude", "options": ["model": "claude-opus-5-6", "effort": "high"],
        "modelLabel": "Opus 5.6", "changedBy": ["via": "settings"]
      ]))
    XCTAssertEqual(pick.target.agent, "claude")
    XCTAssertEqual(pick.target.selection, OrcaChatSelection(model: "claude-opus-5-6", effort: "high"))
    XCTAssertEqual(pick.modelLabel, "Opus 5.6")
    XCTAssertTrue(pick.outranksSends)
    XCTAssertEqual(
      OrcaStagedPick(["agent": "codex", "changedBy": ["via": "composer"]])?.outranksSends, false)
    XCTAssertEqual(OrcaStagedPick(["agent": "codex", "changedBy": ["via": "later"]])?.source, nil)
    XCTAssertNil(OrcaStagedPick(["options": ["model": "x"]]))
    XCTAssertNil(OrcaStagedPick(.null))
    XCTAssertNil(OrcaStagedPick(nil))
  }

  func testAgentsKeepTheHostsOrderAndItsReasons() {
    let choices = OrcaAgentChoices([
      "agents": ["claude", "codex", "grok"], "defaultAgent": "codex",
      "newChatAgents": [
        ["agent": "codex"], ["agent": "claude"], ["agent": "claude"],
        ["agent": "grok", "unavailable": "not-installed"], ["agent": "pi", "unavailable": "too-old"],
        ["unavailable": "off"]
      ]
    ])
    XCTAssertEqual(choices.choices.map(\.id), ["codex", "claude", "grok", "pi"])
    XCTAssertEqual(choices.choices.map(\.isAvailable), [true, true, false, false])
    XCTAssertEqual(choices.choices.map(\.note), [nil, nil, "Not installed", "Update needed"])
    XCTAssertEqual(choices.defaultAgent, "codex")
    XCTAssertTrue(choices.canChoose)
    XCTAssertNil(choices.choice("cursor"))
  }

  func testRefusedDefaultAndDuplicateRowsCannotBypassHostAvailability() {
    let choices = OrcaAgentChoices([
      "defaultAgent": "claude", "unavailable": ["claude": "off"],
      "newChatAgents": [["agent": "muse"], ["agent": "muse", "unavailable": "too-old"]]
    ])
    XCTAssertTrue(choices.defaultUnavailable)
    XCTAssertEqual(choices.choice("muse")?.reason, "too-old")
  }

  func testAnOlderHostListsAgentsWithoutAChoice() {
    let choices = OrcaAgentChoices(["agents": ["claude", "codex"], "unavailable": ["codex": "off"]])
    XCTAssertFalse(choices.canChoose)
    XCTAssertEqual(choices.choices.map(\.note), [nil, "Turned off"])
  }

  func testRefusalsKeepTheHostsWords() {
    func refusal(_ reason: String) -> OrcaSwitchRefusal? {
      OrcaSwitchRefusal([
        "ok": false,
        "refusal": [
          "code": "agent_session_conflict", "message": "Claude isn’t installed on lab-1.",
          "details": ["reason": .string(reason)]
        ]
      ])
    }
    XCTAssertEqual(refusal("pickUnavailable")?.text, "Claude isn’t installed on lab-1.")
    XCTAssertEqual(refusal("pickDropsApprovals")?.text, "Claude isn’t installed on lab-1.")
    XCTAssertEqual(refusal("hostDisabled"), .hostDisabled)
    XCTAssertEqual(refusal("recordMissing"), .missing)
    XCTAssertEqual(refusal("workerTaskOpen"), .unfinishedWork)
    XCTAssertEqual(refusal("backgroundTasksRunning"), .unfinishedWork)
    XCTAssertNil(refusal("somethingElse"))
    XCTAssertNil(OrcaSwitchRefusal(["ok": true]))
    XCTAssertEqual(
      OrcaSwitchRefusal(reason: "pickUnavailable")?.text, "This Agent isn’t available on this host.")
  }

  func testARowSaysWhatTheChatMovedTo() throws {
    func row(_ value: JSONValue) -> OrcaChatSwitch? {
      OrcaChatSwitch(["presentation": "harness-switched", "harnessSwitch": value])
    }
    let agents = try XCTUnwrap(
      row([
        "fromAgent": "codex", "toAgent": "claude", "toModelLabel": "Opus 5.6",
        "changedBy": ["via": "composer"]
      ]))
    XCTAssertTrue(agents.changesAgent)
    XCTAssertEqual(agents.title, "Switched from Codex to Claude")
    XCTAssertEqual(agents.source, .composer)
    XCTAssertEqual(
      row(["fromAgent": "claude", "toAgent": "claude", "fromModel": "a", "toModelLabel": "B"])?.title,
      "Switched from a to B")
    XCTAssertEqual(row(["fromAgent": "claude", "toAgent": "claude", "toModel": "b"])?.title, "Switched to b")
    XCTAssertNil(row(["fromAgent": "claude"]))
    XCTAssertNil(
      OrcaChatSwitch(["presentation": "other", "harnessSwitch": ["fromAgent": "a", "toAgent": "b"]]))
  }

  func testNamesOrcaWritesInItsOwnWay() {
    XCTAssertEqual(
      ["claude", "codex", "opencode", "omp", "dsh", "gemini", "some-new-agent"].map(OrcaAgentName.label),
      ["Claude", "Codex", "OpenCode", "OMP", "DeepSeek Harness", "Gemini", "Some New Agent"])
  }
}
