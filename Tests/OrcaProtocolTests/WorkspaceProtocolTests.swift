import Foundation
import OrcaProtocol
import XCTest

final class WorkspaceProtocolTests: XCTestCase {
  func testTerminalFrameMatchesOrcaWordOrderAndRejectsInvalidFrames() {
    let packet = TerminalFrame(
      opcode: .input, streamID: 0x01020304, sequence: 0x11223344_A1B2C3D4,
      payload: Data("终".utf8))
    let expected = Data([
      0x74, 1, 7, 0, 4, 3, 2, 1, 0x44, 0x33, 0x22, 0x11, 0xD4, 0xC3, 0xB2, 0xA1, 0xe7, 0xbb, 0x88
    ])
    XCTAssertEqual(packet.encoded, expected)
    XCTAssertEqual(TerminalFrame(decoding: expected), packet)
    let sliced = (Data([0xFF]) + expected).dropFirst()
    XCTAssertEqual(TerminalFrame(decoding: sliced), packet)
    for index in [0, 1, 2] {
      var invalid = expected
      invalid[index] = 0xFF
      XCTAssertNil(TerminalFrame(decoding: invalid))
    }
    XCTAssertNil(TerminalFrame(decoding: expected.prefix(15)))
    XCTAssertNil(TerminalViewport(["cols": 1, "rows": 700]))
    XCTAssertNil(TerminalViewport(["cols": 0, "rows": 24]))
    XCTAssertNil(TerminalViewport(["cols": true, "rows": 24]))
    XCTAssertEqual(TerminalViewport(columns: -1, rows: Int.max).rows, 500)
  }

  func testCatalogUsesHostScopedWorkspaceKeysAndStructuredSessionsOnly() throws {
    let local: JSONValue = [
      "worktreeId": "tree", "repoId": "repo", "hostId": "local", "displayName": "Docs",
      "agents": [
        ["orcaSessionId": "same", "address": "orca_session_id:same", "hasLivePty": true],
        ["orcaSessionId": "another", "address": "term:other"],
        ["orcaSessionId": "valid", "address": "orca_session_id:valid", "conversationName": "Design"],
        ["orcaSessionId": "valid", "address": "orca_session_id:valid"]
      ]
    ]
    let remote: JSONValue = [
      "worktreeId": "tree", "repoId": "repo", "hostId": "ssh:1", "path": "/Users/unused"
    ]
    let folder: JSONValue = [
      "worktreeId": "folder:w", "workspaceKind": "folder-workspace", "hostId": "local"
    ]
    let otherFolder: JSONValue = [
      "worktreeId": "folder:w", "workspaceKind": "folder-workspace", "hostId": "ssh:1"
    ]
    let data = WorkspaceCatalog(
      projects: [
        "projects": [
          ["id": "d", "displayName": "Design", "sourceRepoIds": ["repo"]],
          ["id": "e", "displayName": "Empty"]
        ]
      ],
      processes: ["worktrees": [local, remote, local, folder, otherFolder], "truncated": true]
    )
    XCTAssertTrue(data.truncated)
    XCTAssertEqual(data.workspaces.count, 4)
    XCTAssertEqual(data.projects.map(\.workspaces.count), [2, 0])
    let first = try XCTUnwrap(data.projects.first?.workspaces.first)
    XCTAssertEqual(first.sessions.map(\.id), ["valid"])
    XCTAssertEqual(first.sessions.first?.displayTitle, "Design")
    let tabs: JSONValue = [
      "worktree": "tree",
      "tabs": [
        ["type": "terminal", "sessionId": "unrelated"],
        ["type": "agent-session", "sessionId": "empty", "title": "New Chat"],
        ["type": "agent-session", "sessionId": "empty"]
      ]
    ]
    XCTAssertEqual(first.structuredChats(in: tabs).map(\.id), ["empty"])
    XCTAssertTrue(try XCTUnwrap(OrcaWorkspace(remote)).structuredChats(in: tabs).isEmpty)
    XCTAssertTrue(first.structuredChats(in: ["worktree": "other", "tabs": tabs["tabs"] ?? []]).isEmpty)
    let bot = OrcaBot(id: "bot", name: "Test", agent: "test", folderWorkspaceId: "w", hostId: "ssh:1")
    XCTAssertEqual(data.workspace(for: bot)?.id, .init(host: "ssh:1", worktree: "folder:w"))
    let missing = OrcaBot(id: "bot", name: "Test", agent: "test", folderWorkspaceId: "w", hostId: "absent")
    XCTAssertNil(data.workspace(for: missing))
    let fallback = WorkspaceCatalog(projects: nil, processes: ["worktrees": [remote]])
    XCTAssertEqual(fallback.projects.first?.workspaces.first?.id.host, "ssh:1")
  }

  func testTerminalIdentityRequiresIncarnationAndCorrectWorkspace() throws {
    let item = try XCTUnwrap(
      OrcaTerminal([
        "handle": "h", "ptyId": "p", "executionHostId": "local", "worktreeId": "w", "connected": true,
        "writable": true
      ]))
    XCTAssertTrue(item.writable)
    XCTAssertTrue(item.isSameProcess(as: item))
    for (host, tree, process) in [("remote", "w", "p"), ("local", "x", "p"), ("local", "w", "x")] {
      let next = try XCTUnwrap(
        OrcaTerminal([
          "handle": "h", "ptyId": .string(process), "executionHostId": .string(host),
          "worktreeId": .string(tree)
        ]))
      XCTAssertFalse(item.isSameProcess(as: next))
      XCTAssertFalse(next.connected)
      XCTAssertFalse(next.writable)
    }
    XCTAssertNil(OrcaTerminal(["handle": "h", "worktreeId": "w", "orphaned": true]))
  }

  func testATerminalStaysTheSameProcessWithoutItsTab() throws {
    var raw: [String: JSONValue] = [
      "handle": "h", "ptyId": "p", "incarnationId": "i", "executionHostId": "local", "worktreeId": "w",
      "connected": true, "writable": true, "tabId": "tab", "leafId": "leaf"
    ]
    let tabbed = try XCTUnwrap(OrcaTerminal(.object(raw)))
    XCTAssertEqual(tabbed.paneKey, "tab:leaf")
    raw["orphaned"] = true
    raw["tabId"] = "pty:p"
    raw["leafId"] = "pty:p"
    let orphan = try XCTUnwrap(OrcaTerminal(.object(raw)))
    XCTAssertNil(orphan.paneKey, "`pty:` names no tab")
    XCTAssertTrue(orphan.isSameProcess(as: tabbed))
    XCTAssertTrue(tabbed.isSameProcess(as: orphan))
    raw["recordedPaneKey"] = "tab:leaf"
    let recorded = try XCTUnwrap(OrcaTerminal(.object(raw)))
    XCTAssertEqual(recorded.paneKey, tabbed.paneKey)
    XCTAssertTrue(recorded.isSameProcess(as: tabbed))
    raw["recordedPaneKey"] = "tab:other"
    let elsewhere = try XCTUnwrap(OrcaTerminal(.object(raw)))
    XCTAssertFalse(elsewhere.isSameProcess(as: tabbed))
    raw["recordedPaneKey"] = nil
    raw["incarnationId"] = "next"
    let next = try XCTUnwrap(OrcaTerminal(.object(raw)))
    XCTAssertFalse(next.isSameProcess(as: tabbed))
  }
}
