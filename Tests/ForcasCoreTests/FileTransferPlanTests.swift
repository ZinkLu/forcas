import Darwin
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class FileTransferPlanTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("forcas-transfer-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDown() { try? FileManager.default.removeItem(at: root) }

  @discardableResult
  private func file(_ path: String, _ text: String = "x") throws -> URL {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
    return url
  }

  private func problem(_ work: () async throws -> Void) async -> OrcaTransferProblem? {
    do {
      try await work()
      return nil
    } catch { return error as? OrcaTransferProblem }
  }

  // MARK: - Names

  func testCopiesKeepTheExtension() {
    func names(_ name: String) -> [String] { (0...2).map { TransferName.candidate(name, $0) } }
    XCTAssertEqual(names("a.md"), ["a.md", "a copy.md", "a copy 2.md"])
    XCTAssertEqual(names("Makefile"), ["Makefile", "Makefile copy", "Makefile copy 2"])
    XCTAssertEqual(names(".env"), [".env", ".env copy", ".env copy 2"])
    XCTAssertEqual(names("a.tar.gz"), ["a.tar.gz", "a.tar copy.gz", "a.tar copy 2.gz"])
    XCTAssertEqual(names("报告.pdf"), ["报告.pdf", "报告 copy.pdf", "报告 copy 2.pdf"])
  }

  func testALongNameMakesRoomForItsNumber() {
    let long = String(repeating: "ä", count: 125) + ".txt"
    XCTAssertEqual(long.utf8.count, 254)
    let copy = TransferName.candidate(long, 12)
    XCTAssertLessThanOrEqual(copy.utf8.count, 255)
    XCTAssertTrue(copy.hasSuffix("ä copy 12.txt"))
    // More than 255 bytes after the last dot is no extension.
    let odd = "a." + String(repeating: "b", count: 252)
    XCTAssertTrue(TransferName.candidate(odd, 1).hasSuffix("b copy"))
    XCTAssertLessThanOrEqual(TransferName.candidate(odd, 1).utf8.count, 255)
  }

  func testAHostileNameStaysInItsFolder() {
    let names = [
      "../x", "a/b", "a\\b", ".", "..", "", "/", "\u{0}", "a\u{7}b\n", "photo\u{202E}gpj.exe", "\u{2028}",
      String(repeating: "n", count: 300), String(repeating: "长", count: 100) + ".txt",
      "e" + String(repeating: "\u{301}", count: 400), "\u{2066}..\u{2069}"
    ]
    for name in names {
      let safe = TransferName.safe(name)
      XCTAssertFalse(["", ".", ".."].contains(safe), name.debugDescription)
      XCTAssertLessThanOrEqual(safe.utf8.count, 255, name.debugDescription)
      let target = root.appendingPathComponent(safe).standardizedFileURL
      XCTAssertEqual(
        target.deletingLastPathComponent().path, root.standardizedFileURL.path, name.debugDescription)
    }
    XCTAssertEqual(TransferName.safe("../x"), "..x")
    XCTAssertEqual(TransferName.safe("photo\u{202E}gpj.exe"), "photogpj.exe")
    XCTAssertEqual(TransferName.safe("a\u{7}b\n"), "ab")
    XCTAssertEqual(TransferName.safe(".."), "untitled")
    XCTAssertEqual(TransferName.safe("👩‍👩‍👧 notes.md"), "👩‍👩‍👧 notes.md", "a joined emoji stays whole")
    XCTAssertTrue(TransferName.safe(String(repeating: "长", count: 100) + ".txt").hasSuffix("长.txt"))
  }

  func testNamesThatOnlyDifferInCaseGetTheirOwnFiles() {
    var taken = Set<String>()
    XCTAssertEqual(TransferName.claim("README", in: &taken), "README")
    XCTAssertEqual(TransferName.claim("readme", in: &taken), "readme copy")
    XCTAssertEqual(TransferName.claim("Readme", in: &taken), "Readme copy 2")
    XCTAssertEqual(TransferName.claim("caf\u{E9}", in: &taken), "café")
    XCTAssertEqual(TransferName.claim("cafe\u{301}", in: &taken), "cafe\u{301} copy")
  }

  // MARK: - Measuring an upload

  func testAFolderComesBeforeItsContentsAndLinksAreOnlyCounted() async throws {
    try file("docs/a.md", "one")
    try file("docs/deep/b.md", "four")
    try file("docs/.DS_Store")
    try file("docs/.env", "k")
    let secret = try file("secret")
    try FileManager.default.createSymbolicLink(
      at: root.appendingPathComponent("docs/link"), withDestinationURL: secret)
    XCTAssertEqual(mkfifo(root.appendingPathComponent("docs/pipe").path, 0o600), 0)
    let survey = try await UploadSurvey.read([root.appendingPathComponent("docs")])
    XCTAssertEqual(survey.items.map(\.name), ["docs", ".env", "a.md", "deep", "b.md"])
    XCTAssertEqual(survey.items.map(\.parent), [nil, 0, 0, 0, 3])
    XCTAssertEqual(survey.items.map(\.size), [nil, 1, 3, nil, 4])
    XCTAssertEqual(survey.links, 1)
    XCTAssertEqual(survey.bytes, 8)
  }

  func testNamesAreSentComposed() async throws {
    let url = try file("cafe\u{301}.md")
    let survey = try await UploadSurvey.read([url])
    XCTAssertEqual(Array(survey.items[0].name.unicodeScalars), Array("caf\u{E9}.md".unicodeScalars))
  }

  func testAnUploadHasLimits() async throws {
    let url = try file("a")
    var found = await problem { _ = try await UploadSurvey.read(Array(repeating: url, count: 257)) }
    XCTAssertEqual(found, .tooMany)
    let big = root.appendingPathComponent("big")
    XCTAssertTrue(FileManager.default.createFile(atPath: big.path, contents: nil))
    // These files are all hole and take no room.
    XCTAssertEqual(truncate(big.path, off_t(UploadLimit.file)), 0)
    let edge = try await UploadSurvey.read([big])
    XCTAssertEqual(edge.bytes, UploadLimit.file)
    found = await problem { _ = try await UploadSurvey.read(Array(repeating: big, count: 5)) }
    XCTAssertEqual(found, .tooMuch)
    XCTAssertEqual(truncate(big.path, off_t(UploadLimit.file) + 1), 0)
    found = await problem { _ = try await UploadSurvey.read([big]) }
    XCTAssertEqual(found, .tooLarge)
  }

  // MARK: - Reading and writing pieces

  func testASourceHasToStayTheFileThatWasOpened() async throws {
    let url = try file("a", "0123456789")
    let source = try LocalUploadSource(url)
    XCTAssertEqual(source.size, 10)
    let piece = try await source.read(from: 3, count: 4)
    XCTAssertEqual(piece, Data("3456".utf8))
    var found = await problem { _ = try await source.read(from: 8, count: 4) }
    XCTAssertEqual(found, .changed, "it is shorter than it was")
    // Same size, other content: the time tells.
    let handle = try FileHandle(forWritingTo: url)
    try await Task.sleep(for: .milliseconds(20))
    try handle.write(contentsOf: Data("X".utf8))
    try handle.close()
    found = await problem { _ = try await source.read(from: 0, count: 1) }
    XCTAssertEqual(found, .changed)
  }

  func testOnlyAPlainFileIsRead() async throws {
    let target = try file("real")
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let pipe = root.appendingPathComponent("pipe")
    XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
    for url in [link, pipe, root!, root.appendingPathComponent("gone")] {
      let found = await problem { _ = try LocalUploadSource(url) }
      XCTAssertEqual(found, .missing, url.lastPathComponent)
    }
  }

  func testPiecesLandInTheirPlaceBeyondFourGigabytes() throws {
    let url = root.appendingPathComponent("big")
    let landing = try LandingFile(creating: url)
    try landing.write(Data("end".utf8), at: 5_000_000_000)
    try landing.write(Data("start".utf8), at: 0)
    let info = try FileManager.default.attributesOfItem(atPath: url.path)
    XCTAssertEqual((info[.size] as? NSNumber)?.int64Value, 5_000_000_003)
    let handle = try FileHandle(forReadingFrom: url)
    XCTAssertEqual(try handle.read(upToCount: 5), Data("start".utf8))
    try handle.seek(toOffset: 5_000_000_000)
    XCTAssertEqual(try handle.read(upToCount: 9), Data("end".utf8))
    try handle.close()
  }

  func testALandingFileNeverOpensOneThatIsThere() async throws {
    let url = try file("a", "mine")
    let found = await problem { _ = try LandingFile(creating: url) }
    XCTAssertEqual(found, .nameTaken)
    XCTAssertEqual(try Data(contentsOf: url), Data("mine".utf8))
  }

  func testADownloadedFileIsMarked() throws {
    let url = root.appendingPathComponent("a")
    _ = try LandingFile(creating: url)
    var buffer = [UInt8](repeating: 0, count: 200)
    let count = getxattr(url.path, Quarantine.name, &buffer, buffer.count, 0, XATTR_NOFOLLOW)
    try XCTSkipIf(count < 0 && errno == ENOTSUP, "This disk keeps no attributes")
    let parts = String(decoding: buffer.prefix(max(0, count)), as: UTF8.self).components(separatedBy: ";")
    XCTAssertEqual(parts.count, 4)
    XCTAssertEqual(parts.first, "0081")
    XCTAssertEqual(parts.dropFirst(2).first, "Forcas")
    let time = Int(parts.dropFirst().first ?? "", radix: 16) ?? 0
    XCTAssertEqual(Double(time), Date().timeIntervalSince1970, accuracy: 60)
  }

  // MARK: - Where a download ends up

  func testADownloadNeverReplacesAFile() async throws {
    try file("target/a.md", "mine")
    try file("target/a copy.md", "mine too")
    let folder = root.appendingPathComponent("target", isDirectory: true)
    let next = try file("stage/a.md", "new")
    let settled = try await DownloadDestination.folder(folder).settle(next, named: "a.md")
    XCTAssertEqual(settled.lastPathComponent, "a copy 2.md")
    XCTAssertEqual(try Data(contentsOf: settled), Data("new".utf8))
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("a.md")), Data("mine".utf8))
    // A name that a drag promised is just as safe.
    let promised = folder.appendingPathComponent("a.md")
    let other = try file("stage/b.md", "new")
    let found = await problem {
      _ = try await DownloadDestination.file(promised, replacing: false).settle(other, named: "b.md")
    }
    XCTAssertEqual(found, .nameTaken)
    XCTAssertEqual(try Data(contentsOf: promised), Data("mine".utf8))
  }

  func testOnlyTheSavePanelReplaces() async throws {
    let target = try file("target/a.md", "old")
    let next = try file("stage/a.md", "new")
    let settled = try await DownloadDestination.file(target, replacing: true).settle(next, named: "a.md")
    XCTAssertEqual(settled, target)
    XCTAssertEqual(try Data(contentsOf: target), Data("new".utf8))
    // The panel also says "replace" when nothing is there yet.
    let free = root.appendingPathComponent("target/b.md")
    let second = try file("stage/b.md", "new")
    _ = try await DownloadDestination.file(free, replacing: true).settle(second, named: "b.md")
    XCTAssertEqual(try Data(contentsOf: free), Data("new".utf8))
  }

  func testAFolderThatIsGoneIsNamed() async throws {
    let next = try file("stage/a.md")
    let gone = root.appendingPathComponent("gone", isDirectory: true)
    var found = await problem { _ = try await DownloadDestination.folder(gone).settle(next, named: "a.md") }
    XCTAssertEqual(found, .folderMissing)
    found = await problem {
      _ = try await DownloadDestination.file(gone.appendingPathComponent("a.md"), replacing: true)
        .settle(next, named: "a.md")
    }
    XCTAssertEqual(found, .folderMissing)
  }

  func testAStageIsNewEachTimeAndTheDiskHasRoom() async throws {
    let destination = DownloadDestination.folder(root)
    let first = try await destination.makeStage()
    let second = try await destination.makeStage()
    XCTAssertNotEqual(first.standardizedFileURL.path, second.standardizedFileURL.path)
    for stage in [first, second] {
      XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: stage.path), [])
      try FileManager.default.removeItem(at: stage)
    }
    let space = await destination.freeSpace()
    XCTAssertGreaterThan(space ?? 0, 0)
    let named = await DownloadDestination.file(root.appendingPathComponent("new"), replacing: false)
      .freeSpace()
    XCTAssertGreaterThan(named ?? 0, 0, "the file does not have to exist")
  }
}
