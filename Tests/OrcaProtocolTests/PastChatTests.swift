import XCTest

@testable import OrcaProtocol

final class PastChatTests: XCTestCase {
  private let workspace = "/Users/dev/forcas"

  private func host(_ features: [OrcaHostCapabilities.Feature]) -> OrcaHostCapabilities {
    OrcaHostCapabilities(status: ["capabilities": .array(features.map { .string($0.rawValue) })])
  }

  private var full: OrcaHostCapabilities {
    host([.agentHistory, .resumeHistory, .resumeCopilot, .resumeLinkedFolder, .resumeSubfolder])
  }

  private func row(
    _ agent: String = "claude", _ id: String = "p1", cwd: String? = "/Users/dev/forcas",
    _ extra: [String: JSONValue] = [:]
  ) -> JSONValue {
    var fields: [String: JSONValue] = [
      "agent": .string(agent), "sessionId": .string(id), "title": .string("Chat " + id),
      "cwd": cwd.map(JSONValue.string) ?? .null, "filePath": "/Users/dev/.agent/log.jsonl", "messageCount": 3,
      "updatedAt": "2026-12-21T18:04:00.000Z"
    ]
    fields.merge(extra) { $1 }
    return .object(fields)
  }

  private func opens(_ row: JSONValue, on capabilities: OrcaHostCapabilities? = nil) -> Bool {
    OrcaPastChat(row, workspace: workspace, capabilities: capabilities ?? full) != nil
  }

  func testWhichChatsCanBeOpenedHere() {
    XCTAssertTrue(opens(row()))
    XCTAssertFalse(opens(row(), on: host([.agentHistory])), "this host can't resume")
    for agent in ["cursor", "muse", "zcode", "future-agent"] {
      XCTAssertTrue(opens(row(agent)))
      XCTAssertFalse(opens(row(agent), on: host([.agentHistory])))
      XCTAssertTrue(
        opens(row(agent, "p", ["structuredSession": ["sessionId": "s"]]), on: host([.agentHistory])))
    }
    XCTAssertFalse(opens(row(cwd: nil)))
    XCTAssertFalse(opens(row(cwd: "/Users/dev/forcas-two")), "a similar name is another folder")
    XCTAssertFalse(opens(row("claude", "p", ["messageCount": 0])), "nothing was said")
    XCTAssertTrue(
      opens(row("claude", "p", ["messageCount": 0, "previewMessages": [["role": "user", "text": "hi"]]])))
    XCTAssertFalse(
      opens(row("claude", "p", ["messageCount": 0, "previewMessages": [["role": "tool", "text": "x"]]])))
  }

  func testACodexChatOpensFromAnyFolder() {
    XCTAssertTrue(opens(row("codex", cwd: "/elsewhere"), on: host([.agentHistory, .resumeHistory])))
    XCTAssertTrue(opens(row("antigravity", cwd: nil), on: host([.agentHistory, .resumeHistory])))
    XCTAssertFalse(opens(row("copilot", cwd: "/elsewhere"), on: host([.agentHistory, .resumeHistory])))
    XCTAssertTrue(opens(row("copilot", cwd: "/elsewhere")))
  }

  func testLinkedAndInnerFoldersNeedTheirOwnFeatures() {
    let linked = row("claude", "p", cwd: "/private/link", ["cwdAliases": ["/Users/dev/forcas/"]])
    let inner = row("claude", "p", cwd: "/Users/dev/forcas/Sources")
    let base: [OrcaHostCapabilities.Feature] = [.agentHistory, .resumeHistory]
    XCTAssertFalse(opens(linked, on: host(base)))
    XCTAssertTrue(opens(linked, on: host(base + [.resumeLinkedFolder])))
    XCTAssertFalse(opens(inner, on: host(base + [.resumeLinkedFolder])))
    XCTAssertTrue(opens(inner, on: host(base + [.resumeLinkedFolder, .resumeSubfolder])))
    XCTAssertTrue(
      opens(row("pi", "p", cwd: "/private/link", ["cwdAliases": ["/Users/dev/forcas"]]), on: host(base)))
  }

  func testGrokNeedsItsOldFileAndWSLIsAnotherSystem() {
    XCTAssertFalse(opens(row("grok")))
    XCTAssertTrue(opens(row("grok", "p", ["filePath": "/Users/dev/.grok/s1/summary.json"])))
    XCTAssertFalse(opens(row("claude", "p", ["filePath": "\\\\wsl$\\Ubuntu\\home\\dev\\log.jsonl"])))
  }

  func testAChatOrcaStillHasIsRevealed() throws {
    let past = try XCTUnwrap(
      OrcaPastChat(
        row("cursor", "p", cwd: nil, ["structuredSession": ["sessionId": "s-1", "workspaceId": "w"]]),
        workspace: workspace, capabilities: host([.agentHistory])))
    XCTAssertEqual(past.route, .reveal(session: "s-1"))
    XCTAssertFalse(past.needsPreparation)
  }

  func testRowsAreOneAgentNewestFirstWithoutTheOpenChat() throws {
    let raw = [
      row("claude", "old", ["updatedAt": "2026-12-01T00:00:00Z", "title": "Scroll jump"]),
      row("codex", "other"),
      row("claude", "new", ["updatedAt": "2026-12-20T00:00:00.500Z", "title": "Fix the scroll"]),
      row("claude", "open", ["structuredSession": ["sessionId": "s-open"]]),
      row("claude", "undated", ["updatedAt": nil, "title": "Notes"])
    ]
    let chats = raw.compactMap { OrcaPastChat($0, workspace: workspace, capabilities: full) }
    let list = OrcaPastChats(chats: chats, fingerprint: nil)
    XCTAssertEqual(
      list.rows(agent: "claude", except: "s-open").map(\.title), ["Fix the scroll", "Scroll jump", "Notes"])
    XCTAssertEqual(
      list.rows(agent: "claude", except: "s-open", matching: "SCROLL  jump").map(\.title), ["Scroll jump"])
    XCTAssertEqual(list.rows(agent: "claude").count, 4)
    XCTAssertEqual(list.rows(agent: "grok"), [])
  }

  func testOneOpenCodeStoreHoldsBothVersions() {
    let chats = [row("opencode", "a"), row("opencode2", "b")].compactMap {
      OrcaPastChat($0, workspace: workspace, capabilities: full)
    }
    XCTAssertEqual(OrcaPastChats(chats: chats, fingerprint: nil).rows(agent: "opencode").count, 2)
  }

  func testAScanSendsItsFingerprintAndKeepsTheOldListWhenUnchanged() async throws {
    let stamp = String(repeating: "a", count: 64)
    let transport = CompanionRPCFixture([
      "aiVault.listSessions": [
        ["sessions": [row()], "fingerprint": .string(stamp)],
        ["unchanged": true, "fingerprint": .string(stamp)]
      ]
    ])
    let client = try XCTUnwrap(AgentHistoryClient(transport, capabilities: full))
    let first = try await client.chats(in: workspace)
    XCTAssertEqual(first?.chats.count, 1)
    XCTAssertEqual(first?.fingerprint, stamp)
    let second = try await client.chats(in: workspace, after: first?.fingerprint)
    XCTAssertNil(second)
    let calls = await transport.calls
    XCTAssertEqual(
      calls.first?.params,
      ["limit": 200, "scopePaths": ["/Users/dev/forcas"], "scopeOnly": true, "afterFingerprint": nil])
    XCTAssertEqual(calls.last?.params["afterFingerprint"], .string(stamp))
    XCTAssertNil(AgentHistoryClient(transport, capabilities: host([.resumeHistory])))
  }

  func testHostValidatesMuseAndZCodeHistory() async throws {
    for agent in ["muse", "zcode"] {
      let transport = CompanionRPCFixture([
        "aiVault.listSessions": [["sessions": .array([row(agent)])]],
        "agentSession.create": [["ok": true, "value": ["sessionId": "new-chat"]]]
      ])
      let client = try XCTUnwrap(AgentHistoryClient(transport, capabilities: full))
      let history = try await client.chats(in: workspace)
      let past = try XCTUnwrap(history?.rows(agent: agent).first)
      try await client.resume(past, agent: agent, worktree: "id:w", session: "new-chat", operation: "op")
      let sent = await transport.calls.last?.params
      XCTAssertEqual(sent?["agent"], .string(agent))
      XCTAssertEqual(sent?["resumeFrom"], ["providerSessionId": "p1"])
    }
  }

  func testResumeNamesTheOldConversationOnce() async throws {
    let transport = CompanionRPCFixture([
      "agentSession.create": [["ok": true, "value": ["sessionId": "new-chat"]]]
    ])
    let client = try XCTUnwrap(AgentHistoryClient(transport, capabilities: full))
    let past = try XCTUnwrap(OrcaPastChat(row(), workspace: workspace, capabilities: full))
    try await client.resume(past, agent: "claude", worktree: "id:w", session: "new-chat", operation: "op-1")
    let call = await transport.calls[0]
    XCTAssertEqual(call.params["resumeFrom"], ["providerSessionId": "p1"])
    XCTAssertEqual(call.params["worktree"], "id:w")
    XCTAssertEqual(call.params["envelope"]?["clientOperationId"], "op-1")
    XCTAssertNil(call.params["forkFrom"])
    XCTAssertNil(call.params["options"])
  }

  func testABotsPastChatKeepsTheBotsPermissionOrDoesNotOpen() async throws {
    let transport = CompanionRPCFixture([
      "agentSession.create": [["ok": true, "value": ["sessionId": "n"]]]
    ])
    let past = try XCTUnwrap(OrcaPastChat(row(), workspace: workspace, capabilities: full))
    func resume(_ capabilities: OrcaHostCapabilities) async throws {
      let client = try XCTUnwrap(AgentHistoryClient(transport, capabilities: capabilities))
      try await client.resume(
        past, agent: "claude", worktree: "id:folder:f", session: "n", operation: "o", permission: .ask)
    }
    do {
      try await resume(full)
      XCTFail("it would run with the host's default")
    } catch {
      XCTAssertEqual(
        (error as? OrcaResumeFailure)?.text(agent: "claude"),
        "Update Orca on this host to open this Bot’s past chats.")
    }
    let flags = full.flags.union(["agent-session.create-options.v1"]).map(JSONValue.string)
    try await resume(OrcaHostCapabilities(status: ["capabilities": .array(flags)]))
    let calls = await transport.calls
    XCTAssertEqual(calls.map { $0.params["options"] }, [["permissionMode": "ask"]])
  }

  func testOnlyAManagedCodexHomeIsPreparedFirst() async throws {
    func past(_ home: String?) throws -> OrcaPastChat {
      try XCTUnwrap(
        OrcaPastChat(
          row("codex", "p1", ["codexHome": home.map(JSONValue.string) ?? .null]), workspace: workspace,
          capabilities: full))
    }
    XCTAssertFalse(try past(nil).needsPreparation)
    XCTAssertFalse(try past("/Users/dev/.codex").needsPreparation)
    XCTAssertTrue(try past("/Users/dev/orca/codex-runtime-home/home").needsPreparation)
    XCTAssertTrue(try past("/Users/dev/orca/codex-accounts/a1/home").needsPreparation)
    let transport = CompanionRPCFixture([
      "aiVault.prepareSessionResume": [["useRealCodexHome": true]],
      "agentSession.create": [["ok": true, "value": ["sessionId": "n"]]]
    ])
    let client = try XCTUnwrap(AgentHistoryClient(transport, capabilities: full))
    try await client.resume(
      past("/Users/dev/orca/codex-accounts/a1/home"), agent: "codex", worktree: "id:w", session: "n",
      operation: "o")
    let calls = await transport.calls
    XCTAssertEqual(calls.map(\.method), ["aiVault.prepareSessionResume", "agentSession.create"])
    XCTAssertEqual(
      calls.first?.params,
      [
        "agent": "codex", "sessionId": "p1", "filePath": "/Users/dev/.agent/log.jsonl",
        "codexHome": "/Users/dev/orca/codex-accounts/a1/home"
      ])
  }

  func testRefusals() async throws {
    func failure(_ refusal: JSONValue) async throws -> OrcaResumeFailure? {
      let transport = CompanionRPCFixture(["agentSession.create": [["ok": false, "refusal": refusal]]])
      let client = try XCTUnwrap(AgentHistoryClient(transport, capabilities: full))
      let past = try XCTUnwrap(OrcaPastChat(row(), workspace: workspace, capabilities: full))
      do {
        try await client.resume(past, agent: "claude", worktree: "id:w", session: "n", operation: "o")
        return nil
      } catch { return error as? OrcaResumeFailure }
    }
    let owned = try await failure([
      "code": "agent_session_conflict", "message": "x",
      "details": ["reason": "conversationHeldElsewhere", "owner": ["sessionId": "s-9", "workspaceId": "w"]]
    ])
    XCTAssertEqual(owned, .owned(session: "s-9"))
    XCTAssertNil(owned?.text(agent: "claude"))
    let held = try await failure([
      "code": "agent_session_conflict", "details": ["reason": "conversationHeldElsewhere"]
    ])
    XCTAssertEqual(
      held?.text(agent: "claude"), "Claude is running this chat in a terminal. Quit it there, then try again."
    )
    let unsaved = try await failure([
      "code": "agent_session_identity_required", "details": ["reason": "transcriptNotFound"]
    ])
    XCTAssertEqual(
      unsaved?.text(agent: "codex"), "Codex hasn’t saved this chat yet. Try again after it replies.")
    let unsupported = try await failure(["code": "structured_agent_session_unsupported"])
    XCTAssertEqual(
      unsupported?.text(agent: "muse"), "This host can’t open this chat with the selected agent.")
    let declined = try await failure([
      "code": "structured_agent_session_unsupported", "message": "Update Muse."
    ])
    XCTAssertEqual(declined?.text(agent: "muse"), "Update Muse.")
    let unreadable = try await failure([
      "code": "agent_session_identity_required", "details": ["reason": "transcriptUnreadable"]
    ])
    XCTAssertEqual(unreadable?.text(agent: "zcode"), "Orca couldn’t read the saved chat.")
    let other = try await failure(["code": "agent_session_conflict", "message": "internal words"])
    XCTAssertEqual(other?.text(agent: "claude"), "Couldn’t open this chat. Try again.")
  }

  func testRevealKeepsOrcasWindowAndShowsItsSentence() async throws {
    let transport = CompanionRPCFixture([
      "agentSession.reveal": [
        ["ok": true, "sessionId": "s-1"],
        ["ok": false, "refusal": ["code": "x", "message": "This chat is no longer on this host."]]
      ]
    ])
    let client = try XCTUnwrap(AgentHistoryClient(transport, capabilities: full))
    try await client.reveal("s-1")
    let call = await transport.calls[0]
    XCTAssertEqual(call.params, ["sessionId": "s-1", "navigation": "caller"])
    do {
      try await client.reveal("s-1")
      XCTFail("the host refused")
    } catch {
      XCTAssertEqual(error as? OrcaResumeFailure, .host("This chat is no longer on this host."))
    }
  }

  // MARK: - Paths on another computer

  func testPathsCompareByTheirOwnRules() {
    XCTAssertTrue(OrcaHostPath.isSame("/a//b/", "/a/b"))
    XCTAssertTrue(OrcaHostPath.isSame("/caf\u{E9}", "/cafe\u{301}"))
    XCTAssertFalse(OrcaHostPath.isSame("/A/b", "/a/b"))
    XCTAssertTrue(OrcaHostPath.isSame("C:\\Dev\\Forcas", "c:/dev/forcas/"))
    XCTAssertFalse(OrcaHostPath.isSame("/a\\b", "/a/b"), "a backslash is a letter on macOS and Linux")
    XCTAssertTrue(OrcaHostPath.contains("/", "/a"))
    XCTAssertFalse(OrcaHostPath.contains("a", "a/b"), "only a full path has an inside")
    XCTAssertEqual(OrcaHostPath.relative("/a/b/c d", to: "/a"), "b/c d")
    XCTAssertEqual(OrcaHostPath.relative("/a/", to: "/a"), "")
    XCTAssertNil(OrcaHostPath.relative("/ab", to: "/a"))
    XCTAssertNil(OrcaHostPath.relative("/a/../etc", to: "/a"))
    XCTAssertEqual(OrcaHostPath.name("/a/b/"), "b")
    XCTAssertEqual(OrcaHostPath.name("C:\\a\\b"), "b")
    XCTAssertEqual(OrcaHostPath.join("/a/", "b"), "/a/b")
    XCTAssertEqual(OrcaHostPath.join("C:\\a", "b"), "C:\\a\\b")
  }

  func testAPathThatIsBeingTypedHasAFolderAndABeginning() {
    for (path, folder, name) in [
      ("/a/b/c", "/a/b", "c"), ("/a/b/", "/a/b", ""), ("/a", "/", "a"), ("/", "/", ""), ("~/w", "~", "w"),
      ("~", "", "~"), ("C:\\Dev\\Fo", "C:\\Dev", "Fo"), ("C:\\Dev", "C:\\", "Dev"), ("/a\\b", "/", "a\\b")
    ] {
      let parts = OrcaHostPath.split(path)
      XCTAssertEqual([parts.folder, parts.name], [folder, name], path)
    }
  }

  func testWhichPathsAreFull() {
    for path in ["/", "/a", "C:\\", "d:/x", "\\\\server\\share"] {
      XCTAssertTrue(OrcaHostPath.isAbsolute(path), path)
    }
    for path in ["", "a/b", "~/a", "C:", "C:a", "\\a", "1:/x"] {
      XCTAssertFalse(OrcaHostPath.isAbsolute(path), path)
    }
  }
}
