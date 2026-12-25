import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class RemoteFileCacheTests: XCTestCase {
  private typealias Key = RemoteFileCache.Key
  private let root = URL.temporaryDirectory.appending(
    path: "Forcas-workspace-" + UUID().uuidString, directoryHint: .isDirectory)
  override func tearDownWithError() throws {
    if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
  }

  func testDiskCacheSeparatesHostsVersionsAndPathsAndSurvivesRestart() async throws {
    let cache = RemoteFileCache(directory: root, byteLimit: 128, countLimit: 8)
    let key = Key(host: "work", path: "Sources/Controller.swift", revision: "10-a")
    let peer = Key(host: "home", path: key.path, revision: key.revision)
    let other = Key(host: key.host, path: key.path, revision: "10-b")
    let first = try await cache.store(Data("let x = 1".utf8), for: key)
    let second = try await cache.store(Data("let x = 2".utf8), for: peer)
    XCTAssertNotEqual(first, second)
    XCTAssertFalse(first.lastPathComponent.contains("Controller"))
    XCTAssertEqual(first.pathExtension, "swift")
    let attributes = try FileManager.default.attributesOfItem(atPath: first.path)
    XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
    let rootAttributes = try FileManager.default.attributesOfItem(atPath: root.path)
    XCTAssertEqual(rootAttributes[.posixPermissions] as? Int, 0o700)
    let restarted = RemoteFileCache(directory: root)
    let found = await restarted.lookup(key, size: 9)
    let mismatched = await restarted.lookup(key, size: 10)
    let outdated = await restarted.lookup(other)
    XCTAssertEqual(found, first)
    XCTAssertNil(mismatched)
    XCTAssertNil(outdated)
    await restarted.remove(key)
    let absent = await cache.lookup(key)
    XCTAssertNil(absent)
    XCTAssertEqual(try Data(contentsOf: second), Data("let x = 2".utf8))
    XCTAssertNotEqual(
      Key(host: "ab", path: "c", revision: "d").name, Key(host: "a", path: "bc", revision: "d").name)
  }

  func testEvictionUsesLastViewerAndBoundsBothCountAndBytes() async throws {
    let cache = RemoteFileCache(directory: root, byteLimit: 6, countLimit: 2)
    let keys = (0...3).map { Key(host: "box", path: "file-\($0)", revision: "0") }
    let first = try await cache.store(Data([1]), for: keys[0])
    let second = try await cache.store(Data([2]), for: keys[1])
    let hit = await cache.lookup(keys[0])
    XCTAssertEqual(hit, first)
    let third = try await cache.store(Data([3]), for: keys[2])
    let fs = FileManager.default
    XCTAssertTrue(fs.fileExists(atPath: first.path))
    XCTAssertFalse(fs.fileExists(atPath: second.path))
    XCTAssertTrue(fs.fileExists(atPath: third.path))
    let payload = Data(repeating: 4, count: 6)
    let fourth = try await cache.store(payload, for: keys[3])
    XCTAssertFalse(fs.fileExists(atPath: first.path))
    XCTAssertFalse(fs.fileExists(atPath: third.path))
    do {
      try await cache.store(Data(repeating: 5, count: 7), for: keys[3])
      XCTFail("Oversized write accepted")
    } catch OrcaFileProblem.large {}
    XCTAssertEqual(try Data(contentsOf: fourth), payload)
    try fs.createSymbolicLink(at: second, withDestinationURL: fourth)
    let symlink = await cache.lookup(keys[1])
    XCTAssertNil(symlink)
  }

  func testOnlyLatestLinePositionsReceiveStripes() {
    XCTAssertEqual(
      LineMarkers.calculate(original: "a\nold\nb\n", latest: "a\nnew\nb\n", status: "M"), [2: "M"])
    XCTAssertEqual(LineMarkers.calculate(original: "a\nold\nb\n", latest: "a\nb\n", status: "M"), [:])
    XCTAssertEqual(LineMarkers.calculate(original: nil, latest: "a\nb\n", status: "A"), [1: "A", 2: "A"])
    XCTAssertEqual(LineMarkers.calculate(original: "a\nc\n", latest: "a\nb\nc\n", status: "M"), [2: "A"])
    XCTAssertEqual(
      LineMarkers.calculate(original: "a\nb\nc\nd\n", latest: "A\nb\nC\nd\nE\n", status: "M"),
      [1: "M", 3: "M", 5: "A"])
    XCTAssertEqual(LineMarkers.calculate(original: nil, latest: "new", status: "M"), [:])
    XCTAssertEqual(LineMarkers.calculate(original: "x", latest: "new", status: nil), [:])
  }

  func testSensitivePathsAndHostScopedCacheRemoval() async throws {
    XCTAssertTrue(RemoteFileCache.isSensitivePath([".env"]))
    XCTAssertTrue(RemoteFileCache.isSensitivePath(["config", ".env.production"]))
    XCTAssertTrue(RemoteFileCache.isSensitivePath(["certs", "server.pem"]))
    XCTAssertTrue(RemoteFileCache.isSensitivePath(["secrets", "private.key"]))
    XCTAssertTrue(RemoteFileCache.isSensitivePath(["pairing.json"]))
    XCTAssertTrue(RemoteFileCache.isSensitivePath(["certs", "signing.p12"]))
    XCTAssertFalse(RemoteFileCache.isSensitivePath(["Sources", "App.swift"]))
    XCTAssertFalse(RemoteFileCache.isSensitivePath(["README.md"]))

    let cache = RemoteFileCache(directory: root, byteLimit: 4096, countLimit: 16)
    for sensitive in [".env", "certs/signing.p12", "secrets/private.key", "pairing.json"] {
      let sensitiveKey = Key(host: "work", path: sensitive, revision: "1")
      do {
        _ = try await cache.store(Data("secret".utf8), for: sensitiveKey)
        XCTFail("Sensitive path \(sensitive) must never be written to disk cache")
      } catch OrcaFileProblem.unsupported {}
      let cached = await cache.lookup(sensitiveKey)
      XCTAssertNil(cached)
    }
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    let workA = Key(host: "work", path: "Sources/A.swift", revision: "1")
    let workB = Key(host: "work", path: "Sources/B.swift", revision: "1")
    let homeA = Key(host: "home", path: "Sources/A.swift", revision: "1")
    _ = try await cache.store(Data("a".utf8), for: workA)
    _ = try await cache.store(Data("b".utf8), for: workB)
    _ = try await cache.store(Data("h".utf8), for: homeA)

    await cache.removeHost("work")
    let removedA = await cache.lookup(workA)
    let removedB = await cache.lookup(workB)
    let keptHome = await cache.lookup(homeA)
    XCTAssertNil(removedA)
    XCTAssertNil(removedB)
    XCTAssertNotNil(keptHome)
  }

  func testClearingRemovesTheCopiesOfEveryHostAndNothingElse() async throws {
    let cache = RemoteFileCache(directory: root, byteLimit: 4096, countLimit: 16)
    await cache.removeAll()
    let keys = ["work", "home"].map { Key(host: $0, path: "Sources/A.swift", revision: "1") }
    for key in keys { _ = try await cache.store(Data("a".utf8), for: key) }
    let foreign = root.appendingPathComponent("notes.txt")
    try Data("mine".utf8).write(to: foreign)
    await cache.removeAll()
    for key in keys {
      let copy = await cache.lookup(key)
      XCTAssertNil(copy)
    }
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["notes.txt"])
  }
}
