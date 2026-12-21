import Foundation
import OrcaProtocol
import XCTest

final class AgentCatalogTests: XCTestCase {
  func testStatusSnapshotFiltersPTYSessionsAndAmbiguousOwners() throws {
    func row(
      _ id: String, _ state: String, _ date: Int64, host: String = "local", tree: String = "workspace",
      kind: String = "chat"
    ) -> JSONValue {
      [
        "kind": .string(kind), "orcaSessionId": .string(id), "hostId": .string(host),
        "worktreeId": .string(tree), "state": .string(state), "updatedAt": .int(date),
        "title": "Plan", "agent": "codex"
      ]
    }
    let result = try XCTUnwrap(
      OrcaAgentCatalog.statuses(in: [
        "agents": [
          row("a", "waiting", 20), row("a", "done", 15), row("b", "blocked", 13),
          row("c", "working", 23), row("d", "done", 24),
          row("e", "done", 10), row("e", "working", 24, host: "ssh:studio"),
          row("f", "working", 24, host: "ssh:studio"), row("f", "working", 12),
          row("g", "blocked", 99, kind: "terminal"), row("h", "future", 9),
          row("i", "working", 25), row("i", "working", 25, tree: "other")
        ]
      ]))
    XCTAssertEqual(result.mapValues(\.status), ["a": .attention, "b": .attention, "c": .working, "d": .idle])
    XCTAssertEqual(result["a"]?.updatedAt, 20)
    XCTAssertEqual(result["a"]?.conversationName, "Plan")
    XCTAssertEqual(result["a"]?.workspaceId, "workspace")
    XCTAssertNil(OrcaAgentCatalog.statuses(in: ["truncated": true, "agents": []]))
    XCTAssertNil(OrcaAgentCatalog.statuses(in: [:]))
    XCTAssertEqual(OrcaAgentCatalog.statuses(in: ["agents": []]), [:])
  }
}
