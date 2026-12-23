import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// Uploads and downloads over connections of their own, against a server that can fail at any step.
@MainActor
final class FileTransferStoreTests: XCTestCase {
  private var root: URL!
  private var here: URL!
  private var target: URL!
  private var preferences: TestPreferences!
  private var stores: [FileTransferStore] = []
  private let workspace = OrcaWorkspace.Key(host: "local", worktree: "folder:f")

  override func setUp() async throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("forcas-transfer-" + UUID().uuidString, isDirectory: true)
    here = root.appendingPathComponent("here", isDirectory: true)
    target = root.appendingPathComponent("target", isDirectory: true)
    for folder in [here!, target!] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    preferences = TestPreferences()
  }

  override func tearDown() async throws {
    for store in stores { store.stop() }
    stores = []
    try? FileManager.default.removeItem(at: root)
  }

  private func makeStore(patience: Duration = .seconds(5)) -> FileTransferStore {
    let timing = FileTransferStore.Timing(
      patience: patience,
      backoff: ReconnectBackoff(baseDelaySeconds: 0.1, maxDelaySeconds: 0.1, jitterFraction: 0),
      pause: .milliseconds(5), doneUpload: .seconds(60), doneDownload: .seconds(60))
    let store = FileTransferStore(preferences: preferences, timing: timing)
    stores.append(store)
    return store
  }

  private func place(_ disk: RemoteDisk, host: String = "key") -> TransferPlace {
    TransferPlace(host: host, workspace: workspace, dial: { RemoteLine(disk) })
  }

  private func noise(_ count: Int, seed: Int = 31) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* seed &+ $0 >> 8) })
  }

  @discardableResult
  private func file(_ path: String, _ data: Data = Data("x".utf8)) throws -> URL {
    let url = here.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
    return url
  }

  private func arrived() throws -> [String] {
    try FileManager.default.subpathsOfDirectory(atPath: target.path).sorted()
  }

  private func read(_ path: String) throws -> Data {
    try Data(contentsOf: target.appendingPathComponent(path))
  }

  /// Where a download keeps its files until they are complete. Only the job can say. macOS can refuse to
  /// list the folder around it, and then a search there finds nothing even if something was left behind.
  private func stage(of row: FileTransfer, in store: FileTransferStore) throws -> URL {
    let job = try XCTUnwrap(store.jobs[row.id]?.job as? DownloadJob)
    return try XCTUnwrap(job.stage)
  }

  private func isThere(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

  private func end(_ row: FileTransfer) async throws { try await until { !row.isActive } }

  // MARK: - Downloads

  func testADownloadUsesAConnectionOfItsOwnAndClosesIt() async throws {
    let bytes = noise(OrcaFileTransfer.downloadPiece * 2 + 5)
    let disk = RemoteDisk(["docs/a.bin": bytes], folders: ["docs"])
    let store = makeStore()
    let row = store.download(["docs", "a.bin"], isFolder: false, from: place(disk), to: .folder(target))
    XCTAssertEqual(row.state, .queued)
    XCTAssertNil(row.percent)
    try await end(row)
    XCTAssertEqual(row.state, .done)
    XCTAssertEqual(row.percent, 100)
    XCTAssertEqual(row.file, target.appendingPathComponent("a.bin"))
    XCTAssertEqual(try read("a.bin"), bytes)
    try await until { await disk.open.isEmpty }
    let dialed = await disk.dialed
    XCTAssertEqual(dialed, 1)
    XCTAssertEqual(store.rows(on: "key").count, 1)
    XCTAssertTrue(store.rows(on: "other").isEmpty)
  }

  func testAFolderArrivesWithEverythingButItsLinks() async throws {
    let disk = RemoteDisk(
      [
        "s/README": Data("1".utf8), "s/readme": Data("2".utf8), "s/in/deep/x": Data(),
        "s/.env": Data("k".utf8)
      ],
      folders: ["s", "s/in", "s/in/deep", "s/none"], links: ["s/link", "s/in/link"])
    let store = makeStore()
    let row = store.download(["s"], isFolder: true, from: place(disk), to: .folder(target))
    try await end(row)
    XCTAssertEqual(row.state, .done)
    XCTAssertEqual(
      try arrived(),
      ["s", "s/.env", "s/README", "s/in", "s/in/deep", "s/in/deep/x", "s/none", "s/readme copy"],
      "two names that a Mac can't keep apart get two files")
    XCTAssertEqual(try read("s/readme copy"), Data("2".utf8))
    XCTAssertEqual(row.detail, "2 links skipped")
    XCTAssertNil(row.note)
  }

  func testNamesFromTheServerAreCleanedOnTheirWay() async throws {
    let odd = "s/photo\u{202E}gpj.exe"
    let disk = RemoteDisk(
      [odd: Data("1".utf8), "s/a\nb": Data("2".utf8), "s/ab": Data("3".utf8), "s/..": Data("4".utf8)],
      folders: ["s"])
    let row = makeStore().download(["s"], isFolder: true, from: place(disk), to: .folder(target))
    try await end(row)
    XCTAssertEqual(row.state, .done)
    XCTAssertEqual(try arrived(), ["s", "s/ab", "s/ab copy", "s/photogpj.exe"])
    XCTAssertEqual(try read("s/photogpj.exe"), Data("1".utf8))
    let asked = await disk.paths("files.readChunk")
    XCTAssertTrue(asked.contains(odd), "the server still knows it by its own name")
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["here", "target"])
  }

  func testADownloadGoesOnWhereItStopped() async throws {
    let bytes = noise(OrcaFileTransfer.downloadPiece * 6)
    let disk = RemoteDisk(["a": bytes])
    await disk.fail("files.readChunk", .lose, after: 3)
    let store = makeStore()
    let row = store.download(["a"], isFolder: false, from: place(disk), to: .folder(target))
    try await end(row)
    XCTAssertEqual(row.state, .done)
    XCTAssertEqual(try read("a"), bytes)
    let dialed = await disk.dialed
    XCTAssertEqual(dialed, 2)
    let reads = await disk.count("files.readChunk")
    XCTAssertLessThanOrEqual(reads, 8, "only the two pieces on their way are fetched again")
  }

  func testALineThatKeepsBreakingIsFineWhileSomethingArrives() async throws {
    let bytes = noise(OrcaFileTransfer.downloadPiece * 8)
    let disk = RemoteDisk(["a": bytes])
    // About one piece gets through on each connection.
    for _ in 0..<8 { await disk.fail("files.readChunk", .lose, after: 1) }
    let row = makeStore().download(["a"], isFolder: false, from: place(disk), to: .folder(target))
    try await end(row)
    XCTAssertEqual(row.state, .done)
    XCTAssertEqual(try read("a"), bytes)
    let dialed = await disk.dialed
    XCTAssertGreaterThan(dialed, 5)
  }

  func testALineThatLetsNothingThroughIsGivenUp() async throws {
    let disk = RemoteDisk(["a": noise(10)])
    for _ in 0..<20 { await disk.fail("files.readChunk", .lose) }
    let row = makeStore().download(["a"], isFolder: false, from: place(disk), to: .folder(target))
    try await end(row)
    XCTAssertEqual(row.state, .failed(.disconnected))
    let dialed = await disk.dialed
    XCTAssertEqual(dialed, 5)
  }

  func testAHostThatStaysAwayFailsTheRowAndRetryFetchesTheRest() async throws {
    let bytes = noise(OrcaFileTransfer.downloadPiece * 4)
    let disk = RemoteDisk(["a": bytes])
    await disk.fail("files.readChunk", .first { $0.leave() }, after: 2)
    let store = makeStore(patience: .milliseconds(250))
    let row = store.download(["a"], isFolder: false, from: place(disk), to: .folder(target))
    try await end(row)
    XCTAssertEqual(row.state, .failed(.disconnected))
    XCTAssertEqual(row.percent, 50, "the bar stays where it was")
    XCTAssertEqual(row.note, "Connection lost")
    XCTAssertTrue(row.canRetry)
    XCTAssertEqual(try arrived(), [], "nothing half finished shows up")
    let before = await disk.count("files.readChunk")
    await disk.comeBack()
    store.retry(row)
    XCTAssertTrue(row.isActive)
    try await end(row)
    XCTAssertEqual(row.state, .done)
    XCTAssertEqual(try read("a"), bytes)
    let after = await disk.count("files.readChunk")
    XCTAssertLessThan(after - before, 4, "finished pieces stay")
  }

  func testAFileThatChangedIsFetchedAgainFromTheStart() async throws {
    let disk = RemoteDisk(["a": noise(OrcaFileTransfer.downloadPiece * 5)])
    let next = noise(OrcaFileTransfer.downloadPiece * 5, seed: 17)
    await disk.fail("files.readChunk", .first { $0.write(next, to: "a") }, after: 2)
    let store = makeStore()
    let row = store.download(["a"], isFolder: false, from: place(disk), to: .folder(target))
    try await end(row)
    XCTAssertEqual(row.state, .failed(.changed))
    XCTAssertEqual(row.note, "File changed")
    store.retry(row)
    try await end(row)
    XCTAssertEqual(row.state, .done)
    XCTAssertEqual(try read("a"), next)
  }

  func testAPreviewOfThisVersionIsCopied() async throws {
    let disk = RemoteDisk(["a.md": Data("text".utf8)])
    let preview = try file("cached", Data("text".utf8))
    try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: preview.path)
    var place = place(disk)
    place.preview = { path, revision, size in
      path == ["a.md"] && revision.hasPrefix("1.0:") && size == 4 ? preview : nil
    }
    let store = makeStore()
    let row = store.download(["a.md"], isFolder: false, from: place, to: .folder(target))
    try await end(row)
    XCTAssertEqual(try read("a.md"), Data("text".utf8))
    let reads = await disk.count("files.readChunk")
    XCTAssertEqual(reads, 0)
    let mode = try FileManager.default.attributesOfItem(atPath: target.appendingPathComponent("a.md").path)[
      .posixPermissions]
    XCTAssertEqual(
      (mode as? NSNumber)?.intValue, 0o644, "the cache keeps its copy to itself, this one is a file")
    XCTAssertTrue(FileManager.default.fileExists(atPath: preview.path))
  }

  func testAFullDiskIsNoticedBeforeAnythingIsFetched() async throws {
    let disk = RemoteDisk(["a": Data([1])])
    await disk.announce(1 << 60, for: "a")
    let row = makeStore().download(["a"], isFolder: false, from: place(disk), to: .folder(target))
    try await end(row)
    XCTAssertEqual(row.state, .failed(.noSpace))
    XCTAssertEqual(row.note, "Not enough space")
    let reads = await disk.count("files.readChunk")
    XCTAssertEqual(reads, 0)
  }

  func testACancelledDownloadLeavesNothingBehind() async throws {
    let disk = RemoteDisk(["s/a": noise(1000), "s/b": noise(1000)], folders: ["s"])
    await disk.hold("files.readChunk")
    let store = makeStore()
    let row = store.download(["s"], isFolder: true, from: place(disk), to: .folder(target))
    try await until { await disk.waits("files.readChunk") == 2 }
    XCTAssertEqual(row.state, .running)
    let stage = try stage(of: row, in: store)
    let unfinished = try FileManager.default.subpathsOfDirectory(atPath: stage.path)
    XCTAssertEqual(unfinished.sorted(), ["s", "s/a", "s/b"])
    XCTAssertEqual(try arrived(), [], "nothing half finished shows up")
    store.cancel(row)
    XCTAssertEqual(row.state, .cancelled)
    XCTAssertTrue(store.rows.isEmpty)
    try await until { !isThere(stage) }
    XCTAssertEqual(try arrived(), [])
    try await until { await disk.open.isEmpty }
    XCTAssertEqual(row.state, .cancelled)
  }

  func testUnfinishedFilesStayOnlyWhileTheyAreOfUse() async throws {
    let disk = RemoteDisk(["a": noise(1000)])
    let store = makeStore()
    await disk.hold("files.readChunk")
    let first = store.download(["a"], isFolder: false, from: place(disk), to: .folder(target))
    try await until { await disk.waits("files.readChunk") == 1 }
    let used = try stage(of: first, in: store)
    XCTAssertTrue(isThere(used.appendingPathComponent("a")))
    await disk.release("files.readChunk")
    try await end(first)
    XCTAssertEqual(first.state, .done)
    try await until { !isThere(used) }

    await disk.fail("files.readChunk", .refuse("EIO: i/o error"))
    let second = store.download(["a"], isFolder: false, from: place(disk), to: .folder(target))
    try await end(second)
    XCTAssertTrue(second.canRetry)
    let kept = try stage(of: second, in: store)
    XCTAssertTrue(isThere(kept.appendingPathComponent("a")), "Retry goes on with it")
    store.dismiss(second)
    try await until { !isThere(kept) }
    XCTAssertEqual(try arrived(), ["a"])
  }

  func testADragGetsItsFileOrTheReason() async throws {
    let disk = RemoteDisk(["a": Data("1".utf8), "b": noise(1000)])
    let store = makeStore()
    let promised = target.appendingPathComponent("promised")
    let first = store.download(
      ["a"], isFolder: false, from: place(disk), to: .file(promised, replacing: false))
    let landed = try await first.finished()
    XCTAssertEqual(landed, promised)
    XCTAssertEqual(try read("promised"), Data("1".utf8))

    await disk.hold("files.readChunk")
    let second = store.download(["b"], isFolder: false, from: place(disk), to: .folder(target))
    let waiting = Task { try await second.finished() }
    try await until { await disk.waits("files.readChunk") == 1 }
    store.cancel(second)
    do {
      _ = try await waiting.value
      XCTFail("it was cancelled")
    } catch { XCTAssertEqual((error as? CocoaError)?.code, .userCancelled) }

    let third = store.download(["gone"], isFolder: false, from: place(disk), to: .folder(target))
    do {
      _ = try await third.finished()
      XCTFail("there is no such file")
    } catch { XCTAssertEqual(error as? OrcaTransferProblem, .missing) }
    XCTAssertFalse(third.canRetry)
  }

  // MARK: - Uploads

  func testAnUploadTakesTheNextFreeName() async throws {
    let disk = RemoteDisk(["docs/a.md": Data("mine".utf8), "docs/a copy.md": Data()], folders: ["docs"])
    let store = makeStore()
    var places: [TransferPlace] = []
    store.onArrival = { places.append($0) }
    let row = store.upload([try file("a.md", Data("new".utf8))], to: ["docs"], in: place(disk))
    XCTAssertEqual(row.title, "a.md")
    try await end(row)
    XCTAssertEqual(row.state, .done)
    XCTAssertEqual(row.added, [["docs", "a copy 2.md"]])
    let files = await disk.files
    XCTAssertEqual(files["docs/a copy 2.md"], Data("new".utf8))
    XCTAssertEqual(files["docs/a.md"], Data("mine".utf8))
    XCTAssertEqual(places.count, 1)
    XCTAssertEqual(places.first?.workspace, workspace)
    let asked = await disk.count("files.pathsExist")
    XCTAssertEqual(asked, 1, "ten names are looked up at once")
    try await until { await disk.open.isEmpty }
  }

  func testOnlyTheOutermostFolderGetsAnotherName() async throws {
    let disk = RemoteDisk([:], folders: ["docs"])
    let bytes = noise(200_000)
    try file("docs/a", bytes)
    try file("docs/in/deep/b", Data())
    let link = here.appendingPathComponent("docs/link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: here)
    let row = makeStore().upload([here.appendingPathComponent("docs")], to: [], in: place(disk))
    try await end(row)
    XCTAssertEqual(row.state, .done)
    XCTAssertEqual(row.note, "1 link skipped")
    let made = await disk.paths("files.createDirNoClobber")
    XCTAssertEqual(made, ["docs copy", "docs copy/in", "docs copy/in/deep"])
    let files = await disk.files
    XCTAssertEqual(files, ["docs copy/a": bytes, "docs copy/in/deep/b": Data()])
    XCTAssertEqual(row.added, [["docs copy"]])
  }

  func testTwoFilesMoveAtOnceWhenNobodyElseWaits() async throws {
    let disk = RemoteDisk()
    let urls = try (0..<5).map { try file("f\($0)", noise(100_000)) }
    await disk.hold("files.saveChunk")
    let row = makeStore().upload(urls, to: [], in: place(disk))
    XCTAssertEqual(row.title, "5 files")
    try await until { await disk.waits("files.saveChunk") == 2 }
    await disk.release("files.saveChunk")
    try await end(row)
    let files = await disk.files.count
    XCTAssertEqual(files, 5)
    let begun = await disk.count("files.uploadBegin")
    XCTAssertEqual(begun, 5, "the host refuses a third one at a time, and it would be tried again")
    let dialed = await disk.dialed
    XCTAssertEqual(dialed, 1)
  }

  func testALostLastAnswerDoesNotMakeACopy() async throws {
    let disk = RemoteDisk()
    await disk.fail("files.uploadCommit", .loseAnswer)
    let row = makeStore().upload([try file("a", Data("1".utf8))], to: [], in: place(disk))
    try await end(row)
    XCTAssertEqual(row.state, .done)
    let files = await disk.files
    XCTAssertEqual(files, ["a": Data("1".utf8)])
    let begun = await disk.count("files.uploadBegin")
    XCTAssertEqual(begun, 1, "it was there already")
  }

  func testALostLastStepIsDoneAgain() async throws {
    let disk = RemoteDisk()
    await disk.fail("files.uploadCommit", .lose)
    let row = makeStore().upload([try file("a", Data("1".utf8))], to: [], in: place(disk))
    try await end(row)
    XCTAssertEqual(row.state, .done)
    let files = await disk.files
    XCTAssertEqual(files, ["a": Data("1".utf8)])
    let looks = await disk.count("files.stat")
    XCTAssertEqual(looks, 2, "the host may have needed a moment")
    let begun = await disk.count("files.uploadBegin")
    XCTAssertEqual(begun, 2)
  }

  func testSomebodyElsesFileIsNotTakenForTheUpload() async throws {
    let disk = RemoteDisk()
    await disk.fail("files.uploadCommit", .lose)
    await disk.hold("files.stat")
    let store = makeStore()
    let row = store.upload([try file("a.md", Data("mine".utf8))], to: [], in: place(disk))
    try await until { await disk.waits("files.stat") == 1 }
    await disk.write(Data("somebody else’s".utf8), to: "a.md")
    await disk.release("files.stat")
    try await end(row)
    XCTAssertEqual(row.state, .done)
    let files = await disk.files
    XCTAssertEqual(files["a.md"], Data("somebody else’s".utf8))
    XCTAssertEqual(files["a copy.md"], Data("mine".utf8))
    XCTAssertEqual(row.added, [["a copy.md"]])
  }

  func testANameThatIsTakenInTheMeantimeIsChangedToo() async throws {
    let disk = RemoteDisk()
    await disk.hold("files.uploadBegin")
    let row = makeStore().upload([try file("a.md", Data("mine".utf8))], to: [], in: place(disk))
    try await until { await disk.waits("files.uploadBegin") == 1 }
    await disk.write(Data(), to: "a.md")
    await disk.release("files.uploadBegin")
    try await end(row)
    let files = await disk.files
    XCTAssertEqual(files, ["a.md": Data(), "a copy.md": Data("mine".utf8)])
  }

  func testTwoUploadsOfOneNameGetTwoNames() async throws {
    let disk = RemoteDisk()
    let store = makeStore()
    let url = try file("a.md", Data("1".utf8))
    let rows = [store.upload([url], to: [], in: place(disk)), store.upload([url], to: [], in: place(disk))]
    for row in rows { try await end(row) }
    let files = await disk.files
    XCTAssertEqual(Set(files.keys), ["a.md", "a copy.md"])
    XCTAssertEqual(Set(rows.flatMap(\.added)), [["a.md"], ["a copy.md"]])
  }

  func testAHostThatIgnoresCaseStillGetsBothFiles() async throws {
    let disk = RemoteDisk()
    await disk.ignoreCase()
    try file("s/README", Data("1".utf8))
    try file("s/readme", Data("2".utf8))
    let names = try FileManager.default.contentsOfDirectory(atPath: here.appendingPathComponent("s").path)
    try XCTSkipIf(names.count < 2, "This disk ignores case")
    let row = makeStore().upload([here.appendingPathComponent("s")], to: [], in: place(disk))
    try await end(row)
    XCTAssertEqual(row.state, .done)
    let files = await disk.files
    XCTAssertEqual(files.count, 2)
    XCTAssertEqual(Set(files.values), [Data("1".utf8), Data("2".utf8)])
  }

  func testAnOldHostGetsNothing() async throws {
    let disk = RemoteDisk()
    await disk.setFeatures([])
    let row = makeStore().upload([try file("a")], to: [], in: place(disk))
    try await end(row)
    XCTAssertEqual(row.state, .failed(.needsUpdate))
    XCTAssertEqual(row.note, "Update Orca")
    let methods = await Set(disk.calls.map(\.method))
    XCTAssertEqual(methods, ["status.get"])
  }

  func testABusyHostKeepsTheRowInTheQueue() async throws {
    let disk = RemoteDisk()
    for _ in 0..<40 { await disk.fail("files.uploadBegin", .refuse("staged_save_limit")) }
    let row = makeStore().upload([try file("a")], to: [], in: place(disk))
    try await until { await disk.count("files.uploadBegin") > 2 }
    try await until { row.state == .queued }
    XCTAssertNil(row.problem)
    try await end(row)
    XCTAssertEqual(row.state, .done)
  }

  func testRetrySendsOnlyWhatIsMissing() async throws {
    let disk = RemoteDisk()
    for name in ["a", "b", "c", "d"] { try file("s/" + name, Data(name.utf8)) }
    await disk.fail("files.uploadCommit", .refuse("Something broke"), after: 2)
    let store = makeStore()
    let row = store.upload([here.appendingPathComponent("s")], to: [], in: place(disk))
    try await end(row)
    XCTAssertEqual(row.state, .failed(.other(detail: "Something broke")))
    XCTAssertEqual(row.note, "Upload failed")
    XCTAssertEqual(row.detail, "Something broke")
    let first = await disk.files.count
    XCTAssertLessThan(first, 4)
    store.retry(row)
    try await end(row)
    XCTAssertEqual(row.state, .done)
    let files = await disk.files
    XCTAssertEqual(files.count, 4)
    XCTAssertTrue(files.keys.allSatisfy { $0.hasPrefix("s/") }, "\(files.keys)")
    let folders = await disk.count("files.createDirNoClobber")
    XCTAssertEqual(folders, 1)
    let commits = await disk.count("files.uploadCommit")
    XCTAssertEqual(commits, 5)
  }

  func testAFileThatChangesWhileItIsSentIsNotKept() async throws {
    let disk = RemoteDisk()
    let url = try file("a", noise(400_000))
    await disk.hold("files.saveChunk")
    let store = makeStore()
    let row = store.upload([url], to: [], in: place(disk))
    try await until { await disk.waits("files.saveChunk") == 1 }
    // Most apps put another file there. The one being sent stays what it was.
    try noise(500_000).write(to: url, options: .atomic)
    await disk.release("files.saveChunk")
    try await end(row)
    XCTAssertEqual(row.state, .done)
    let sent = await disk.files["a"]
    XCTAssertEqual(sent, noise(400_000))

    let open = try FileHandle(forWritingTo: url)
    await disk.hold("files.saveChunk")
    let next = store.upload([url], to: [], in: place(disk))
    try await until { await disk.waits("files.saveChunk") == 1 }
    try open.write(contentsOf: Data("changed".utf8))
    try open.close()
    await disk.release("files.saveChunk")
    try await end(next)
    XCTAssertEqual(next.state, .failed(.changed))
    let files = await disk.files.count
    XCTAssertEqual(files, 1)
    let aborts = await disk.count("files.saveAbort")
    XCTAssertEqual(aborts, 1)
    store.retry(next)
    try await end(next)
    XCTAssertEqual(next.state, .done)
    let copy = await disk.files["a copy"]
    XCTAssertEqual(copy, try Data(contentsOf: url))
  }

  // MARK: - Uploads that write beside the final name

  func testALostPieceStartsANewHiddenFile() async throws {
    let disk = RemoteDisk()
    await disk.setFeatures([.fileMutations])
    await disk.fail("files.writeBase64Chunk", .lose, after: 1)
    let bytes = noise(300_000)
    let row = makeStore().upload([try file("big", bytes)], to: [], in: place(disk))
    try await end(row)
    XCTAssertEqual(row.state, .done)
    let files = await disk.files
    XCTAssertEqual(files, ["big": bytes], "the first hidden file is gone")
    let names = await Set(disk.paths("files.writeBase64Chunk"))
    XCTAssertEqual(names.count, 2)
    XCTAssertEqual(preferences.lists["transfers.leftovers"], [])
  }

  func testARefusedPieceLeavesNoHiddenFile() async throws {
    let disk = RemoteDisk()
    await disk.setFeatures([.fileMutations])
    await disk.fail("files.writeBase64Chunk", .refuse("EIO: i/o error"), after: 1)
    let store = makeStore()
    let bytes = noise(300_000)
    let row = store.upload([try file("big", bytes)], to: [], in: place(disk))
    try await end(row)
    XCTAssertEqual(row.state, .failed(.other(detail: "EIO: i/o error")))
    try await until { await disk.files.isEmpty }
    try await until { await disk.open.isEmpty }
    store.retry(row)
    try await end(row)
    XCTAssertEqual(row.state, .done)
    let files = await disk.files
    XCTAssertEqual(files, ["big": bytes])
  }

  func testAHiddenFileIsDeletedOnceTheHostIsBack() async throws {
    let disk = RemoteDisk()
    await disk.setFeatures([.fileMutations])
    await disk.fail("files.writeBase64Chunk", .first { $0.leave() }, after: 1)
    let store = makeStore(patience: .milliseconds(200))
    let row = store.upload([try file("big", noise(300_000))], to: [], in: place(disk))
    try await end(row)
    XCTAssertEqual(row.state, .failed(.disconnected))
    XCTAssertEqual(preferences.lists["transfers.leftovers"]?.count, 1)
    let left = await disk.hidden.count
    XCTAssertEqual(left, 1)
    // While it stays away nothing is lost.
    await store.clean("key") { RemoteLine(disk) }
    XCTAssertEqual(preferences.lists["transfers.leftovers"]?.count, 1)

    // Forcas starts again and knows the file from its preferences.
    await disk.comeBack()
    let next = makeStore()
    await next.clean("another") { RemoteLine(disk) }
    var hidden = await disk.hidden.count
    XCTAssertEqual(hidden, 1, "it lies on one host only")
    await next.clean("key") { RemoteLine(disk) }
    hidden = await disk.hidden.count
    XCTAssertEqual(hidden, 0)
    XCTAssertEqual(preferences.lists["transfers.leftovers"], [])
    try await until { await disk.open.isEmpty }
    let dialed = await disk.dialed
    await next.clean("key") { RemoteLine(disk) }
    let later = await disk.dialed
    XCTAssertEqual(later, dialed, "there is nothing left to do")
  }

  func testACancelledLargeUploadDeletesItsHiddenFile() async throws {
    let disk = RemoteDisk()
    await disk.setFeatures([.fileMutations])
    await disk.fail("files.writeBase64Chunk", .first { $0.hold("files.writeBase64Chunk") })
    let store = makeStore()
    let row = store.upload([try file("big", noise(300_000))], to: [], in: place(disk))
    try await until { await disk.waits("files.writeBase64Chunk") == 1 }
    var hidden = await disk.hidden.count
    XCTAssertEqual(hidden, 1)
    store.cancel(row)
    try await until { await disk.open.isEmpty }
    hidden = await disk.hidden.count
    XCTAssertEqual(hidden, 0)
    XCTAssertEqual(row.state, .cancelled)
    let files = await disk.files
    XCTAssertEqual(files, [:])
  }

  // MARK: - The queue

  func testTwoMoveAndTheThirdWaits() async throws {
    let disk = RemoteDisk(["a": noise(10), "b": noise(10), "c": noise(10)])
    await disk.hold("files.readChunk")
    let store = makeStore()
    let rows = ["a", "b", "c"].map {
      store.download([$0], isFolder: false, from: place(disk), to: .folder(target))
    }
    try await until { await disk.waits("files.readChunk") == 2 }
    XCTAssertEqual(rows.map(\.state), [.running, .running, .queued])
    // Another host has places of its own.
    let other = RemoteDisk(["d": noise(10)])
    let fourth = store.download(
      ["d"], isFolder: false, from: place(other, host: "other"), to: .folder(target))
    try await end(fourth)
    XCTAssertEqual(rows[2].state, .queued)
    // A row that waits goes away at once.
    store.cancel(rows[2])
    XCTAssertEqual(rows[2].state, .cancelled)
    XCTAssertEqual(store.rows.count, 3)
    await disk.release("files.readChunk")
    for row in rows.prefix(2) { try await end(row) }
    XCTAssertEqual(try arrived(), ["a", "b", "d"])
    let dialed = await disk.dialed
    XCTAssertEqual(dialed, 1, "all rows of a host share its one connection")
  }

  func testAFolderLeavesThePlaceToTheNextRow() async throws {
    var files = Dictionary(uniqueKeysWithValues: (0..<6).map { ("s/f\($0)", noise(10)) })
    files["z"] = noise(10)
    let disk = RemoteDisk(files, folders: ["s"])
    await disk.hold("files.readChunk")
    let store = makeStore()
    let folder = store.download(["s"], isFolder: true, from: place(disk), to: .folder(target))
    try await until { await disk.waits("files.readChunk") == 2 }
    let single = store.download(["z"], isFolder: false, from: place(disk), to: .folder(target))
    XCTAssertEqual(single.state, .queued)
    // Every file begins with this question, so the next two stop there.
    await disk.hold("files.stat")
    await disk.release("files.readChunk")
    try await until { await disk.waits("files.stat") == 2 }
    let asked = await disk.paths("files.stat")
    XCTAssertEqual(Set(asked.dropFirst(2)), ["s/f2", "z"], "it does not wait for the whole folder")
    await disk.release("files.stat")
    try await end(single)
    try await end(folder)
    XCTAssertEqual([folder.state, single.state], [.done, .done])
  }

  func testEachStateCanBeCancelledButTheLast() async throws {
    let disk = RemoteDisk()
    let store = makeStore()
    let url = try file("a", noise(100_000))
    for method in ["files.pathsExist", "files.uploadBegin", "files.saveChunk"] {
      await disk.hold(method)
      let row = store.upload([url], to: [], in: place(disk))
      try await until { await disk.waits(method) == 1 }
      XCTAssertEqual(row.state, method == "files.pathsExist" ? .preparing : .running)
      XCTAssertTrue(row.canCancel)
      store.cancel(row)
      XCTAssertTrue(store.rows.isEmpty)
      await disk.release(method)
      try await until { await disk.open.isEmpty }
      XCTAssertEqual(row.state, .cancelled)
    }
    var files = await disk.files.count
    XCTAssertEqual(files, 0)
    await disk.hold("files.uploadCommit")
    let last = store.upload([url], to: [], in: place(disk))
    try await until { await disk.waits("files.uploadCommit") == 1 }
    try await until { last.state == .finishing }
    XCTAssertEqual(last.percent, 99)
    XCTAssertFalse(last.canCancel)
    store.cancel(last)
    XCTAssertEqual(store.rows.count, 1)
    await disk.release("files.uploadCommit")
    try await end(last)
    XCTAssertEqual(last.state, .done)
    files = await disk.files.count
    XCTAssertEqual(files, 1)
  }

  func testFinishedRowsLeaveByThemselvesUnlessThePointerIsOnThem() async throws {
    let disk = RemoteDisk(["a": noise(1)])
    let timing = FileTransferStore.Timing(doneUpload: .milliseconds(20), doneDownload: .milliseconds(20))
    let store = FileTransferStore(preferences: preferences, timing: timing)
    stores.append(store)
    let first = store.upload([try file("b")], to: [], in: place(disk))
    try await until { store.rows.isEmpty }
    XCTAssertEqual(first.state, .done)
    // The pointer comes right after the end, or was there before.
    for isEarly in [false, true] {
      let row = store.download(["a"], isFolder: false, from: place(disk), to: .folder(target))
      if isEarly { store.hold(row, true) }
      // Comes back at once. `end` looks only now and then, and by then the row can be gone.
      _ = try await row.finished()
      if !isEarly { store.hold(row, true) }
      try await Task.sleep(for: .milliseconds(80))
      XCTAssertEqual(store.rows.count, 1, "early: \(isEarly)")
      store.hold(row, false)
      try await until { store.rows.isEmpty }
    }
    // A failure stays until somebody takes it away.
    let third = store.download(["none"], isFolder: false, from: place(disk), to: .folder(target))
    try await end(third)
    try await Task.sleep(for: .milliseconds(80))
    XCTAssertEqual(store.rows.count, 1)
    store.dismiss(third)
    XCTAssertTrue(store.rows.isEmpty)
  }

  func testARemovedHostTakesItsTransfersAlongAndIsLeftAlone() async throws {
    let disk = RemoteDisk()
    await disk.setFeatures([.fileMutations])
    await disk.hold("files.writeBase64Chunk")
    let store = makeStore()
    let row = store.upload([try file("a", noise(10))], to: [], in: place(disk))
    try await until { await disk.waits("files.writeBase64Chunk") == 1 }
    store.keep(only: ["key"])
    XCTAssertEqual(store.rows.count, 1)
    store.keep(only: ["other"])
    XCTAssertTrue(store.rows.isEmpty)
    XCTAssertEqual(row.state, .cancelled)
    try await until { await disk.open.isEmpty }
    try await Task.sleep(for: .milliseconds(150))
    let dialed = await disk.dialed
    XCTAssertEqual(dialed, 1)
  }
}
