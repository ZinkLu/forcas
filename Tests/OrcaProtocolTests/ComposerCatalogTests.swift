import XCTest

@testable import OrcaProtocol

final class ComposerCatalogTests: XCTestCase {
  private func commands(_ rows: [JSONValue], agent: String? = "claude") -> [OrcaComposerCommand] {
    OrcaComposerCommand.parse(["commands": .array(rows)], agent: agent)
  }

  private func scan(_ rows: [JSONValue], roots: [JSONValue] = []) -> [OrcaScannedSkill] {
    OrcaSkillScan(["skills": .array(rows), "roots": .array(roots)]).skills ?? []
  }

  private func trigger(_ word: String, after before: String = "") -> OrcaComposerTrigger? {
    OrcaComposerTrigger(word: word, before: before)
  }

  private func rows(_ entries: [OrcaComposerCommand], _ word: String, after before: String = "") throws
    -> [OrcaComposerCommand]
  {
    OrcaComposerCatalog.rows(entries, for: try XCTUnwrap(trigger(word, after: before)))
  }

  // MARK: - How a skill is written

  func testOnlyCodexWritesASkillWithADollarSign() {
    let row: JSONValue = ["name": "lint", "kind": "skill"]
    XCTAssertEqual(commands([row], agent: "codex").map(\.token), ["$lint"])
    for agent in ["claude", "grok", "cursor", "gemini", "opencode", nil] {
      XCTAssertEqual(commands([row], agent: agent).map(\.token), ["/lint"], agent ?? "none")
    }
    // These sessions already report the whole name.
    XCTAssertEqual(
      commands([["name": "skill:lint", "kind": "skill"]], agent: "pi").map(\.token), ["/skill:lint"])
  }

  func testAScannedSkillTakesThePrefixItsAgentExpands() {
    let files = scan([["name": "lint", "skillFilePath": "/s/lint/SKILL.md", "sourceKind": "repo"]])
    let tokens = ["codex", "claude", "pi", "omp", "aug"].map { agent in
      OrcaComposerCatalog(agent: agent, reported: [], scanned: files).entries.map(\.token)
    }
    XCTAssertEqual(tokens, [["$lint"], ["/lint"], ["/skill:lint"], ["/skill:lint"], ["/skill:lint"]])
  }

  // MARK: - Fields

  func testEveryFieldOfARowIsKept() throws {
    let all = commands([
      [
        "name": "review", "description": "Review a pull request\nin detail", "argumentHint": "<issue-url>",
        "builtin": true, "kindUnspecified": true
      ],
      ["name": "mcp__docs__find", "mcp": true, "unavailableReason": "Needs sign-in: open Settings"],
      ["name": "lint", "kind": "skill", "path": "/s/lint/SKILL.md", "kindUnspecified": true]
    ])
    XCTAssertEqual(all.map(\.name), ["review", "mcp__docs__find", "lint"])
    XCTAssertEqual(all[0].description, "Review a pull request in detail")
    XCTAssertEqual(all[0].argumentHint, "<issue-url>")
    XCTAssertTrue(all[0].isBuiltin)
    XCTAssertTrue(all[0].isUnclassified)
    XCTAssertTrue(all[1].isMCP)
    XCTAssertFalse(all[1].isAvailable)
    XCTAssertEqual(all[1].unavailableNote, "Needs sign-in")
    XCTAssertEqual(all[2].path, "/s/lint/SKILL.md")
    XCTAssertFalse(all[2].isUnclassified, "a skill is already classified")
  }

  func testAHintNeverStandsInForADescription() throws {
    let row = try XCTUnwrap(commands([["name": "goal", "argumentHint": "[text]"]]).first)
    XCTAssertNil(row.description)
    XCTAssertEqual(row.argumentHint, "[text]")
  }

  func testAnUnsafeNameIsLeftOutAndTextIsMadeSafe() {
    let all = commands([
      ["name": "two words"], ["name": "bad\u{202E}name"], ["name": ""], ["description": "no name"],
      ["name": "ok", "description": "a\u{202E}b\u{0007}\t c"], ["name": "ok"]
    ])
    XCTAssertEqual(all.map(\.name), ["ok"])
    XCTAssertEqual(all.first?.description, "ab c")
  }

  func testNotesOfRowsThatCantBePicked() {
    func note(_ reason: String) -> String? {
      OrcaComposerCommand(.command, name: "x", unavailableReason: reason).unavailableNote
    }
    XCTAssertEqual(note("Connecting…"), "Connecting…")
    XCTAssertEqual(note("Needs sign-in. Open the terminal."), "Needs sign-in")
    XCTAssertEqual(note("This server is waiting for somebody to approve it"), "Unavailable")
    XCTAssertNil(OrcaComposerCommand(.command, name: "x").unavailableNote)
  }

  func testInvocationNamesAndCopiesKeepIdentitiesSeparate() {
    let skills = scan([
      [
        "id": "a", "name": "audit", "invocationName": "audit-local", "skillFilePath": "/r/a",
        "description": "Local", "copies": [["id": "c", "skillFilePath": "/copy/a"]]
      ],
      ["id": "b", "name": "audit", "invocationName": "audit-team", "skillFilePath": "/r/b"]
    ])
    let rows = OrcaComposerCatalog(agent: "opencode2", reported: [], scanned: skills).entries
    XCTAssertEqual(rows.map(\.token), ["/audit-local", "/audit-team"])
    XCTAssertEqual(Set(rows.map(\.id)).count, 2)
    let reported = commands([["name": "audit-local", "kind": "skill", "path": "/copy/a"]])
    let merged = OrcaComposerCatalog(agent: "opencode2", reported: reported, scanned: skills)
    XCTAssertEqual(merged.entries.first?.description, "Local")
    XCTAssertEqual(merged.entries.first?.id, reported.first?.id)
    let ids = commands([
      ["id": "a", "name": "review", "kind": "skill"],
      ["id": "b", "name": "review", "kind": "skill"]
    ])
    XCTAssertEqual(Set(ids.map(\.id)).count, 2)
  }

  // MARK: - Merging

  func testAScanFillsInOnlyWhileTheChatReportsNoSkills() {
    let files = scan(
      [
        ["name": "lint", "skillFilePath": "lint/SKILL.md", "rootIndex": 0, "description": "Lint it"],
        ["name": "ship", "skillFilePath": "ship/SKILL.md", "rootIndex": 0, "description": "Ship it"]
      ], roots: ["/s/"])
    let before = OrcaComposerCatalog(agent: "claude", reported: commands([["name": "help"]]), scanned: files)
    XCTAssertEqual(before.entries.map(\.token), ["/help", "/lint", "/ship"])
    let after = OrcaComposerCatalog(
      agent: "claude", reported: commands([["name": "lint", "kind": "skill", "path": "/s/lint/SKILL.md"]]),
      scanned: files)
    XCTAssertEqual(after.entries.map(\.token), ["/lint"])
    XCTAssertEqual(after.entries.first?.description, "Lint it")
  }

  func testOneNameForACommandAndASkill() {
    let skill: JSONValue = ["name": "review", "kind": "skill"]
    func kinds(_ agent: String, _ command: JSONValue) -> [OrcaComposerCommand.Category] {
      OrcaComposerCatalog(agent: agent, reported: commands([command, skill], agent: agent)).entries.map(
        \.category)
    }
    // With one sigil, a classified command wins and an unclassified one gives way.
    XCTAssertEqual(kinds("claude", ["name": "review"]), [.command])
    XCTAssertEqual(kinds("claude", ["name": "review", "kindUnspecified": true]), [.skill])
    // Codex writes them differently, so both stay.
    XCTAssertEqual(kinds("codex", ["name": "review"]), [.command, .skill])
    XCTAssertEqual(kinds("codex", ["name": "review", "kindUnspecified": true]), [.command, .skill])
  }

  func testSkillsAreOrderedByAvailabilityThenPlaceThenName() {
    let files = scan([
      ["name": "zeta", "skillFilePath": "/r/zeta", "sourceKind": "repo"],
      ["name": "alpha", "skillFilePath": "/h/alpha", "sourceKind": "home"],
      ["name": "beta", "skillFilePath": "/r/beta", "sourceKind": "repo"],
      [
        "name": "gone", "skillFilePath": "/p/x", "sourceKind": "plugin", "pluginName": "kit",
        "directoryPath": "/p/run"
      ]
    ])
    let names = OrcaComposerCatalog(agent: "claude", reported: [], scanned: files).entries.map(\.name)
    XCTAssertEqual(names, ["beta", "zeta", "alpha", "kit:run"])
  }

  func testHistoryReplacesReportedCommandsOnlyWhenItCanOpen() {
    let reported = commands([["name": "resume"], ["name": "sessions"], ["name": "help"]])
    XCTAssertEqual(
      OrcaComposerCatalog(agent: "claude", reported: reported, resumes: true).entries.map(\.name),
      ["resume", "help"])
    XCTAssertEqual(OrcaComposerCatalog(agent: "claude", reported: reported).entries, reported)
  }

  func testAnUnchangedScanKeepsItsSnapshot() {
    let same = OrcaSkillScan(["unchanged": true, "snapshotId": "s1"])
    XCTAssertEqual(same.snapshot, "s1")
    XCTAssertNil(same.skills)
    XCTAssertEqual(OrcaSkillScan(["snapshotId": "s2", "skills": []]).skills, [])
  }

  // MARK: - The menu

  func testEveryCommandCanBeBrowsedAndSkillsAreLimitedAfterSearch() throws {
    let all = commands(
      (0..<60).map { ["name": .string("c\($0)")] }
        + (0..<520).map { ["name": .string("s\($0)"), "kind": "skill"] })
    let listed = try rows(OrcaComposerCatalog(agent: "claude", reported: all).entries, "/")
    XCTAssertEqual(listed.filter { $0.category == .command }.count, 60)
    XCTAssertEqual(listed.filter { $0.category == .skill }.count, 500)
    XCTAssertEqual(listed.first?.category, .command, "commands come before skills")
    XCTAssertEqual(try rows(all, "/s519").first?.name, "s519")
  }

  func testOMPReportsSkillsAsCommandsWithTheirInvocationPrefix() {
    let rows = commands([["name": "skill:lint", "kind": "command"], ["name": "other"]], agent: "omp")
    XCTAssertEqual(rows.map(\.category), [.skill, .command])
    XCTAssertEqual(rows.first?.token, "/skill:lint")
    XCTAssertEqual(commands([["name": "skill:lint"]], agent: "claude").first?.category, .command)
  }

  func testSearchRanksNamesBeforeDescriptions() throws {
    let all = commands([
      ["name": "explain", "description": "Review how it works"], ["name": "code-review"],
      ["name": "review-pr"],
      ["name": "review"], ["name": "r-e-v-i-e-w"], ["name": "other"]
    ])
    XCTAssertEqual(
      try rows(all, "/review").map(\.name), ["review", "review-pr", "code-review", "r-e-v-i-e-w", "explain"])
  }

  func testRowsThatCantBePickedAreSkippedAndNeverPreferred() throws {
    let all = commands([
      ["name": "deploy", "unavailableReason": "Connecting…"], ["name": "deploy-all"], ["name": "redeploy"]
    ])
    let listed = try rows(all, "/deploy")
    XCTAssertEqual(listed.map(\.name), ["deploy-all", "redeploy", "deploy"])
    XCTAssertEqual(OrcaComposerCatalog.preferred(listed, query: "deploy"), 0)
    XCTAssertEqual(OrcaComposerCatalog.step(from: 1, by: 1, in: listed), 0)
    XCTAssertEqual(OrcaComposerCatalog.step(from: 0, by: -1, in: listed), 1)
    let none = [OrcaComposerCommand(.command, name: "x", unavailableReason: "Off")]
    XCTAssertNil(OrcaComposerCatalog.preferred(none, query: ""))
    XCTAssertNil(OrcaComposerCatalog.step(from: nil, by: 1, in: none))
  }

  func testReturnPicksAnExactSkillBelowLooserCommands() throws {
    let all = commands([["name": "relint"], ["name": "lint", "kind": "skill"]])
    let listed = try rows(all, "/lint")
    XCTAssertEqual(listed.map(\.name), ["relint", "lint"])
    XCTAssertEqual(OrcaComposerCatalog.preferred(listed, query: "lint"), 1)
  }

  func testAnMCPCommandIsOfferedOnlyWhereItRuns() throws {
    let all = commands([["name": "mcp__a__b", "mcp": true], ["name": "help"]])
    XCTAssertEqual(try rows(all, "/").count, 2)
    XCTAssertEqual(try rows(all, "/", after: "please ").map(\.name), ["help"])
  }

  func testSessionsFindsResume() throws {
    let entries = OrcaComposerCatalog(agent: "claude", reported: commands([["name": "help"]]), resumes: true)
      .entries
    XCTAssertEqual(try rows(entries, "/sess").map(\.name), ["resume"])
  }

  // MARK: - When the menu opens

  func testWhatOpensTheMenu() {
    XCTAssertEqual(trigger("/")?.isLeading, true)
    XCTAssertEqual(trigger("/", after: " \n")?.isLeading, true)
    XCTAssertEqual(trigger("/li", after: "use ")?.isLeading, false)
    XCTAssertEqual(trigger("/li", after: "use ")?.query, "li")
    for word in ["$", "$lint", "$home", "$skill:lint", "$path-check"] {
      XCTAssertEqual(trigger(word)?.category, .skill, word)
    }
    for word in ["/usr/local", "$HOME", "$PATH", "$5", "$(pwd)", "$?", "$_", "$-x", "@\"a", "plain", ""] {
      XCTAssertNil(trigger(word), word)
    }
  }

  func testResumeTextNeverReachesTheAgent() {
    XCTAssertEqual(OrcaResumeText.query("/resume"), "")
    XCTAssertEqual(OrcaResumeText.query("  /Resume  scroll   jump "), "scroll jump")
    XCTAssertEqual(OrcaResumeText.query("/SESSIONS a"), "a")
    XCTAssertEqual(OrcaResumeText.query("/resume\nscroll"), "scroll")
    for draft in ["/resumes", "resume", "$resume", "please /resume", "", "/"] {
      XCTAssertNil(OrcaResumeText.query(draft), draft)
    }
  }

  // MARK: - Stream frames

  func testAFrameReplacesClearsOrLeavesTheList() {
    func update(_ frame: JSONValue) -> OrcaCommandUpdate { OrcaCommandUpdate(frame: frame, agent: "claude") }
    XCTAssertEqual(
      update(["type": "batch", "commands": [["name": "help"]]]),
      .replace([OrcaComposerCommand(.command, name: "help")]))
    XCTAssertEqual(update(["type": "batch", "commands": nil]), .replace([]))
    XCTAssertEqual(update(["type": "batch"]), .unchanged)
    XCTAssertEqual(update(["type": "batch", "commandsChanged": true]), .reread)
  }
}
