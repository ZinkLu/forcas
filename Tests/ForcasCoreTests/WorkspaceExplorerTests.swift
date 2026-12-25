import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

private actor ExplorerTransport: WorkspaceFileTransport {
  private(set) var content = Data("import Foundation\nlet value = 2\n".utf8)
  private(set) var reads = 0
  private var version: Int64 = 1
  private var changeOnRead = false
  private var delay: Duration = .zero
  private var statDelay: Duration = .zero
  private var statusDelay: Duration = .zero

  func replace(_ data: Data) {
    content = data
    version += 1
  }
  func invalidateNextRead() { changeOnRead = true }
  func saveDelay(_ delay: Duration) { self.delay = delay }
  func setWatchDelays(stat: Duration = .zero, status: Duration = .zero) {
    statDelay = stat
    statusDelay = status
  }
  func list(_ path: [String]) -> [OrcaFileEntry] {
    let entries: [JSONValue] =
      path.isEmpty
      ? [
        ["name": "README.md", "isDirectory": false], ["name": "Sources", "isDirectory": true],
        ["name": ".git", "isDirectory": true], ["name": "private", "isDirectory": true, "isSymlink": true]
      ] : [["name": "Application.swift", "isDirectory": false]]
    return entries.compactMap(OrcaFileEntry.init)
  }
  func stat(_ path: [String]) async throws -> OrcaFileInfo {
    if statDelay > .zero { try await Task.sleep(for: statDelay) }
    return try OrcaFileInfo([
      "size": .int(Int64(content.count)), "mtime": .int(version), "isDirectory": false
    ])
  }
  func data(_ path: [String], size: Int) -> Data {
    reads += 1
    if changeOnRead {
      version += 1
      changeOnRead = false
    }
    return content
  }
  func status() async -> [String: String] {
    if statusDelay > .zero { try? await Task.sleep(for: statusDelay) }
    return ["Sources/Application.swift": "M", "README.md": "A"]
  }
  func search(_ query: String) -> [String] {
    [
      "Sources/Application.swift", "../Application.swift", ".git/Application.swift",
      "Sources/Application.swift"
    ]
  }
  func original(_ path: [String]) -> String? { "import Foundation\nlet value = 1\n" }
  func save(_ path: [String], baseline: String, content: String) async throws {
    try await Task.sleep(for: delay)
    guard Data(baseline.utf8) == self.content else { throw OrcaFileProblem.changed }
    replace(Data(content.utf8))
  }
}

final class WorkspaceExplorerTests: XCTestCase {
  private let folder = URL.temporaryDirectory.appending(
    path: "Forcas-explorer-" + UUID().uuidString, directoryHint: .isDirectory)
  private let path = ["Sources", "Application.swift"]
  private let rpc = ExplorerTransport()
  private var service: WorkspaceExplorerService {
    .init(transport: rpc, host: "peer", root: "/project", cache: .init(directory: folder))
  }
  override func tearDownWithError() throws {
    if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
  }

  func testSortedTreeLatestStateAndRemoteRevisionReuse() async throws {
    let explorer = service
    let children = try await explorer.children(at: [])
    XCTAssertEqual(children.map(\.name), ["Sources", "README.md"])
    let first = try await explorer.read(path, status: "M")
    XCTAssertFalse(first.cached)
    XCTAssertEqual(first.content, .text("import Foundation\nlet value = 2\n", markers: [2: "M"]))
    let cached = try await explorer.read(path, status: "M")
    let before = await rpc.reads
    XCTAssertTrue(cached.cached)
    XCTAssertEqual(cached.content, first.content)
    XCTAssertEqual(before, 1)
    let data = Data("import Foundation\nlet value = 3\n".utf8)
    await rpc.replace(data)
    let newer = try await explorer.read(path, status: "M")
    XCTAssertNotEqual(first.revision, newer.revision)
    XCTAssertEqual(newer.text, "import Foundation\nlet value = 3\n")
    XCTAssertFalse(newer.cached)
    do {
      _ = try await explorer.save(first, text: "replaced")
      XCTFail("Stale save was accepted")
    } catch OrcaFileProblem.changed {}
    let current = await rpc.content
    XCTAssertEqual(current, data)
  }

  func testReadCannotUsePartialOrUnsafeContent() async throws {
    let explorer = service
    for unsafe in [[], ["."], ["..", "passwd"], ["a/b"], ["a\\b"], ["\0"]] {
      do {
        _ = try await explorer.read(unsafe, status: nil)
        XCTFail("Invalid path accepted")
      } catch OrcaFileProblem.invalidPath {}
    }
    await rpc.invalidateNextRead()
    do {
      _ = try await explorer.read(path, status: nil)
      XCTFail("Read across two revisions")
    } catch OrcaFileProblem.changed {}
    await rpc.replace(Data([0xff, 0x00, 0x01]))
    let binary = try await explorer.read(path, status: nil)
    XCTAssertEqual(binary.content, .binary)
    XCTAssertNil(binary.text)
    let cached = try await explorer.read(path, status: "M")
    XCTAssertTrue(cached.cached)
    XCTAssertEqual(cached.url, binary.url)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(binary.url)), Data([0xff, 0, 1]))
    do {
      _ = try await explorer.save(binary, text: "replacement")
      XCTFail("A binary document must be read-only in the text editor")
    } catch OrcaFileProblem.unsupported {}
    let formats: [String: WorkspaceDocument.Content] = [
      "svg.png": .image, "slides.PDF": .pdf, "demo.mov": .video, "clip.mp3": .audio
    ]
    for (name, kind) in formats {
      let result = try await explorer.read([name], status: nil)
      XCTAssertEqual(result.content, kind)
      XCTAssertEqual(try Data(contentsOf: XCTUnwrap(result.url)), Data([0xff, 0, 1]))
    }
  }

  @MainActor
  func testLargeRemoteBinaryLoadsOnlyOnOpenAndKeepsItsSelectedRevision() async throws {
    let explorer = WorkspaceExplorer()
    let payload = Data(repeating: 0xaa, count: 8_388_609)
    await rpc.replace(payload)
    await explorer.bind(service)
    let file = WorkspaceFile(components: ["Build.zip"], isDirectory: false, canOpen: true)
    await explorer.select(file)
    let selected = try XCTUnwrap(explorer.document)
    XCTAssertEqual(selected.content, .binary)
    XCTAssertNil(selected.url)
    let beforeOpen = await rpc.reads
    XCTAssertEqual(beforeOpen, 0)
    let first = await explorer.binaryURL(for: selected.id)
    let cached = await explorer.binaryURL(for: selected.id)
    XCTAssertEqual(first, cached)
    let url = try XCTUnwrap(first)
    XCTAssertEqual(url.pathExtension, "zip")
    XCTAssertEqual(try Data(contentsOf: url), payload)
    let afterOpen = await rpc.reads
    XCTAssertEqual(afterOpen, 1)
    try FileManager.default.removeItem(at: url)
    await rpc.replace(Data([0x00, 0x01]))
    let stale = await explorer.binaryURL(for: selected.id)
    XCTAssertNil(stale)
    await explorer.select(file)
    let new = try XCTUnwrap(explorer.document)
    let oldRequest = await explorer.binaryURL(for: selected.id)
    XCTAssertNil(oldRequest)
    explorer.close()
    let closed = await explorer.binaryURL(for: new.id)
    XCTAssertNil(closed)
  }

  func testLocalBinaryOpensOriginalOnlyInsideSelectedWorkspace() async throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let root = folder.resolvingSymlinksInPath()
    let workspace = try XCTUnwrap(
      OrcaWorkspace([
        "worktreeId": "worktree", "hostId": "local", "path": .string(root.path)
      ]))
    let local = WorkspaceExplorerService(
      transport: rpc, host: "local", root: root.path, cache: .init(directory: root.appending(path: "cache")),
      localScope: .init(workspace: workspace, runtimeIsLocal: true))
    let raw = Data([0x41, 0x00, 0x42])
    let file = root.appending(path: "Notes.archive")
    try raw.write(to: file)
    await rpc.replace(raw)
    let doc = try await local.read(["Notes.archive"], status: nil)
    XCTAssertEqual(doc.content, .binary)
    XCTAssertFalse(doc.cached)
    XCTAssertEqual(doc.url, file)
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "cache").path))
    try FileManager.default.createSymbolicLink(
      at: root.appending(path: "other.archive"), withDestinationURL: file)
    do {
      _ = try await local.read(["other.archive"], status: nil)
      XCTFail("A symlink cannot be a preview target")
    } catch WorkspaceFileError.unsafe {}
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    do {
      _ = try await local.read(["Notes.archive"], status: nil)
      XCTFail("Executable files must not become external preview targets")
    } catch WorkspaceFileError.unsafe {}
  }

  @MainActor
  func testDirtyDocumentSurvivesRefreshSaveConflictAndSearch() async throws {
    let model = WorkspaceExplorer()
    await model.bind(service)
    let source = try XCTUnwrap(model.visibleFiles.first)
    XCTAssertTrue(source.isDirectory)
    await model.select(source)
    XCTAssertEqual(model.visibleFiles.map(\.name), ["Sources", "Application.swift", "README.md"])
    let hits = await model.search("ApSwi")
    XCTAssertEqual(hits.map(\.components), [path])
    await model.select(try XCTUnwrap(hits.first))
    let opened = try XCTUnwrap(model.document)
    model.changed(true, in: UUID())
    XCTAssertFalse(model.dirty)
    model.changed(true, in: opened.id)
    await model.select(try XCTUnwrap(model.visibleFiles.last))
    await rpc.replace(Data("new on disk".utf8))
    await model.refresh()
    XCTAssertEqual(model.document, opened)
    let saved = await model.save(id: opened.id, text: "changed draft")
    XCTAssertFalse(saved)
    XCTAssertTrue(model.dirty)
    XCTAssertEqual(model.issue, OrcaFileProblem.changed.localizedDescription)
    model.close()
    await model.select(try XCTUnwrap(model.visibleFiles.last))
    let newFile = try XCTUnwrap(model.document)
    model.changed(true, in: newFile.id)
    let success = await model.save(id: newFile.id, text: "new\nlines\n")
    XCTAssertTrue(success)
    XCTAssertEqual(model.document?.content, .text("new\nlines\n", markers: [1: "A", 2: "A"]))
    XCTAssertFalse(model.dirty)
    await model.bind(nil)
    XCTAssertNil(model.document)
    XCTAssertTrue(model.visibleFiles.isEmpty)
  }

  @MainActor
  func testInputWhileSavingDoesNotClearDirtyFlag() async throws {
    let model = WorkspaceExplorer()
    await model.bind(service)
    await model.select(try XCTUnwrap(model.visibleFiles.last))
    let id = try XCTUnwrap(model.document?.id)
    await rpc.saveDelay(.milliseconds(40))
    model.changed(true, in: id)
    let saving = Task { await model.save(id: id, text: "snapshot") }
    for _ in 0..<40 where !model.saving { await Task.yield() }
    XCTAssertTrue(model.saving)
    model.changed(true, in: id)
    let success = await saving.value
    XCTAssertTrue(success)
    XCTAssertTrue(model.dirty)
    XCTAssertFalse(model.saving)
    XCTAssertEqual(model.document?.text, "snapshot")
  }

  @MainActor
  func testAPageGetsThePicturesOfItsFolderAndNothingElse() async throws {
    let bytes = Data([0x89, 0x50, 0x4E, 0x47])
    await rpc.replace(bytes)
    let model = WorkspaceExplorer()
    let page = "<img src=\"%\">"
    func filled(_ source: String) async -> String {
      await model.filled(page.replacingOccurrences(of: "%", with: source), at: ["docs", "page.html"])
    }
    let unbound = await filled("a.png")
    XCTAssertEqual(unbound, "<img src=\"a.png\">")
    await model.bind(service)
    for source in ["a.png", "../shots/a%20b.png?v=1", "/project/a.png", "file:///project/a.png"] {
      let result = await filled(source)
      XCTAssertEqual(result, "<img src=\"data:image/png;base64,\(bytes.base64EncodedString())\">", source)
    }
    let before = await rpc.reads
    for source in ["../../a.png", "/etc/a.png", "file:///project/../etc/a.png"] {
      let result = await filled(source)
      XCTAssertTrue(result.contains("Image%20not%20found"), source)
    }
    let after = await rpc.reads
    XCTAssertEqual(after, before, "nothing outside of the folder is read")
  }

  @MainActor
  func testSensitiveRemoteBinaryNeverCachesOrOpensViaBinaryURL() async throws {
    let explorer = WorkspaceExplorer()
    let secret = Data([0x30, 0x82, 0x00, 0x01, 0xff])
    await rpc.replace(secret)
    await explorer.bind(service)
    let file = WorkspaceFile(components: ["certs", "signing.p12"], isDirectory: false, canOpen: true)
    await explorer.select(file)
    let selected = try XCTUnwrap(explorer.document)
    XCTAssertEqual(selected.content, .binary)
    XCTAssertNil(selected.url)
    XCTAssertFalse(selected.cached)
    let readsAfterSelect = await rpc.reads
    let resolved = await explorer.binaryURL(for: selected.id)
    XCTAssertNil(resolved)
    let readsAfterOpen = await rpc.reads
    XCTAssertEqual(
      readsAfterOpen, readsAfterSelect, "sensitive remote binary must not re-fetch for disk cache")
    XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
  }

  @MainActor
  func testObserveDocumentKeepsWatchingAfterMidPollEditAndClear() async throws {
    let model = WorkspaceExplorer()
    await model.bind(service)
    let file = WorkspaceFile(components: path, isDirectory: false, canOpen: true)
    await model.select(file)
    let initial = try XCTUnwrap(model.document)
    XCTAssertEqual(initial.text, "import Foundation\nlet value = 2\n")

    // Slow down stat/status so an edit occurs mid-poll while an external change is detected.
    await rpc.setWatchDelays(stat: .milliseconds(30), status: .milliseconds(30))
    let watcher = Task {
      await model.observeDocument(pollInterval: .milliseconds(15), tolerance: .zero)
    }
    defer { watcher.cancel() }

    await rpc.replace(Data("import Foundation\nlet value = 3\n".utf8))
    try await Task.sleep(for: .milliseconds(25))
    // User starts editing while stat/status is in flight: watcher must NOT exit or overwrite the draft.
    model.changed(true, in: initial.id)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(model.document?.id, initial.id)
    XCTAssertEqual(model.document?.text, "import Foundation\nlet value = 2\n")

    // User reverts edits so dirty clears (document.id is unchanged). The SAME watcher task must
    // still be alive and pick up the pending disk revision without needing a restart.
    await rpc.setWatchDelays(stat: .zero, status: .zero)
    model.changed(false, in: initial.id)
    for _ in 0..<40 where model.document?.text != "import Foundation\nlet value = 3\n" {
      try await Task.sleep(for: .milliseconds(15))
    }
    XCTAssertEqual(model.document?.text, "import Foundation\nlet value = 3\n")
    watcher.cancel()
  }
}
