import Darwin
import Foundation
import OrcaProtocol
import os

public protocol CredentialStoring: Sendable {
  func loadPairingOffer() -> OrcaPairingOffer?
  func savePairingOffer(_ offer: OrcaPairingOffer) throws
  func clearPairingOffer()
}

/// Stores Orca pairing credentials (`deviceToken` + pinned host public key) in a JSON file that only
/// its owner can read. This is a file on purpose: the system password store asks for the login
/// password again whenever a rebuilt app carries a new signature.
///
/// The file holds one object keyed by account. Its folder is `0700` and the file itself is `0600`
/// from the moment it exists. A save replaces the whole file in one step, so a reader finds either
/// the old or the new contents.
public final class FileCredentialStore: CredentialStoring {
  public static let defaultDirectory = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Forcas", isDirectory: true)

  /// Shared by all instances, because two of them can update different accounts in the same file.
  private static let lock = OSAllocatedUnfairLock()

  public let fileURL: URL
  public let account: String
  private let legacyURLs: [URL]

  /// Touches nothing outside `directory` and `legacyURLs`. The store owns `directory` and makes it private.
  public init(directory: URL, account: String = "orca-pairing-offer", legacyURLs: [URL] = []) {
    self.fileURL = directory.appendingPathComponent("credentials.json")
    self.account = account
    self.legacyURLs = legacyURLs
  }

  /// The user's own store, which also takes over any legacy plaintext `~/.config/*/pairing.json`.
  public convenience init() {
    let home = FileManager.default.homeDirectoryForCurrentUser
    self.init(
      directory: Self.defaultDirectory,
      legacyURLs: [
        home.appendingPathComponent(".config/forcas/pairing.json"),
        home.appendingPathComponent(".config/orca-island/pairing.json")
      ])
  }

  public func loadPairingOffer() -> OrcaPairingOffer? {
    Self.lock.withLock { readOffer() ?? migrateLegacyPlaintextIfPresent() }
  }

  public func savePairingOffer(_ offer: OrcaPairingOffer) throws {
    do {
      try Self.lock.withLock { try update(offer) }
    } catch {
      AppLogger.credentials.error("Could not save pairing: \(error.localizedDescription)")
      throw error
    }
  }

  public func clearPairingOffer() {
    do {
      try Self.lock.withLock { try update(nil) }
    } catch {
      AppLogger.credentials.warning("Could not remove saved pairing: \(error.localizedDescription)")
    }
  }

  // MARK: - Entries (call with the lock held)

  private func readOffer() -> OrcaPairingOffer? {
    guard let entry = readEntries()[account] else { return nil }
    do {
      return try JSONDecoder().decode(OrcaPairingOffer.self, from: entry.encodeToData())
    } catch {
      AppLogger.credentials.error("Saved pairing is damaged: \(error.localizedDescription)")
      return nil
    }
  }

  /// A missing file has no entries. Neither has a damaged one, and the next save replaces it.
  private func readEntries() -> [String: JSONValue] {
    do {
      guard let entries = try JSONValue.decode(from: Data(contentsOf: fileURL)).objectValue else {
        throw CocoaError(.fileReadCorruptFile)
      }
      return entries
    } catch CocoaError.fileReadNoSuchFile {
      return [:]
    } catch {
      AppLogger.credentials.error("Could not read saved credentials: \(error.localizedDescription)")
      return [:]
    }
  }

  /// Replaces this account's entry, or deletes it when there is no offer. Other entries stay as they
  /// are, including kinds this version does not know. The file goes away with the last entry.
  private func update(_ offer: OrcaPairingOffer?) throws {
    var entries = readEntries()
    entries[account] = try offer.map { try JSONValue.decode(from: JSONEncoder().encode($0)) }
    if entries.isEmpty {
      guard Darwin.unlink(fileURL.path) == 0 || errno == ENOENT else { throw Self.failure() }
    } else {
      try write(JSONValue.object(entries).encodeToData())
    }
    removeLegacyPlaintextFiles()
  }

  private func write(_ data: Data) throws {
    let directory = fileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // A folder that already existed kept its old mode.
    guard Darwin.chmod(directory.path, 0o700) == 0 else { throw Self.failure() }

    let draft = directory.appendingPathComponent(".credentials-\(UUID().uuidString)")
    let descriptor = Darwin.open(draft.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw Self.failure() }
    // A failed save must not leave a token behind. After the rename there is nothing to remove.
    defer { Darwin.unlink(draft.path) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    try handle.write(contentsOf: data)
    try handle.synchronize()
    try handle.close()
    guard Darwin.rename(draft.path, fileURL.path) == 0 else { throw Self.failure() }
  }

  private static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

  // MARK: - Legacy plaintext files

  private func migrateLegacyPlaintextIfPresent() -> OrcaPairingOffer? {
    for url in legacyURLs {
      guard FileManager.default.fileExists(atPath: url.path) else { continue }
      do {
        let data = try Data(contentsOf: url)
        let offer = try JSONDecoder().decode(OrcaPairingOffer.self, from: data)
        try update(offer)
        AppLogger.credentials.info("Migrated legacy pairing file")
        return offer
      } catch {
        AppLogger.credentials.warning(
          "Failed to migrate legacy pairing file \(url.lastPathComponent): \(error.localizedDescription)"
        )
      }
    }
    return nil
  }

  private func removeLegacyPlaintextFiles() {
    for url in legacyURLs where FileManager.default.fileExists(atPath: url.path) {
      do {
        try FileManager.default.removeItem(at: url)
      } catch {
        AppLogger.credentials.warning(
          "Could not remove legacy pairing file \(url.lastPathComponent): \(error.localizedDescription)"
        )
      }
    }
  }
}
