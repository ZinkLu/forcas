import Foundation
import OrcaProtocol
import XCTest

@MainActor
final class BotManagementRPCTests: XCTestCase {
  private let header = Data([
    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
    0, 0, 2, 0, 0, 0, 2, 0
  ])

  func testCreateAndChangeUseMascotsAndUploadsOnlySendPNG() async throws {
    let mascot = try XCTUnwrap(OrcaBotMascot.choices.first)
    let named: JSONValue = ["bot": ["id": "one", "name": "Notes", "avatar": "mascot:A1"]]
    let uploaded: JSONValue = [
      "bot": [
        "id": "one", "name": "Notes", "avatar": "upload:xyz",
        "avatarRevisionEpoch": "epoch", "avatarRevision": 3
      ]
    ]
    let png = JSONValue.string(header.base64EncodedString())
    let transport = CompanionRPCFixture([
      "bots.create": [named], "bots.update": [named], "bots.avatar.upload": [uploaded],
      "bots.avatar.read": [
        ["png": png, "avatar": "upload:xyz"], ["png": png], ["png": png, "avatar": "upload:other"]
      ]
    ])
    let rpc = CompanionRPC(transport)
    let created = try await rpc.createBot(.init(name: "Notes", mascot: mascot))
    let changed = try await rpc.setMascot(mascot, for: created.id)
    XCTAssertEqual(changed.avatar, "mascot:A1")
    let saved = try await rpc.uploadAvatar(try XCTUnwrap(OrcaBotPicture(png: header)), for: created.id)
    XCTAssertEqual(saved.avatarRevision, "epoch-3")
    XCTAssertEqual(saved.avatar, "upload:xyz")
    for _ in 0..<2 {
      let read = try await rpc.readAvatar(for: saved)
      XCTAssertEqual(read, header)
    }
    do {
      _ = try await rpc.readAvatar(for: saved)
      XCTFail("A newer upload cannot be cached as xyz")
    } catch OrcaRpcError.invalidResponse {}
    let calls = await transport.calls
    XCTAssertEqual(calls[0].params, ["name": "Notes", "avatar": "mascot:A1"])
    XCTAssertEqual(calls[1].params, ["botId": "one", "updates": ["avatar": "mascot:A1"]])
    XCTAssertEqual(calls[2].params, ["botId": "one", "png": png])
    XCTAssertEqual(calls[3].params, ["botId": "one"])
  }

  func testRejectsWrongBotAndUnsendablePictures() async throws {
    let transport = CompanionRPCFixture([
      "bots.avatar.upload": [["bot": ["id": "other", "name": "Notes", "avatar": "upload:xyz"]]]
    ])
    do {
      _ = try await CompanionRPC(transport).uploadAvatar(
        XCTUnwrap(OrcaBotPicture(png: header)), for: "one")
      XCTFail("Wrong Bot")
    } catch OrcaRpcError.invalidResponse {}
    XCTAssertNil(OrcaBotPicture(png: Data()))
    XCTAssertNil(OrcaBotPicture(png: header.dropLast() + Data([1])))
    XCTAssertNil(OrcaBotPicture(png: header + Data(repeating: 255, count: 530_000)))
    XCTAssertNil(OrcaBotPicture(png: header + Data(count: 600_000)))
  }

  func testDeleteKeepsFolderAndRequiresPositiveConfirmation() async throws {
    let transport = CompanionRPCFixture(["bots.delete": [["deleted": true], ["deleted": false], [:]]])
    let rpc = CompanionRPC(transport)
    try await rpc.deleteBot("one")
    for _ in 0..<2 {
      do {
        try await rpc.deleteBot("one")
        XCTFail("An unconfirmed deletion must not retire a Bot")
      } catch OrcaRpcError.invalidResponse {}
    }
    let calls = await transport.calls
    XCTAssertEqual(calls.count, 3)
    XCTAssertTrue(calls.allSatisfy { $0.params == ["botId": "one"] })
  }
}
