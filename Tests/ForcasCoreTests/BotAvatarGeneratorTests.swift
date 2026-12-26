import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

@MainActor
final class BotAvatarGeneratorTests: XCTestCase {
  func testRequiresEnabledImageToolAndLogin() async {
    let images = URL.temporaryDirectory
    let disabled = BotAvatarGenerator(images: images) { args, _, _, _ in
      XCTAssertEqual(args, ["features", "list"])
      return Data("image_generation stable false\nother stable true".utf8)
    }
    let unavailable = await disabled.availability()
    XCTAssertEqual(unavailable, .unavailable)
    let signedOut = BotAvatarGenerator(images: images) { args, _, _, _ in
      if args == ["login", "status"] { throw LocalCommand.Exit(status: 1) }
      return Data("image_generation  stable   true".utf8)
    }
    let state = await signedOut.availability()
    XCTAssertEqual(state, .signedOut)
  }

  func testGeneratesInPrivateDirectoryAndOnlyAcceptsTheThreadImage() async throws {
    let images = URL.temporaryDirectory.appending(path: "forcas-images-" + UUID().uuidString)
    let thread = UUID().uuidString
    let folder = images.appending(path: thread)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: images) }
    let output = Data("generated".utf8)
    let image = folder.appending(path: "image.png")
    try output.write(to: image)
    let outside = images.appending(path: "unexpected.png")
    try Data("outside".utf8).write(to: outside)
    let generator = BotAvatarGenerator(images: images) { args, input, directory, _ in
      if args == ["features", "list"] { return Data("image_generation stable true\n".utf8) }
      if args == ["login", "status"] { return Data() }
      XCTAssertEqual(args.first, "exec")
      XCTAssertTrue(args.contains("--ephemeral"))
      XCTAssertTrue(args.contains("read-only"))
      XCTAssertTrue(args.contains(directory.path))
      XCTAssertEqual(args.last, "-")
      XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
      XCTAssertFalse(args.joined().contains("blue orca"))
      XCTAssertTrue(String(decoding: input, as: UTF8.self).contains("blue orca"))
      return Data(
        """
        {"type":"thread.started","thread_id":"\(thread)"}
        {"type":"item.completed","item":{"type":"agent_message","text":"\(outside.path)"}}
        """.utf8)
    }
    let state = await generator.availability()
    XCTAssertEqual(state, .ready)
    let data = try await generator.generate("  blue\norca  ")
    XCTAssertEqual(data, output)

    try FileManager.default.removeItem(at: image)
    try FileManager.default.createSymbolicLink(at: image, withDestinationURL: outside)
    do {
      _ = try await generator.generate("blue orca")
      XCTFail("A link outside the thread must never become an avatar")
    } catch OrcaRpcError.invalidResponse {}
  }

  func testRejectsInvalidPromptsBeforeStartingCodex() async throws {
    let generator = BotAvatarGenerator(images: .temporaryDirectory) { _, _, _, _ in
      XCTFail("Invalid prompts must not use generation quota")
      return Data()
    }
    for text in [" \t", String(repeating: "a", count: BotAvatarGenerator.descriptionLimit + 1)] {
      do {
        _ = try await generator.generate(text)
        XCTFail("Unexpected generated picture")
      } catch OrcaRpcError.invalidResponse {}
    }
  }
}
