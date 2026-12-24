import OrcaProtocol
import XCTest

@testable import ForcasCore

/// A preview window reads its page for as long as it is open, whatever the main window shows.
@MainActor
final class VisualPageReadTests: XCTestCase {
  func testAPageIsReadForItsOwnChat() async {
    let client = MockWebSocketTransport()
    await client.on("agentSession.readVisual") { params in
      params?["sessionId"] == "a"
        ? ["ok": true, "html": "<p>Plot</p>"] : ["ok": false, "error": "not_found"]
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

  /// Orca leaves the pictures of a page to the app, whose sandbox reads neither files nor the network.
  func testAPageComesWithThePicturesItNames() async throws {
    let client = MockWebSocketTransport()
    let bytes = Data([0x89, 0x50, 0x4E, 0x47])
    await client.on("agentSession.readVisual") { _ in
      ["ok": true, "html": "<img src=\"shot.png\"><img src=\"gone.png\">"]
    }
    await client.on("agentSession.readVisualImage") { params in
      guard params?["src"] == "shot.png" else { return ["ok": false, "error": "not_found"] }
      if params?["knownRevision"] == "r1" { return ["ok": true, "unchanged": true] }
      return [
        "ok": true, "revision": "r1", "mimeType": "image/png", "sizeBytes": 4, "offset": 0,
        "base64": .string(bytes.base64EncodedString())
      ]
    }
    let store = ForcasStore(credentialStore: SessionCredentials())
    store.connectionStatus = .liveWebSocket(endpoint: "wss://localhost")
    store.wsClient = client
    let page = await store.visualPage("plot.html", session: "a")
    guard case .page(let html) = page else { return XCTFail("There is no page") }
    XCTAssertTrue(html.contains("src=\"data:image/png;base64," + bytes.base64EncodedString()))
    XCTAssertTrue(html.contains("Image%20not%20found"))

    // Refresh asks again, and gets only a word for a picture that is the same.
    let again = await store.visualPage("plot.html", session: "a")
    XCTAssertEqual(again, page)
    let reads = await client.calls.filter { $0.method == "agentSession.readVisualImage" }
    let shots = reads.filter { $0.params?["src"] == "shot.png" }
    XCTAssertEqual(shots.map { $0.params?["knownRevision"] }, [nil, "r1"])
    XCTAssertTrue(reads.allSatisfy { $0.params?["sessionId"] == "a" })
  }

  func testTheCacheForgetsThePictureThatWasUsedLongestAgo() async {
    let cache = VisualImageCache(limit: 10)
    let connection = UUID()
    func key(_ name: String) -> VisualImageCache.Key {
      .init(connection: connection, session: "a", source: name)
    }
    func picture(_ size: Int) -> OrcaVisualImages.Picture {
      .init(type: "image/png", data: Data(count: size), revision: "r")
    }
    await cache.keep(picture(4), for: key("a"))
    await cache.keep(picture(4), for: key("b"))
    _ = await cache.picture(for: key("a"))
    await cache.keep(picture(4), for: key("c"))
    await cache.keep(picture(11), for: key("huge"))
    var kept: [String] = []
    for name in ["a", "b", "c", "huge"] {
      if await cache.picture(for: key(name)) != nil { kept.append(name) }
    }
    XCTAssertEqual(kept, ["a", "c"])
  }
}
