import OrcaProtocol
import XCTest

final class SessionRenameRPCTests: XCTestCase {
  func testExplicitChatRenameUsesOnlyTheLiveIDAndNameAndReturnsTheNormalizedReply() async throws {
    let saved = String(repeating: "界", count: 200)
    let submitted = saved + " longer"
    let peer = CompanionRPCFixture(["agentSession.rename": [["name": .string(saved), "applied": true]]])
    let rpc = CompanionRPC(peer)
    let result = try await rpc.renameChat("live", name: " \(submitted)\n")
    XCTAssertEqual(result, saved)
    for text in ["", "  \n ", String(repeating: "🚀", count: 2049)] {
      do {
        _ = try await rpc.renameChat("live", name: text)
        XCTFail("Invalid input must stay local")
      } catch CompanionRPC.RenameError.invalidName {}
    }
    XCTAssertNotNil(CompanionRPC.chatName(String(repeating: "🚀", count: 2048)))
    let calls = await peer.calls
    XCTAssertEqual(calls.map(\.method), ["agentSession.rename"])
    XCTAssertEqual(calls.first?.params, ["sessionId": "live", "name": .string(submitted)])
  }

  func testChatRenameFailsClosedOnRefusalMalformedReplyAndMissingIdentity() async throws {
    let peer = CompanionRPCFixture([
      "agentSession.rename": [
        ["applied": false, "name": "Old"], ["applied": true, "name": nil], ["name": "New"]
      ]
    ])
    let rpc = CompanionRPC(peer)
    do {
      _ = try await rpc.renameChat("id", name: "New")
      XCTFail("Refused edit accepted")
    } catch CompanionRPC.RenameError.notApplied {}
    for _ in 0..<2 {
      do {
        _ = try await rpc.renameChat("id", name: "New")
        XCTFail("Invalid response accepted")
      } catch OrcaRpcError.invalidResponse {}
    }
    await peer.refuse("agentSession.rename", code: "agent_session_identity_required")
    do {
      _ = try await rpc.renameChat("id", name: "New")
      XCTFail("Missing identity accepted")
    } catch let error as OrcaRpcError { XCTAssertEqual(error.code, "agent_session_identity_required") }
  }

  private func terminal(_ id: String = "pty") -> JSONValue {
    [
      "handle": "handle", "ptyId": .string(id), "tabId": "tab", "leafId": "leaf",
      "worktreeId": "main", "executionHostId": "local", "connected": true
    ]
  }

  func testTerminalRenameSendsExplicitNullForBothResetInputs() async throws {
    let titles: [JSONValue] = ["Logs", .null, .null]
    let peer = CompanionRPCFixture([
      "terminal.list": titles.map { _ in ["terminals": [terminal()]] },
      "terminal.rename": titles.map { ["rename": ["handle": "handle", "tabId": "tab", "title": $0]] }
    ])
    let rpc = CompanionRPC(peer)
    let tty = try XCTUnwrap(OrcaTerminal(terminal()))
    for (input, expected) in zip([" Logs ", "  \n", nil], titles) {
      let saved = try await rpc.renameTerminal(tty, title: input)
      XCTAssertEqual(saved, expected.stringValue)
    }
    let calls = await peer.calls
    XCTAssertEqual(
      calls.filter { $0.method == "terminal.rename" }.map(\.params),
      titles.map { ["terminal": "handle", "title": $0] })
    XCTAssertEqual(calls.first?.params["handles"], ["handle"])
    XCTAssertEqual(calls.first?.params["requireFreshPtyLiveness"], true)
  }

  func testTerminalRenameRejectsReusedProcessAndInconsistentAcknowledgements() async throws {
    let good: JSONValue = ["terminals": [terminal()]]
    let peer = CompanionRPCFixture([
      "terminal.list": [["terminals": [terminal("other")]], good, good, good, good],
      "terminal.rename": [
        ["rename": ["handle": "other", "tabId": "tab", "title": nil]],
        ["rename": ["handle": "handle", "tabId": "other", "title": nil]],
        ["rename": ["handle": "handle", "tabId": "tab"]],
        ["rename": ["handle": "handle", "tabId": "tab", "title": "Old"]]
      ]
    ])
    let rpc = CompanionRPC(peer)
    let tty = try XCTUnwrap(OrcaTerminal(terminal()))
    do {
      _ = try await rpc.renameTerminal(tty, title: "Rejected")
      XCTFail("Reused PTY accepted")
    } catch CompanionRPC.RenameError.terminalChanged {}
    for _ in 0..<4 {
      do {
        _ = try await rpc.renameTerminal(tty, title: nil)
        XCTFail("Missing or inconsistent acknowledgement")
      } catch OrcaRpcError.invalidResponse {}
    }
    let writes = await peer.calls.filter { $0.method == "terminal.rename" }
    XCTAssertEqual(writes.count, 4)
  }
}
