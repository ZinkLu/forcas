import OrcaProtocol
import XCTest

@testable import ForcasCore

/// A preview window reads its page for as long as it is open, whatever the main window shows.
@MainActor
final class VisualPageReadTests: XCTestCase {
  func testAPageIsReadForItsOwnChat() async {
    let client = MockWebSocketTransport()
    await client.on("agentSession.readVisual") { params in
      params?["sessionId"] == "a" ? ["ok": true, "html": "<p>Plot</p>"] : ["ok": false, "error": "not_found"]
    }
    let store = ForcasStore(credentialStore: SessionCredentials())
    store.connectionStatus = .liveWebSocket(endpoint: "wss://localhost")
    store.wsClient = client
    store.activeSessionId = "b"

    let page = await store.visualPage("plot.html", session: "a")
    XCTAssertEqual(page, .page("<p>Plot</p>"))
    let other = await store.visualPage("plot.html", session: "b")
    XCTAssertEqual(other, .missing)
    // The chat itself only shows pages of the chat on screen.
    let inChat = await store.readVisual("plot.html", session: "a")
    XCTAssertNil(inChat)
  }

  func testAPathNeverReachesTheHost() async {
    let client = MockWebSocketTransport()
    let store = ForcasStore(credentialStore: SessionCredentials())
    store.connectionStatus = .liveWebSocket(endpoint: "wss://localhost")
    store.wsClient = client
    for name in ["../plot.html", "a/plot.html", "a\\plot.html", "plot.txt"] {
      let page = await store.visualPage(name, session: "a")
      XCTAssertEqual(page, .missing, name)
    }
    let reads = await client.calls.filter { $0.method == "agentSession.readVisual" }
    XCTAssertTrue(reads.isEmpty)
  }

  func testWithoutAConnectionThePageCanBeTriedAgain() async {
    let store = ForcasStore(credentialStore: SessionCredentials())
    let page = await store.visualPage("plot.html", session: "a")
    XCTAssertEqual(page, .failed)
  }
}
