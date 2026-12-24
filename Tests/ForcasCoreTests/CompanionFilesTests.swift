import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// Uploads and downloads as the drawer starts them, on two servers that share nothing.
@MainActor
final class CompanionFilesTests: XCTestCase {
  private var folder: URL!

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("forcas-files-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

  private func file(_ name: String, _ text: String) throws -> URL {
    let url = folder.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  private func rig(
    preferences: TestPreferences = TestPreferences(), features: [JSONValue] = ["files.mutation-ownership.v1"]
  ) async throws -> Rig {
    let rig = try await Rig(preferences: preferences)
    for (server, name) in [(rig.east, "East"), (rig.west, "West")] {
      await server.peer.on("status.get") { _ in
        ["runtimeId": .string(name), "capabilities": .array(features)]
      }
      await server.peer.on("files.readDir") { _ in
        [
          "entries": [["name": "docs", "isDirectory": true], ["name": "a.md", "isDirectory": false]]
        ]
      }
      await server.disk.addFolder("docs")
      await server.disk.write(Data(name.utf8), to: "a.md")
    }
    try await rig.start()
    return rig
  }

  private func fileCalls(_ server: PairedServer) async -> [String] {
    await server.peer.calls.map(\.method).filter { $0.hasPrefix("files.") }
  }

  func testAServersFilesMoveOverAConnectionOfTheirOwn() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.east.session)
    await rig.app.toggleFiles()
    XCTAssertEqual(rig.app.fileAccess, .server(canUpload: true))
    XCTAssertEqual(rig.app.fileMenu(for: nil), [.upload, .copyPath, .clearCache])
    XCTAssertEqual(rig.app.files.fullPath(of: ["docs", "b.md"]), "/srv/app/docs/b.md")

    rig.app.upload([try file("b.md", "new")], to: ["docs"])
    let row = try XCTUnwrap(rig.app.fileTransfers.first)
    try await until { !row.isActive }
    XCTAssertEqual(row.state, .done)
    let files = await rig.east.disk.files
    XCTAssertEqual(files["docs/b.md"], Data("new".utf8))
    let worktrees = await rig.east.disk.paths("files.uploadBegin", "worktree")
    XCTAssertEqual(worktrees, ["id:main"])
    // The new file shows up without a click.
    try await until { await self.fileCalls(rig.east).count == 2 }

    let item = WorkspaceFile(components: ["a.md"], isDirectory: false, canOpen: true)
    let next = try XCTUnwrap(rig.app.download(item, to: .folder(folder)))
    let landed = try await next.finished()
    XCTAssertEqual(try Data(contentsOf: landed), Data("East".utf8))
    XCTAssertEqual(rig.app.fileTransfers.count, 2)

    let shared = await fileCalls(rig.east)
    XCTAssertEqual(shared, ["files.readDir", "files.readDir"], "the chats' connection carries no file")
    XCTAssertTrue(rig.isLive(rig.east))
    try await until { await rig.east.disk.open.isEmpty }
    let other = await rig.west.disk.dialed
    XCTAssertEqual(other, 0)
  }

  func testAPanelKeepsTheServerItWasOpenedFor() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.east.session)
    await rig.app.toggleFiles()
    let item = WorkspaceFile(components: ["a.md"], isDirectory: false, canOpen: true)
    let download = try XCTUnwrap(rig.app.downloader(of: item))
    let upload = try XCTUnwrap(rig.app.uploader(to: ["docs"]))
    await rig.app.select(rig.west.session)

    let target = folder.appendingPathComponent("dropped.md")
    let landed = try await download(.file(target, replacing: false)).finished()
    XCTAssertEqual(landed.lastPathComponent, "dropped.md")
    XCTAssertEqual(try Data(contentsOf: landed), Data("East".utf8))
    upload([try file("b.md", "new")])
    try await until { await rig.east.disk.files["docs/b.md"] != nil }
    let other = await rig.west.disk.dialed
    XCTAssertEqual(other, 0)
  }

  func testATransferOutlivesTheScreenItStartedOn() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.east.session)
    await rig.app.toggleFiles()
    await rig.east.disk.hold("files.readChunk")
    let item = WorkspaceFile(components: ["a.md"], isDirectory: false, canOpen: true)
    let row = try XCTUnwrap(rig.app.download(item, to: .folder(folder)))
    try await until { await rig.east.disk.waits("files.readChunk") == 1 }

    await rig.app.toggleFiles()
    await rig.app.select(rig.west.session)
    await rig.app.toggleFiles()
    XCTAssertEqual(rig.app.fileAccess, .server(canUpload: true))
    XCTAssertTrue(rig.app.fileTransfers.isEmpty, "the strip belongs to one server")
    // Even the chats' own connection may go.
    try await rig.drop(rig.east)
    XCTAssertEqual(row.state, .running)
    await rig.east.disk.release("files.readChunk")
    let landed = try await row.finished()
    XCTAssertEqual(try Data(contentsOf: landed), Data("East".utf8))
    XCTAssertEqual(rig.app.transfers.rows.count, 1)
  }

  func testABotsFolderTakesFilesTheSameWay() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.west.chat)
    await rig.app.toggleFiles()
    XCTAssertEqual(rig.app.fileAccess, .server(canUpload: true))
    rig.app.upload([try file("b.md", "new")])
    let row = try XCTUnwrap(rig.app.fileTransfers.first)
    try await until { !row.isActive }
    let worktrees = await rig.west.disk.paths("files.uploadBegin", "worktree")
    XCTAssertEqual(worktrees, ["folder:home"])
  }

  func testAnOldServerIsOnlyReadFrom() async throws {
    let rig = try await rig(features: [])
    defer { rig.stop() }
    await rig.app.select(rig.east.session)
    await rig.app.toggleFiles()
    XCTAssertEqual(rig.app.fileAccess, .server(canUpload: false))
    let docs = WorkspaceFile(components: ["docs"], isDirectory: true, canOpen: true)
    XCTAssertEqual(rig.app.fileMenu(for: docs), [.download, .downloadTo, .copyPath])
    rig.app.upload([try file("b.md", "new")])
    XCTAssertTrue(rig.app.fileTransfers.isEmpty)
    let dialed = await rig.east.disk.dialed
    XCTAssertEqual(dialed, 0)
  }

  func testThisMacsFilesGoToFinder() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.unix.on("files.readDir") { _ in ["entries": []] }
    await rig.app.select(
      .worktree(source: "primary", key: .init(host: "local", worktree: "main"), tab: .chat("review-chat")))
    await rig.app.toggleFiles()
    XCTAssertEqual(rig.app.fileAccess, .mac)
    XCTAssertEqual(rig.app.fileMenu(for: nil), [.openInFinder, .copyPath])
    let item = WorkspaceFile(components: ["a.md"], isDirectory: false, canOpen: true)
    XCTAssertNil(rig.app.download(item, to: .folder(folder)))
    rig.app.upload([try file("b.md", "new")])
    XCTAssertTrue(rig.app.transfers.rows.isEmpty)
  }

  func testAServerThatReturnsAtANewAddressLosesTheHiddenFile() async throws {
    let preferences = TestPreferences()
    let east = PairedServer(name: "East", port: 7001, seed: 1)
    let key = Data(repeating: east.seed, count: 32).base64EncodedString()
    let hidden = TransferLeftover(
      host: RegisteredRuntime.fingerprint(key).base64EncodedString(),
      workspace: .init(host: "local", worktree: "main"), path: ["docs", ".forcas-upload-1"])
    let rig = try await Rig(preferences: preferences)
    defer { rig.stop() }
    try await rig.start()
    // An upload lost its connection and could not clean up.
    await rig.east.disk.write(Data([1]), to: "docs/.forcas-upload-1")
    let leftovers = TransferLeftovers(preferences)
    leftovers.begin(hidden)
    leftovers.end(hidden, isGone: false)
    rig.stop()

    let next = try await Rig(preferences: preferences)
    defer { next.stop() }
    await next.east.disk.write(Data([1]), to: "docs/.forcas-upload-1")
    await next.east.disk.setFeatures([.fileMutations])
    try next.register(next.east.record(port: next.movedPort), next.west.record())
    try await next.start()
    try await until { await next.east.disk.hidden.isEmpty }
    try await until { preferences.lists["transfers.leftovers"] == [] }
    let addresses = await next.east.disk.addresses
    XCTAssertEqual(addresses, [PairedServer.address(next.movedPort)])
    try await until { await next.east.disk.open.isEmpty }
  }

  func testAServerThatOrcaForgetsTakesItsRowsAlong() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.east.session)
    await rig.app.toggleFiles()
    await rig.east.disk.hold("files.readChunk")
    let item = WorkspaceFile(components: ["a.md"], isDirectory: false, canOpen: true)
    let row = try XCTUnwrap(rig.app.download(item, to: .folder(folder)))
    try await until { await rig.east.disk.waits("files.readChunk") == 1 }
    try rig.register(rig.west.record())
    await rig.directory.discover()
    try await until { rig.app.transfers.rows.isEmpty }
    XCTAssertEqual(row.state, .cancelled)
    try await until { await rig.east.disk.open.isEmpty }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
  }
}
