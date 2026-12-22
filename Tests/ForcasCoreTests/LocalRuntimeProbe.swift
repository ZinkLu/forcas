import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// Opt-in read-only discovery and schema check. Only verify shapes and counts. Do not
/// print wire responses, start a runtime, fetch usage from providers or attach a PTY.
final class LocalRuntimeProbe: XCTestCase {
  func testDiscoveredUnixRuntime() async throws {
    guard ProcessInfo.processInfo.environment["FORCAS_LOCAL_PROBE"] == "read-only" else {
      throw XCTSkip("Run make probe with a local Orca runtime.")
    }
    guard let found = SystemLocalRuntimeDiscoverer().discoverLocal(),
      let socket = found.metadata.unixSocketPath, let proof = found.metadata.authToken
    else {
      XCTFail("No local Orca Unix runtime discovered")
      return
    }
    let client = LiveOrcaTransportFactory().makeUnixClient(socketPath: socket, authToken: proof)
    let rpc = CompanionRPC(client)
    do {
      _ = try await client.call(method: "status.get", params: ["probe": true], timeoutSeconds: 4)
      // Poller form skips one-shot PR backfill. project.list and repo.list may
      // schedule Git identity enrichment, so this opt-in probe avoids both.
      var index = WorktreeIndex()
      for _ in 0..<2 {
        let result = try await client.call(
          method: "worktree.ps", params: index.parameters, timeoutSeconds: 8)
        try index.apply(result)
      }
      let treeData = try XCTUnwrap(index.result)
      let workspace = WorkspaceCatalog(projects: nil, processes: treeData)
      let botData = try await client.call(method: "bots.list", timeoutSeconds: 6)
      let bots = try XCTUnwrap(botData["bots"]?.arrayValue)
      var open = 0
      var closed = 0
      var untabbed = 0
      var mailOnly = 0
      var hosts = 0
      for bot in bots.compactMap(OrcaBot.parse) where bot.hostId == "local" {
        hosts += 1
        let params = ["botId": JSONValue.string(bot.id)]
        let tree = try await client.call(method: "bots.chatTree", params: params, timeoutSeconds: 10)
        let all = try XCTUnwrap(tree["chats"]?.arrayValue)
        let home = all.contains { $0["origin"] == "home" && $0["closed"] != true }
        let expected = Set(
          all.compactMap { row -> String? in
            guard row["closed"] != true, row["tab"] != false, let id = row["chatId"]?.stringValue,
              !home || !id.hasPrefix("bot-group-member-")
            else { return nil }
            return id
          })
        let actual = try OrcaSidebarIndex.botChats(tree, botID: bot.id)
        XCTAssertTrue(Set(actual.map(\.id)) == expected && actual.count == expected.count)
        open += actual.count
        closed += all.filter { $0["closed"] == true }.count
        untabbed += all.filter { $0["closed"] != true && $0["tab"] == false }.count
        let mail = try await client.call(method: "bots.chats", params: params, timeoutSeconds: 10)
        mailOnly +=
          (mail["chats"]?.arrayValue ?? []).filter {
            if let id = $0["id"]?.stringValue { return !expected.contains(id) }
            return false
          }.count
      }
      print(
        "Sidebar parity: \(hosts) local bots, \(open) open chats, \(closed) closed, \(untabbed) untabbed, \(mailOnly) additional mail recipients excluded."
      )
      let terminals = try await rpc.terminals()
      XCTAssertTrue(terminals.allSatisfy(\.connected))
      let activity = try? await client.call(method: "agent.list", params: [:], timeoutSeconds: 6)
      let statusAvailable = activity.flatMap(OrcaAgentCatalog.statuses) != nil
      let accounts = try? await client.call(
        method: "accounts.list", params: ["refreshUsage": false], timeoutSeconds: 6)
      let supported = accounts.flatMap(OrcaAccountUsage.parse) != nil
      print(
        "Unix RPC read-only probe passed. \(workspace.projects.count) inferred projects, \(workspace.workspaces.count) worktrees, \(terminals.count) live terminals. Usage API available: \(supported). Structured activity API available: \(statusAvailable)."
      )
    } catch OrcaRpcError.rpcError(let code, _, _) {
      XCTFail("Local inventory RPC failed (\(code))")
    } catch {
      XCTFail("Local discovery succeeded but a read-only inventory request failed")
    }
  }
}
