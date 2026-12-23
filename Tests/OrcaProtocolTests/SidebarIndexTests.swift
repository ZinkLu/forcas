import Foundation
import OrcaProtocol
import XCTest

final class SidebarIndexTests: XCTestCase {
  func testOpenTreeMembershipIsIndependentOfLiveStateAndMailReachability() throws {
    var entries: [JSONValue] = [
      ["chatId": "side", "live": "working", "lastActiveAt": 12],
      ["chatId": "root", "origin": "home", "liveSessionId": "after-clear", "tab": true],
      ["chatId": "gate", "live": "needs-you", "turnDone": ["at": 15]],
      ["chatId": "side", "title": "duplicate"],
      ["chatId": "bot-group-member-123"],
      ["chatId": "hidden", "tab": false, "live": "working"],
      ["chatId": "worker", "isWorker": true], ["chatId": "temp", "ephemeral": true],
      ["chatId": "automation", "run": ["id": "run"]],
      ["chatId": "unrelated", "botId": "other"],
      ["chatId": "read", "closedAt": .null, "unread": true, "lastActiveAt": 8]
    ]
    for field in ["closed", "archived", "hidden", "deleted", "removed"] {
      entries.append(.object(["id": .string(field), field: true, "live": "needs-you"]))
      entries.append(.object(["id": .string(field + "2"), field + "At": 0, "unread": true]))
    }
    let rows = try OrcaSidebarIndex.botChats(["botId": "b", "chats": .array(entries)], botID: "b")
    XCTAssertEqual(rows.map(\.id), ["root", "gate", "side", "read"])
    XCTAssertEqual(rows.first?.sessionID, "after-clear")
    XCTAssertEqual(rows[1].activity, .attention)
    XCTAssertEqual(rows[1].completedAt, 15)
    XCTAssertEqual(rows[2].activity, .working)
    XCTAssertTrue(rows[3].unread)
    XCTAssertThrowsError(try OrcaSidebarIndex.botChats(["botId": "z", "chats": []], botID: "b"))
    XCTAssertThrowsError(try OrcaSidebarIndex.botChats([:], botID: "b"))
  }

  func testHostScopedVisibilityIncludesOnlyVisibleCopiesAndResolvesIconIdentity() throws {
    let catalog = WorkspaceCatalog(
      projects: [
        "projects": [
          ["id": "hidden", "sourceRepoIds": ["deleted"]],
          ["id": "visible", "sourceRepoIds": ["shared", "deleted"]]
        ]
      ],
      processes: [
        "worktrees": [
          ["hostId": "local", "worktreeId": "main", "repoId": "shared"],
          ["hostId": "ssh:remote", "worktreeId": "main", "repoId": "shared"],
          ["hostId": "local", "worktreeId": "secret", "repoId": "deleted"],
          ["worktreeId": "removed", "removedAt": 11],
          ["worktreeId": "archived", "archivedAt": 23], ["worktreeId": "pending", "removing": true],
          ["worktreeId": "marker", "removalRecorded": true]
        ]
      ],
      repositories: [
        "repos": [
          ["id": "shared", "hiddenAt": 8], ["id": "shared", "connectionId": "remote"],
          ["id": "deleted", "hiddenAt": 1]
        ],
        "repoIconIds": ["local|shared": "hidden-id", "ssh:remote|shared": "visible-id"]
      ])
    XCTAssertEqual(catalog.projects.map(\.id), ["visible"])
    XCTAssertEqual(catalog.workspaces.map(\.id), [.init(host: "ssh:remote", worktree: "main")])
    XCTAssertEqual(catalog.projects.first?.iconID, "visible-id")
  }

  func testWorktreeDeltaRequiresMatchingSnapshotAndCannotPartiallyOverwriteIndex() throws {
    var index = WorktreeIndex()
    XCTAssertNil(index.parameters["afterSnapshotId"])
    try index.apply(["snapshotId": "1", "worktrees": [["worktreeId": "a"], ["worktreeId": "b"]]])
    XCTAssertEqual(index.parameters["afterSnapshotId"], "1")
    try index.apply(["unchanged": true, "snapshotId": "1"])
    let base = index.result
    XCTAssertThrowsError(try index.apply(["baseSnapshotId": "0", "snapshotId": "2", "rowsFromBase": [0]]))
    XCTAssertThrowsError(
      try index.apply(["baseSnapshotId": "1", "snapshotId": "2", "rowsFromBase": [1, 9]]))
    XCTAssertEqual(index.result, base)
    try index.apply([
      "baseSnapshotId": "1", "snapshotId": "2",
      "rowsFromBase": [1, ["worktreeId": "c"]]
    ])
    XCTAssertEqual(index.result?["worktrees"], [["worktreeId": "b"], ["worktreeId": "c"]])
    XCTAssertEqual(index.parameters["afterSnapshotId"], "2")
  }

  func testClearedConversationUsesLiveAddressAndOnlyBlockingPromptsNeedInput() throws {
    let workspace = try XCTUnwrap(
      OrcaWorkspace([
        "worktreeId": "w",
        "agents": [
          ["orcaSessionId": "root-session", "address": "orca_session_id:after-clear"],
          ["orcaSessionId": "root-session", "address": "orca_session_id:term_invalid"],
          ["orcaSessionId": "same", "address": "orca_session_id:../unsafe"]
        ]
      ]))
    XCTAssertEqual(workspace.sessions.map(\.id), ["after-clear"])
    for (field, expected) in [
      "awaitsBlockingQuestion": OrcaSessionActivityState.attention,
      "awaitsApproval": .attention, "awaitsQuestion": .idle
    ] {
      let status = OrcaSessionStatus.parse(.object(["sessionId": "s", field: ["text": "Pending"]]))
      XCTAssertEqual(status?.status, expected)
    }
    let closed = OrcaSessionStatus.parse(["sessionId": "s", "closedAt": 5, "status": "working"])
    XCTAssertEqual(closed?.status, .idle)
  }

  func testStructuredActivityFreshnessAndTerminalLifecycle() throws {
    func agent(_ id: String, _ extra: [String: JSONValue]) -> JSONValue {
      var fields = extra
      fields["orcaSessionId"] = .string(id)
      fields["address"] = .string("orca_session_id:" + id)
      return .object(fields)
    }
    let tree = try XCTUnwrap(
      OrcaWorkspace([
        "worktreeId": "w",
        "agents": [
          agent("host", ["structuredHostOwned": true, "state": "working", "updatedAt": 1]),
          agent("stale", ["state": "working", "updatedAt": 1]),
          agent("monitor", ["workingMode": "monitoring", "state": "working"]),
          agent("gate", ["activity": ["listed": true, "status": "blocked"]]),
          agent("closed", ["closedAt": 2]), agent("sleep", ["sleptAt": 5, "state": "working"]),
          agent("internal", ["activity": ["listed": false]]), agent("tty", ["hasLivePty": true])
        ]
      ]))
    XCTAssertEqual(tree.sessions.map(\.id), ["host", "stale", "monitor", "gate", "sleep"])
    XCTAssertEqual(tree.sessions.compactMap(\.activity), [.working, .idle, .idle, .attention, .idle])
    let terminal: [String: JSONValue] = [
      "handle": "h", "worktreeId": "w", "connected": true,
      "ptyId": "pty", "writable": true
    ]
    XCTAssertTrue(try XCTUnwrap(OrcaTerminal(.object(terminal))).connected)
    for (field, value) in [
      "connected": JSONValue.bool(false), "closed": true, "exitCode": 0,
      "exitedAt": 1, "status": "exited", "hasLivePty": false
    ] {
      var raw = terminal
      raw[field] = value
      let item = OrcaTerminal(.object(raw))
      XCTAssertNotEqual(item?.connected, true)
      XCTAssertNotEqual(item?.writable, true)
      raw["orphaned"] = true
      XCTAssertNil(OrcaTerminal(.object(raw)), field)
    }
    var orphan = terminal
    orphan["orphaned"] = true
    let running = try XCTUnwrap(OrcaTerminal(.object(orphan)), "it only lost its tab")
    XCTAssertTrue(running.connected && running.writable && running.orphaned)
  }
}
