import AppKit
import OrcaProtocol
import XCTest

@testable import Forcas
@testable import ForcasCore

@MainActor
final class BundledArtworkTests: XCTestCase {
  private struct Offline: OrcaUnaryRpcTransport {
    func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) throws -> JSONValue
    {
      XCTFail("Unexpected asset RPC")
      throw OrcaRpcError.invalidResponse
    }
  }

  func testAllMascotsLoadThroughSidebarAndGlyphWithoutRPC() async throws {
    let root: URL
    if let app = ProcessInfo.processInfo.environment["FORCAS_VERIFY_APP"] {
      root = try XCTUnwrap(Bundle(url: URL(fileURLWithPath: app))?.resourceURL)
    } else {
      let asset = try XCTUnwrap(AppResources.url("codex", extension: "svg"))
      root = asset.deletingLastPathComponent().deletingLastPathComponent()
    }
    let files = try FileManager.default.contentsOfDirectory(
      atPath: root.appending(path: "Assets/BotMascots").path)
    XCTAssertTrue(files.contains("ORCA-MASCOTS-LICENSE.txt"))
    let names = files.filter { $0.hasSuffix(".webp") }
    XCTAssertEqual(names.count, 20)
    let artwork = SidebarArtwork(resources: root)
    for name in names {
      let id = String(name.dropLast(5))
      let bot = OrcaBot(id: id, name: id, agent: "codex", folderWorkspaceId: "test", avatar: "mascot:" + id)
      let bytes = await artwork.bot(bot, scope: "test", client: Offline())
      let data = try XCTUnwrap(bytes, name)
      let image = try XCTUnwrap(GlyphCache.avatar(data), name)
      XCTAssertTrue(image.isValid, name)
    }
  }
}
