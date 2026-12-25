import XCTest
import os

@testable import OrcaProtocol

/// A host with files in memory. It checks what the real one checks.
private actor FileHost: OrcaUnaryRpcTransport {
  var files: [String: Data]
  var stamps: [String: Int64] = [:]
  private(set) var calls: [(method: String, params: [String: JSONValue])] = []
  private var saves: [String: (path: String, total: Int, data: Data)] = [:]
  private var failures: [String: [OrcaRpcError]] = [:]
  private var finishesUnheard = Set<String>()
  private var shortReads = false
  private(set) var reading = 0
  private(set) var mostReading = 0
  private var company = 1
  private var isCut = false

  init(_ files: [String: Data] = [:]) { self.files = files }

  func fail(_ method: String, _ errors: OrcaRpcError...) { failures[method, default: []] += errors }
  /// The host does the work, and its answer is lost.
  func loseAnswer(_ method: String) { finishesUnheard.insert(method) }
  func change(_ path: String) { stamps[path, default: 1] += 1 }
  func readShort() { shortReads = true }
  /// Reads wait until so many have come at once, but not forever.
  func gather(_ count: Int) { company = count }
  /// No read gets an answer until this is taken back.
  func cut(_ isCut: Bool) { self.isCut = isCut }
  func count(_ method: String) -> Int { calls.filter { $0.method == method }.count }
  func params(_ method: String) -> [[String: JSONValue]] {
    calls.filter { $0.method == method }.map(\.params)
  }

  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) async throws
    -> JSONValue
  {
    let params = params ?? [:]
    calls.append((method, params))
    if method == "files.readChunk" {
      reading += 1
      mostReading = max(mostReading, reading)
      var patience = 1000
      repeat {
        try? await Task.sleep(for: .milliseconds(3))
        patience -= 1
      } while mostReading < company && patience > 0
      reading -= 1
      if isCut { throw OrcaRpcError.closed }
    }
    if failures[method]?.isEmpty == false, let error = failures[method]?.removeFirst() { throw error }
    let result = try answer(method, params)
    if finishesUnheard.remove(method) != nil { throw OrcaRpcError.closed }
    return result
  }

  private func refuse(_ text: String) -> OrcaRpcError { .rpcError(code: "runtime_error", message: text) }

  private func answer(_ method: String, _ params: [String: JSONValue]) throws -> JSONValue {
    let path = params["relativePath"]?.stringValue ?? ""
    let bytes = params["contentBase64"]?.stringValue.flatMap { Data(base64Encoded: $0) }
    switch method {
    case "files.stat":
      guard let file = files[path] else { throw refuse("ENOENT: no such file or directory") }
      return ["size": .int(Int64(file.count)), "isDirectory": false, "mtime": .int(stamps[path] ?? 1)]
    case "files.readChunk":
      guard let file = files[path] else { throw refuse("ENOENT: no such file or directory") }
      let offset = params["offset"]?.intValue ?? 0
      let length = min(params["length"]?.intValue ?? 0, shortReads ? 1000 : .max)
      let part = file[min(offset, file.count)..<min(offset + length, file.count)]
      return [
        "contentBase64": .string(part.base64EncodedString()), "bytesRead": .int(Int64(part.count)),
        "eof": .bool(offset + part.count >= file.count), "size": .int(Int64(file.count)),
        "mtime": .int(stamps[path] ?? 1), "ctime": 1
      ]
    case "files.pathsExist":
      return .array(
        params["relativePaths"]?.stringArrayValue?.map { ["exists": .bool(files[$0] != nil)] } ?? [])
    case "files.uploadBegin":
      guard files[path] == nil else {
        throw refuse("A file or folder named '\(path)' already exists in this location")
      }
      let id = UUID().uuidString
      saves[id] = (path, params["totalBytes"]?.intValue ?? 0, Data())
      return ["saveId": .string(id)]
    case "files.saveChunk":
      guard let id = params["saveId"]?.stringValue, let save = saves[id], let bytes,
        params["offset"]?.intValue == save.data.count, bytes.count <= OrcaTransferPace.upload.most
      else { throw refuse("staged_save_out_of_order") }
      saves[id]?.data.append(bytes)
      return ["ok": true]
    case "files.uploadCommit":
      guard let id = params["saveId"]?.stringValue, let save = saves.removeValue(forKey: id) else {
        throw refuse("staged_save_unknown")
      }
      guard save.data.count == save.total else { throw refuse("staged_save_incomplete") }
      files[save.path] = save.data
      return ["ok": true]
    case "files.saveAbort":
      saves[params["saveId"]?.stringValue ?? ""] = nil
      return ["ok": true]
    case "files.writeBase64Chunk":
      guard let bytes else { throw refuse("File content must be base64") }
      if params["append"] == true { files[path]?.append(bytes) } else { files[path] = bytes }
      return ["ok": true]
    case "files.commitUpload":
      let final = params["finalRelativePath"]?.stringValue ?? ""
      guard files[final] == nil else {
        throw refuse("A file or folder named 'x' already exists in this location")
      }
      files[final] = files.removeValue(forKey: params["tempRelativePath"]?.stringValue ?? "")
      return ["ok": true]
    case "files.delete":
      files[path] = nil
      return ["ok": true]
    default: return ["ok": true]
    }
  }

  var openSaves: Int { saves.count }
}

private struct MemorySource: OrcaUploadSource {
  let data: Data
  var size: Int64 { Int64(data.count) }
  var changesAt: Int64 = .max
  func read(from offset: Int64, count: Int) async throws -> Data {
    guard offset < changesAt else { throw OrcaTransferProblem.changed }
    return data[Int(offset)..<Int(offset) + count]
  }
}

/// Sizes and offsets of a large file without its bytes.
private struct EmptySource: OrcaUploadSource {
  let size: Int64
  func read(from offset: Int64, count: Int) async throws -> Data { Data(count: count) }
}

private actor Landing {
  private(set) var data: Data
  private(set) var progress: [Int64] = []
  init(_ size: Int) { data = Data(count: size) }
  func write(_ bytes: Data, at offset: Int64) {
    data.replaceSubrange(Int(offset)..<Int(offset) + bytes.count, with: bytes)
  }
}

final class FileTransferTests: XCTestCase {
  private let workspace = OrcaWorkspace.Key(host: "local", worktree: "folder:f")

  private func transfer(
    _ host: any OrcaUnaryRpcTransport,
    features: [OrcaHostCapabilities.Feature] = [.fileMutations, .stagedUploads]
  ) -> OrcaFileTransfer {
    OrcaFileTransfer(
      host, workspace: workspace,
      capabilities: OrcaHostCapabilities(status: [
        "capabilities": .array(features.map { .string($0.rawValue) })
      ]))
  }

  private func noise(_ count: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
  }

  // MARK: - Downloads

  func testADownloadPutsEveryPieceInItsPlaceTwoAtATime() async throws {
    let bytes = noise(OrcaFileTransfer.downloadPiece * 3 + 77)
    let host = FileHost(["a/b.bin": bytes])
    await host.gather(2)
    let landing = Landing(bytes.count)
    let seen = Seen()
    try await OrcaDownload(["a", "b.bin"]).run(
      with: transfer(host), write: { await landing.write($0, at: $1) },
      progress: { bytes, _ in seen.add(bytes) })
    let data = await landing.data
    XCTAssertEqual(data, bytes)
    XCTAssertEqual(seen.values.count, 5, "a start, then one step for each piece")
    XCTAssertEqual(seen.values, seen.values.sorted(), "the bar never goes back")
    XCTAssertEqual(seen.values.last, Int64(bytes.count))
    let most = await host.mostReading
    XCTAssertEqual(most, 2)
    let first = await host.params("files.readChunk")[0]
    XCTAssertEqual(first["worktree"], "folder:f")
    XCTAssertEqual(first["length"], 524_288)
  }

  func testAnEmptyFileNeedsNoPiece() async throws {
    let host = FileHost(["e": Data()])
    let download = OrcaDownload(["e"])
    try await download.run(
      with: transfer(host), write: { _, _ in XCTFail("nothing to write") }, progress: { _, _ in })
    let size = await download.size
    XCTAssertEqual(size, 0)
    let reads = await host.count("files.readChunk")
    XCTAssertEqual(reads, 0)
  }

  func testAShortAnswerIsCompletedBeforeItIsWritten() async throws {
    let bytes = noise(3500)
    let host = FileHost(["f": bytes])
    await host.readShort()
    let landing = Landing(bytes.count)
    try await OrcaDownload(["f"]).run(
      with: transfer(host), write: { await landing.write($0, at: $1) }, progress: { _, _ in })
    let data = await landing.data
    XCTAssertEqual(data, bytes)
  }

  func testAChangedFileStopsTheDownload() async throws {
    let host = FileHost(["f": noise(OrcaFileTransfer.downloadPiece * 4)])
    do {
      // At most two pieces are on their way by then. The others come from the new version.
      try await OrcaDownload(["f"]).run(
        with: transfer(host), write: { _, _ in await host.change("f") }, progress: { _, _ in })
      XCTFail("the pieces are from two versions")
    } catch { XCTAssertEqual(error as? OrcaTransferProblem, .changed) }
  }

  func testADownloadGoesOnAfterALostConnection() async throws {
    let piece = OrcaFileTransfer.downloadPiece
    let bytes = noise(piece * 4)
    let host = FileHost(["f": bytes])
    let landing = Landing(bytes.count)
    let download = OrcaDownload(["f"])
    do {
      try await download.run(
        with: transfer(host),
        write: {
          await landing.write($0, at: $1)
          await host.cut(true)
        }, progress: { _, _ in })
      XCTFail("the connection was lost")
    } catch { XCTAssertEqual(error as? OrcaTransferProblem, .disconnected) }
    await host.cut(false)
    let kept = await download.received
    XCTAssertGreaterThan(kept, 0)
    let before = await host.count("files.readChunk")
    let seen = Seen()
    try await download.run(
      with: transfer(host), write: { await landing.write($0, at: $1) },
      progress: { bytes, _ in seen.add(bytes) })
    let data = await landing.data
    XCTAssertEqual(data, bytes)
    XCTAssertEqual(seen.values.first, kept, "it starts from what it has")
    let after = await host.count("files.readChunk")
    XCTAssertEqual(after - before, 4 - Int(kept) / piece, "finished pieces are not fetched again")
  }

  func testWhatIsKnownIsNotAskedAgain() async throws {
    let bytes = noise(OrcaFileTransfer.downloadPiece + 9)
    let host = FileHost(["f": bytes])
    let transfer = transfer(host)
    let item = try await transfer.item(at: ["f"])
    XCTAssertEqual(item.size, Int64(bytes.count))
    XCTAssertFalse(item.isFolder)
    let info = try await OrcaFileClient(host, workspace: workspace).stat(["f"])
    XCTAssertEqual(item.revision, info.revision, "the preview's copy is found by this")
    let looks = await host.count("files.stat")
    let download = OrcaDownload(["f"])
    try await download.run(with: transfer, known: item, write: { _, _ in }, progress: { _, _ in })
    let after = await host.count("files.stat")
    XCTAssertEqual(after, looks)
    let received = await download.received
    XCTAssertEqual(received, Int64(bytes.count))
    // Everything is there, so another run has nothing to do.
    let reads = await host.count("files.readChunk")
    try await download.run(with: transfer, known: item, write: { _, _ in }, progress: { _, _ in })
    let later = await host.count("files.readChunk")
    XCTAssertEqual(later, reads)
  }

  func testAnOffsetCanLieBeyondFourGigabytes() async throws {
    let host = HugeFile()
    let transfer = OrcaFileTransfer(
      host, workspace: workspace, capabilities: OrcaHostCapabilities(status: [:]))
    let piece = try await transfer.read(["f"], from: 5_000_000_000, count: 3)
    XCTAssertEqual(piece.data, Data([7, 7, 7]))
    XCTAssertEqual(piece.size, 6_000_000_000)
    let offsets = await host.offsets
    XCTAssertEqual(offsets, [5_000_000_000])
    let item = try await transfer.item(at: ["f"])
    XCTAssertEqual(item.size, 6_000_000_000)
  }

  // MARK: - Uploads

  func testAStagedUploadSendsInOrderAndCommitsOnce() async throws {
    let bytes = noise(1_000_000)
    let host = FileHost()
    let seen = Seen()
    try await transfer(host).upload(MemorySource(data: bytes), to: ["x", "a.bin"], temporary: ["t"]) {
      seen.add($0)
    }
    let stored = await host.files["x/a.bin"]
    XCTAssertEqual(stored, bytes)
    XCTAssertEqual(seen.values.last, 1_000_000)
    let offsets = await host.params("files.saveChunk").compactMap { $0["offset"]?.intValue }
    XCTAssertEqual(offsets, [0, 65_536, 196_608, 458_752, 851_968], "64, 128, 256, 384 KiB, then the rest")
    let begin = await host.params("files.uploadBegin")[0]
    XCTAssertEqual(
      begin,
      [
        "worktree": "folder:f", "relativePath": "x/a.bin", "totalBytes": 1_000_000,
        "expectedExecutionHostId": "local"
      ])
    let direct = await host.count("files.writeBase64Chunk")
    XCTAssertEqual(direct, 0)
  }

  func testAFailedStagedUploadIsAborted() async throws {
    let host = FileHost()
    do {
      try await transfer(host).upload(
        MemorySource(data: noise(300_000), changesAt: 65_536), to: ["a"], temporary: ["t"]
      ) { _ in }
      XCTFail("the file changed")
    } catch { XCTAssertEqual(error as? OrcaTransferProblem, .changed) }
    let open = await host.openSaves
    XCTAssertEqual(open, 0)
    let stored = await host.files["a"]
    XCTAssertNil(stored)
  }

  func testACancelledUploadIsAbortedAndNeverCommitted() async throws {
    let host = FileHost()
    let transfer = transfer(host)
    let box = TaskBox()
    let task = Task {
      try await transfer.upload(EmptySource(size: 40_000_000), to: ["a"], temporary: ["t"]) { sent in
        if sent > 1_000_000 { box.cancel() }
      }
    }
    box.set(task)
    do {
      try await task.value
      XCTFail("it was cancelled")
    } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
    let aborts = await host.count("files.saveAbort")
    XCTAssertEqual(aborts, 1)
    let commits = await host.count("files.uploadCommit")
    XCTAssertEqual(commits, 0)
  }

  func testALargeFileIsWrittenBesideItsNameAndThenMoved() async throws {
    let host = FileHost()
    let temporary = OrcaFileTransfer.temporary(beside: ["x", "big.mov"])
    XCTAssertEqual(temporary.first, "x")
    XCTAssertTrue(temporary.last?.hasPrefix(".forcas-upload-") == true)
    let size = OrcaFileTransfer.stagedLimit + 1
    try await transfer(host).upload(EmptySource(size: size), to: ["x", "big.mov"], temporary: temporary) {
      _ in
    }
    let stored = await host.files["x/big.mov"]
    XCTAssertEqual(stored.map { Int64($0.count) }, size)
    let begun = await host.count("files.uploadBegin")
    XCTAssertEqual(begun, 0)
    let pieces = await host.params("files.writeBase64Chunk")
    XCTAssertEqual(pieces.first?["append"], false)
    XCTAssertTrue(pieces.dropFirst().allSatisfy { $0["append"] == true })
    XCTAssertTrue(pieces.allSatisfy { $0["expectedExecutionHostId"] == "local" })
    let move = await host.params("files.commitUpload")[0]
    XCTAssertEqual(move["expectedExecutionHostId"], "local")
    XCTAssertEqual(move["tempRelativePath"], .string(temporary.joined(separator: "/")))
  }

  func testAHostWithoutStagingTakesSmallFilesTheSameWay() async throws {
    let host = FileHost()
    let direct = transfer(host, features: [.fileMutations])
    XCTAssertFalse(direct.stages(10))
    try await direct.upload(MemorySource(data: Data()), to: ["empty"], temporary: [".t"]) { _ in }
    let stored = await host.files["empty"]
    XCTAssertEqual(stored, Data())
  }

  func testAnOldHostGetsNoWriteAtAll() async throws {
    let host = FileHost()
    let old = transfer(host, features: [])
    for work in [
      { try await old.upload(MemorySource(data: Data([1])), to: ["a"], temporary: ["t"]) { _ in } },
      { try await old.makeFolder(["a"]) }, { try await old.delete(["a"]) },
      { try await old.rename(["a"], to: ["b"]) }
    ] as [@Sendable () async throws -> Void] {
      do {
        try await work()
        XCTFail("it could write to another computer")
      } catch { XCTAssertEqual(error as? OrcaTransferProblem, .needsUpdate) }
    }
    let calls = await host.calls.count
    XCTAssertEqual(calls, 0)
  }

  func testALostLastAnswerIsLookedUpBeforeUploadingAgain() async throws {
    let host = FileHost()
    await host.loseAnswer("files.uploadCommit")
    let transfer = transfer(host)
    do {
      try await transfer.upload(MemorySource(data: noise(10)), to: ["a"], temporary: ["t"]) { _ in }
      XCTFail("the answer was lost")
    } catch { XCTAssertEqual(error as? OrcaUploadUnconfirmed, OrcaUploadUnconfirmed()) }
    let there = try await transfer.arrived(["a"], size: 10, pause: .milliseconds(1))
    XCTAssertTrue(there)
    let other = try await transfer.arrived(["a"], size: 11, pause: .milliseconds(1))
    XCTAssertFalse(other, "somebody else's file has that name")
    let none = try await transfer.arrived(["b"], size: 10, pause: .milliseconds(1))
    XCTAssertFalse(none)
    let looks = await host.params("files.stat").filter { $0["relativePath"] == "b" }.count
    XCTAssertEqual(looks, 2, "the host may still be finishing")
  }

  // MARK: - Names, folders and errors

  func testExistenceIsAskedInBatches() async throws {
    let host = FileHost(["n5": Data()])
    let answers = try await transfer(host).taken((0..<200).map { ["n\($0)"] })
    XCTAssertEqual(answers.filter { $0 }.count, 1)
    XCTAssertTrue(answers[5])
    let sizes = await host.params("files.pathsExist").map { $0["relativePaths"]?.arrayValue?.count }
    XCTAssertEqual(sizes, [128, 72])
  }

  func testFolderCallsNameTheirComputer() async throws {
    let host = FileHost()
    let transfer = transfer(host)
    try await transfer.makeFolder(["a", "b"])
    try await transfer.makeFolder(["a"], exclusive: false)
    try await transfer.rename(["a"], to: ["c"])
    try await transfer.copy(["c"], to: ["d"])
    try await transfer.delete(["d"], recursive: true)
    let calls = await host.calls
    XCTAssertEqual(
      calls.map(\.method),
      ["files.createDirNoClobber", "files.createDir", "files.rename", "files.copy", "files.delete"])
    XCTAssertTrue(calls.allSatisfy { $0.params["expectedExecutionHostId"] == "local" })
    XCTAssertEqual(calls[2].params["oldRelativePath"], "a")
    XCTAssertEqual(calls[2].params["newRelativePath"], "c")
    XCTAssertEqual(calls[4].params["recursive"], true)
  }

  func testNoPathLeavesItsWorkspace() async {
    let host = FileHost()
    for path in [[], ["..", "x"], ["/etc"], ["a", "."], ["a\\b"]] {
      do {
        try await transfer(host).delete(path)
        XCTFail("\(path)")
      } catch { XCTAssertEqual(error as? OrcaTransferProblem, .other(detail: nil)) }
    }
    let calls = await host.calls.count
    XCTAssertEqual(calls, 0)
  }

  func testHostSentencesBecomeReasons() {
    func reason(_ text: String, code: String = "runtime_error") -> OrcaTransferProblem {
      OrcaTransferProblem(OrcaRpcError.rpcError(code: code, message: text))
    }
    XCTAssertEqual(reason("The folder to upload into no longer exists"), .folderMissing)
    XCTAssertEqual(reason("Permission denied: unable to create 'a'"), .noPermission)
    XCTAssertEqual(reason("Access denied: path resolves outside allowed directories"), .noPermission)
    XCTAssertEqual(reason("Can't add 'a' here: this drive can't create files safely"), .unsupportedDrive)
    XCTAssertEqual(reason("staged_save_limit"), .busy)
    XCTAssertEqual(reason("A file or folder named 'a' already exists in this location"), .nameTaken)
    XCTAssertEqual(reason("Something else"), .other(detail: "Something else"))
    XCTAssertEqual(reason("staged_save_target_moved"), .other(detail: nil), "a bare code explains nothing")
    XCTAssertEqual(OrcaTransferProblem(OrcaRpcError.timeout), .disconnected)
    XCTAssertEqual(OrcaTransferProblem(CocoaError(.fileWriteOutOfSpace)), .noSpace)
    XCTAssertEqual(OrcaTransferProblem(CocoaError(.fileWriteFileExists)), .nameTaken)
    XCTAssertEqual(OrcaTransferProblem.disconnected.text(uploading: true), "Connection lost")
    XCTAssertEqual(OrcaTransferProblem.other(detail: "x").text(uploading: false), "Download failed")
    XCTAssertEqual(OrcaTransferProblem.tooMuch.text(uploading: true), "Over 8 GB")
    XCTAssertEqual(OrcaTransferProblem.tooMany.text(uploading: true), "Over 256 items")
    XCTAssertTrue(OrcaTransferProblem.changed.canRetry)
    XCTAssertFalse(OrcaTransferProblem.tooLarge.canRetry)
  }

  func testAMissingFolderIsNotAMissingFile() async throws {
    let host = FileHost()
    let gone = OrcaRpcError.rpcError(
      code: "runtime_error", message: "ENOENT: no such file or directory, mkdir '/srv/a/b'")
    await host.fail("files.createDirNoClobber", gone)
    await host.fail("files.writeBase64Chunk", gone)
    let direct = transfer(host, features: [.fileMutations])
    for work in [
      { try await direct.makeFolder(["a", "b"]) },
      {
        try await direct.upload(MemorySource(data: Data([1])), to: ["a", "f"], temporary: ["a", "t"]) { _ in }
      }
    ] as [@Sendable () async throws -> Void] {
      do {
        try await work()
        XCTFail("the folder is gone")
      } catch { XCTAssertEqual(error as? OrcaTransferProblem, .folderMissing) }
    }
    do {
      _ = try await direct.item(at: ["a"])
      XCTFail("the file is gone")
    } catch { XCTAssertEqual(error as? OrcaTransferProblem, .missing) }
  }

  func testPaceFollowsTheLine() {
    var pace = OrcaTransferPace.upload
    var sizes = [pace.bytes]
    for _ in 0..<4 {
      pace.record(.milliseconds(200))
      sizes.append(pace.bytes)
    }
    XCTAssertEqual(sizes, [65_536, 131_072, 262_144, 393_216, 393_216])
    pace.record(.seconds(2))
    XCTAssertEqual(pace.bytes, 393_216)
    pace.record(.seconds(5))
    XCTAssertEqual(pace.bytes, 196_608)
    for _ in 0..<4 { pace.record(.seconds(5)) }
    XCTAssertEqual(pace.bytes, 65_536)
    var down = OrcaTransferPace.download
    XCTAssertEqual(down.bytes, OrcaFileTransfer.downloadPiece)
    down.record(.milliseconds(1))
    XCTAssertEqual(down.bytes, OrcaFileTransfer.downloadPiece, "the host reads no more at once")
    down.record(.seconds(30))
    XCTAssertEqual(down.bytes, OrcaFileTransfer.downloadPiece / 2)
  }

  func testInvalidOrOverflowingFileSizesThrowInsteadOfTrapping() async throws {
    let invalidSizes: [JSONValue] = [
      .double(.nan),
      .double(.infinity),
      .double(-.infinity),
      .double(1e30),
      .double(Double(Int64.max)),  // rounds up to 2^63, out of Int64 range
      .double(12.5),
      .double(-1),
      .int(-5),
      .string("100")
    ]
    for bad in invalidSizes {
      let transport = BadSizeTransport(size: bad)
      let client = transfer(transport)
      do {
        _ = try await client.item(at: ["file.bin"])
        XCTFail("Expected invalid size \(bad) in item(at:) to throw")
      } catch let error as OrcaTransferProblem {
        XCTAssertEqual(error, .other(detail: nil))
      }
      do {
        _ = try await client.read(["file.bin"], from: 0, count: 4)
        XCTFail("Expected invalid size \(bad) in read(...) to throw")
      } catch let error as OrcaTransferProblem {
        XCTAssertEqual(error, .other(detail: nil))
      }
    }

    // Valid exact Double sizes within Int64 range still decode cleanly.
    let validTransport = BadSizeTransport(size: .double(6_000_000_000.0))
    let validClient = transfer(validTransport)
    let remoteItem = try await validClient.item(at: ["big.bin"])
    XCTAssertEqual(remoteItem.size, 6_000_000_000)
    let piece = try await validClient.read(["big.bin"], from: 0, count: 4)
    XCTAssertEqual(piece.size, 6_000_000_000)
  }
}

private actor BadSizeTransport: OrcaUnaryRpcTransport {
  let size: JSONValue
  init(size: JSONValue) { self.size = size }
  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) async throws
    -> JSONValue
  {
    switch method {
    case "files.stat":
      return ["size": size, "isDirectory": false, "mtime": 1]
    case "files.readChunk":
      return [
        "contentBase64": .string(Data([1, 2, 3, 4]).base64EncodedString()),
        "bytesRead": 4, "eof": false, "size": size, "mtime": 1, "ctime": 1
      ]
    default:
      throw OrcaRpcError.invalidResponse
    }
  }
}

/// Six gigabytes of the same byte.
private actor HugeFile: OrcaUnaryRpcTransport {
  private(set) var offsets: [Int64] = []
  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) async throws
    -> JSONValue
  {
    guard method == "files.readChunk", case .int(let offset)? = params?["offset"],
      let count = params?["length"]?.intValue
    else { return ["size": 6_000_000_000, "isDirectory": false, "mtime": 1] }
    offsets.append(offset)
    return [
      "contentBase64": .string(Data(repeating: 7, count: count).base64EncodedString()),
      "bytesRead": .int(Int64(count)), "eof": false, "size": 6_000_000_000, "mtime": 1, "ctime": 1
    ]
  }
}

private final class Seen: Sendable {
  private let all = OSAllocatedUnfairLock(initialState: [Int64]())
  var values: [Int64] { all.withLock { $0 } }
  func add(_ value: Int64) { all.withLock { $0.append(value) } }
}

private final class TaskBox: Sendable {
  private let task = OSAllocatedUnfairLock<Task<Void, any Error>?>(initialState: nil)
  func set(_ next: Task<Void, any Error>) { task.withLock { $0 = next } }
  func cancel() { task.withLock { $0?.cancel() } }
}
