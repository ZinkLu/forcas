import Darwin
import ForcasCore
import Foundation
import OrcaProtocol
import XCTest

private func offer(_ token: String, endpoint: String = "ws://127.0.0.1:6768") -> OrcaPairingOffer {
  OrcaPairingOffer(
    endpoint: endpoint, deviceToken: token,
    publicKeyB64: Data(repeating: 7, count: 32).base64EncodedString(), pairedDeviceId: "device")
}

/// Each test owns a temporary folder. None may read or write the user's real credentials.
final class CredentialStoreTests: XCTestCase {
  private let root = URL.temporaryDirectory.appending(
    path: "Forcas-credentials-" + UUID().uuidString, directoryHint: .isDirectory)
  private var directory: URL { root.appending(path: "Forcas", directoryHint: .isDirectory) }
  private var file: URL { directory.appending(path: "credentials.json") }

  override func tearDownWithError() throws {
    if exists(root) { try FileManager.default.removeItem(at: root) }
  }

  private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

  private func contents(of folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path)
  }

  private func mode(of url: URL) throws -> Int {
    try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
  }

  func testSavesReloadsUpdatesAndClears() throws {
    let store = FileCredentialStore(directory: directory)
    try store.savePairingOffer(offer("first"))
    XCTAssertEqual(store.loadPairingOffer(), offer("first"))
    // A restarted app reads the same file through a new instance.
    let restarted = FileCredentialStore(directory: directory)
    XCTAssertEqual(restarted.loadPairingOffer(), offer("first"))
    let moved = offer("second", endpoint: "wss://box.example/orca")
    try restarted.savePairingOffer(moved)
    XCTAssertEqual(store.loadPairingOffer(), moved)
    store.clearPairingOffer()
    XCTAssertNil(store.loadPairingOffer())
    XCTAssertNil(restarted.loadPairingOffer())
    XCTAssertFalse(exists(file))
  }

  func testMissingStoreLoadsNothingAndClearingItCreatesNothing() {
    let store = FileCredentialStore(directory: directory)
    XCTAssertNil(store.loadPairingOffer())
    store.clearPairingOffer()
    XCTAssertFalse(exists(root))
  }

  func testAccountsShareTheFileUntilTheLastOneIsCleared() throws {
    let work = FileCredentialStore(directory: directory, account: "work")
    let home = FileCredentialStore(directory: directory, account: "home")
    try work.savePairingOffer(offer("work"))
    XCTAssertNil(home.loadPairingOffer())
    home.clearPairingOffer()
    XCTAssertEqual(work.loadPairingOffer(), offer("work"))
    try home.savePairingOffer(offer("home"))
    work.clearPairingOffer()
    XCTAssertNil(work.loadPairingOffer())
    XCTAssertEqual(home.loadPairingOffer(), offer("home"))
    home.clearPairingOffer()
    XCTAssertFalse(exists(file))
  }

  func testUpdatesKeepEntriesThisVersionDoesNotKnow() throws {
    let unknown: JSONValue = ["kind": "future", "revision": 3]
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try JSONValue.object(["future": unknown]).encodeToData().write(to: file)
    let store = FileCredentialStore(directory: directory)
    XCTAssertNil(store.loadPairingOffer())
    try store.savePairingOffer(offer("mine"))
    XCTAssertEqual(store.loadPairingOffer(), offer("mine"))
    XCTAssertEqual(try JSONValue.decode(from: Data(contentsOf: file))["future"], unknown)
    store.clearPairingOffer()
    XCTAssertEqual(try JSONValue.decode(from: Data(contentsOf: file)), ["future": unknown])
  }

  func testFolderAndFileArePrivateWhateverTheUmaskAndEarlierModes() throws {
    let umask = Darwin.umask(0)
    defer { Darwin.umask(umask) }
    let store = FileCredentialStore(directory: directory)
    try store.savePairingOffer(offer("first"))
    XCTAssertEqual(try mode(of: directory), 0o700)
    XCTAssertEqual(try mode(of: file), 0o600)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
    try store.savePairingOffer(offer("second"))
    XCTAssertEqual(try mode(of: directory), 0o700)
    XCTAssertEqual(try mode(of: file), 0o600)
    XCTAssertEqual(try contents(of: directory), ["credentials.json"])
  }

  func testDamagedFileReadsAsEmptyStaysOutOfTheLogAndIsReplaced() throws {
    let saved = try JSONEncoder().encode(["orca-pairing-offer": offer("secret-token")])
    let damaged = [
      Data(), Data("{}".utf8), Data("[]".utf8), Data("secret-token".utf8), Data([0xFF, 0x00, 0xFE]),
      Data(#"{"orca-pairing-offer":null}"#.utf8),
      Data(#"{"orca-pairing-offer":{"deviceToken":"secret-token"}}"#.utf8), saved.dropLast(3)
    ]
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = FileCredentialStore(directory: directory)
    for (index, data) in damaged.enumerated() {
      try data.write(to: file)
      XCTAssertNil(store.loadPairingOffer(), "Sample \(index)")
      try store.savePairingOffer(offer("fresh"))
      XCTAssertEqual(store.loadPairingOffer(), offer("fresh"), "Sample \(index)")
      try data.write(to: file)
      store.clearPairingOffer()
      XCTAssertFalse(exists(file), "Sample \(index)")
    }
    let log = AppLogger.buffer.snapshot().filter { $0.category == "credentials" }.map(\.message)
    XCTAssertFalse(log.isEmpty)
    XCTAssertFalse(log.contains { $0.contains("secret") })
  }

  func testFailedSaveThrowsAndLeavesNoCopyBehind() throws {
    // With a folder in place of the file, only the final rename fails.
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
    let store = FileCredentialStore(directory: directory)
    XCTAssertThrowsError(try store.savePairingOffer(offer("lost")))
    XCTAssertNil(store.loadPairingOffer())
    XCTAssertEqual(try contents(of: directory), ["credentials.json"])
    let occupied = root.appending(path: "occupied")
    try Data().write(to: occupied)
    XCTAssertThrowsError(try FileCredentialStore(directory: occupied).savePairingOffer(offer("lost")))
  }

  func testParallelStoresKeepEveryEntryWholeAndPrivate() async throws {
    let umask = Darwin.umask(0)
    defer { Darwin.umask(umask) }
    let directory = self.directory
    let file = self.file
    try await withThrowingTaskGroup(of: Void.self) { group in
      for index in 0..<8 {
        group.addTask {
          // These instances have nothing in common but the file.
          let store = FileCredentialStore(directory: directory, account: "account-\(index)")
          for turn in 0..<20 {
            if turn.isMultiple(of: 5) {
              store.clearPairingOffer()
              XCTAssertNil(store.loadPairingOffer())
            }
            try store.savePairingOffer(offer("token-\(index)-\(turn)"))
            XCTAssertEqual(store.loadPairingOffer(), offer("token-\(index)-\(turn)"))
          }
        }
      }
      group.addTask {
        // Another process would not hold the lock. It may even catch a draft before the rename.
        for _ in 0..<400 {
          if let data = try? Data(contentsOf: file) { XCTAssertNoThrow(try JSONValue.decode(from: data)) }
          for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] {
            let path = directory.appending(path: name).path
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { continue }
            XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600, name)
          }
        }
      }
      try await group.waitForAll()
    }
    for index in 0..<8 {
      let store = FileCredentialStore(directory: directory, account: "account-\(index)")
      XCTAssertEqual(store.loadPairingOffer(), offer("token-\(index)-19"))
    }
    XCTAssertEqual(try contents(of: directory), ["credentials.json"])
  }

  func testMigratesLegacyPlaintextOnceAndNeverRestoresIt() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let damaged = root.appending(path: "damaged.json")
    let legacy = root.appending(path: "pairing.json")
    try Data("{".utf8).write(to: damaged)
    try JSONEncoder().encode(offer("legacy")).write(to: legacy)
    let store = FileCredentialStore(directory: directory, legacyURLs: [damaged, legacy])
    XCTAssertEqual(store.loadPairingOffer(), offer("legacy"))
    XCTAssertFalse(exists(legacy))
    XCTAssertEqual(try mode(of: file), 0o600)
    XCTAssertEqual(FileCredentialStore(directory: directory).loadPairingOffer(), offer("legacy"))
    try JSONEncoder().encode(offer("stale")).write(to: legacy)
    XCTAssertEqual(store.loadPairingOffer(), offer("legacy"))
    store.clearPairingOffer()
    XCTAssertNil(store.loadPairingOffer())
    XCTAssertFalse(exists(legacy))
  }

  func testDefaultStoreLivesInApplicationSupport() {
    // Creating a store only works out its path.
    let path = FileCredentialStore().fileURL.path
    XCTAssertTrue(path.hasSuffix("/Library/Application Support/Forcas/credentials.json"))
  }

  /// A single lookup would bring the login password prompt back to every rebuilt app. The brackets
  /// keep the pattern from matching this file.
  func testSourcesNeverUseTheSystemPasswordStore() throws {
    let repository = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let banned = #"Sec[I]tem|\bk[S]ec[A-Z]|import\s+[S]ecurity\b|(?i:key[c]hain)"#
    var scanned = 0
    for folder in ["Sources", "Tests", "Config"] {
      let files = FileManager.default.enumerator(
        at: repository.appending(path: folder), includingPropertiesForKeys: nil)
      while let url = files?.nextObject() as? URL {
        guard ["swift", "entitlements"].contains(url.pathExtension) else { continue }
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertNil(text.range(of: banned, options: .regularExpression), url.lastPathComponent)
        scanned += 1
      }
    }
    XCTAssertGreaterThan(scanned, 100)
  }
}
