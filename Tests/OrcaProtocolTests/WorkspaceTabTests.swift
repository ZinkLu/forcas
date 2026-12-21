import Foundation
import OrcaProtocol
import XCTest

final class WorkspaceTabTests: XCTestCase {
  private func terminal(
    _ handle: String, pane: String = "one", tree: String = "tree",
    host: String = "local", incarnation: String = "epoch"
  ) throws -> OrcaTerminal {
    try XCTUnwrap(
      OrcaTerminal([
        "handle": .string(handle), "tabId": "shell", "leafId": .string(pane),
        "executionHostId": .string(host), "worktreeId": .string(tree), "title": "Same",
        "connected": true, "writable": true, "ptyId": .string("pty-" + handle),
        "incarnationId": .string(incarnation)
      ]))
  }

  func testMixedTabsRespectOrderAndCollapseAgentAndPTYProjections() throws {
    let workspace = try XCTUnwrap(OrcaWorkspace(["worktreeId": "tree", "hostId": "local"]))
    let snapshot: JSONValue = [
      "worktree": "tree", "activeTabId": "surface2",
      "tabs": [
        ["type": "agent-session", "id": "chat", "sessionId": "a", "title": "Same", "agent": "opencode"],
        ["type": "file", "id": "irrelevant"],
        [
          "type": "terminal", "id": "surface2", "parentTabId": "shell", "leafId": "two",
          "terminal": "h2", "ptyId": "pty-h2", "incarnationId": "epoch", "viewMode": "chat"
        ],
        [
          "type": "terminal", "id": "surface1", "parentTabId": "shell", "leafId": "one",
          "terminal": "h1", "status": "ready", "customTitle": "Manual name"
        ],
        ["type": "agent-session", "id": "duplicate", "sessionId": "a"],
        ["type": "agent-session", "id": "conflicting", "sessionId": "pty-transcript"]
      ]
    ]
    let listing: JSONValue = [
      "agents": [
        [
          "kind": "terminal", "worktreeId": "tree", "paneKey": "shell:one", "agent": "claude",
          "orcaSessionId": "pty-transcript"
        ],
        ["kind": "terminal", "worktreeId": "tree", "paneKey": "shell:two", "agent": "claude"],
        ["kind": "chat", "worktreeId": "tree", "title": "Agent", "orcaSessionId": "a"],
        ["kind": "chat", "worktreeId": "tree", "title": "Sleeping", "orcaSessionId": "b"],
        ["kind": "terminal", "worktreeId": "tree", "hostId": "other", "paneKey": "shell:bad"]
      ]
    ]
    let rows = workspace.tabs(
      snapshot: snapshot, agents: listing,
      terminals: [
        try terminal("h1"), try terminal("h2", pane: "two"), try terminal("h3", tree: "other"),
        try terminal("h1", host: "other")
      ])
    XCTAssertEqual(rows.map(\.id), [.chat("a"), .pane("shell:two"), .pane("shell:one"), .chat("b")])
    XCTAssertEqual(rows.compactMap(\.chat).map(\.id), ["a", "b"])
    XCTAssertEqual(rows.compactMap(\.terminal).map(\.id), ["h2", "h1"])
    XCTAssertEqual(rows.map(\.isActive), [false, true, false, false])
    XCTAssertEqual(rows[0].title, "Same")
    XCTAssertEqual(rows[0].agent, "opencode")
    XCTAssertEqual(rows[2].title, "Manual name")
    XCTAssertEqual(rows[2].agent, "claude")
  }

  func testDisconnectedOrReusedSurfaceDoesNotAttachAnotherTerminal() throws {
    let tree = try XCTUnwrap(OrcaWorkspace(["worktreeId": "tree", "hostId": "local"]))
    for (status, id, pty, epoch) in [
      ("pending-handle", "h1", "pty-h1", "epoch"), ("ready", "invalid", "pty-h1", "epoch"),
      ("ready", "h1", "old", "epoch"), ("ready", "h1", "pty-h1", "old")
    ] {
      let snapshot: JSONValue = [
        "worktree": "tree",
        "tabs": [
          [
            "type": "terminal", "id": "screen", "parentTabId": "shell", "leafId": "one",
            "status": .string(status), "terminal": .string(id), "ptyId": .string(pty),
            "incarnationId": .string(epoch)
          ],
          ["type": "agent-session", "sessionId": "empty", "title": "New chat"]
        ]
      ]
      let rows = tree.tabs(
        snapshot: snapshot, agents: nil,
        terminals: [
          try terminal("h1"), try terminal("h2", pane: "two")
        ])
      XCTAssertEqual(rows.map(\.id), [.pane("shell:one"), .chat("empty"), .pane("shell:two")])
      XCTAssertTrue(rows[0].isTerminal)
      XCTAssertNil(rows[0].terminal)
      XCTAssertNil(rows[1].terminal)
      XCTAssertEqual(rows[2].terminal?.id, "h2")
    }
    let first = try terminal("h1")
    XCTAssertFalse(first.isSameProcess(as: try terminal("h1", pane: "two")))
    XCTAssertFalse(first.isSameProcess(as: try terminal("h1", incarnation: "next")))
  }

  func testWrongTreeCannotSupplySessionsAndHeadlessPaneMatchesWithoutSessionID() throws {
    let tree = try XCTUnwrap(OrcaWorkspace(["worktreeId": "tree", "hostId": "local"]))
    let unmatched: JSONValue = [
      "worktree": "tree", "hostId": "other",
      "tabs": [["type": "agent-session", "sessionId": "bad"]]
    ]
    let agents: JSONValue = [
      "agents": [
        ["kind": "terminal", "worktreeId": "tree", "paneKey": "shell:one", "agent": "claude"],
        ["kind": "chat", "worktreeId": "tree", "paneKey": "shell:two", "orcaSessionId": "dialogue"],
        ["kind": "chat", "worktreeId": "other", "orcaSessionId": "wrong"]
      ]
    ]
    let rows = tree.tabs(
      snapshot: unmatched, agents: agents,
      terminals: [
        try terminal("h1"), try terminal("h2", pane: "two")
      ])
    XCTAssertEqual(rows.map(\.id), [.pane("shell:one"), .chat("dialogue")])
    XCTAssertEqual(rows.first?.terminal?.id, "h1")
    XCTAssertEqual(rows.last?.chat?.id, "dialogue")
  }
}
