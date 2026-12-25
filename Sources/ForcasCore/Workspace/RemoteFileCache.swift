import CryptoKit
import Foundation
import OrcaProtocol

/// Versioned disk entries. Filesystem modification dates are access times, so eviction survives restarts.
public actor RemoteFileCache {
  private static let sensitiveExtensions: Set<String> = [
    "pem", "key", "p12", "pfx", "jks", "keystore", "p8", "mobileprovision", "kdbx"
  ]
  private static let sensitiveBasenames: Set<String> = [
    ".env", ".netrc", ".npmrc", ".pypirc", "pairing.json", "credentials.json",
    "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"
  ]

  /// Sensitive credential and secret files stay in memory only and are never written to disk caches.
  public static func isSensitivePath(_ components: [String]) -> Bool {
    guard let name = components.last?.lowercased(), !name.isEmpty else { return false }
    if sensitiveBasenames.contains(name) || name.hasPrefix(".env.") { return true }
    let ext = (name as NSString).pathExtension
    return !ext.isEmpty && sensitiveExtensions.contains(ext)
  }

  public struct Key: Hashable, Sendable {
    public let host: String
    public let path: String
    public let revision: String
    public init(host: String, path: String, revision: String) {
      self.host = host
      self.path = path
      self.revision = revision
    }
    static func hostPrefix(_ host: String) -> String {
      let digest = SHA256.hash(data: Data(host.utf8)).prefix(8)
      return "v2-" + digest.map { String(format: "%02x", $0) }.joined() + "-"
    }
    var name: String {
      let material = [host, path, revision].map { "\($0.utf8.count):\($0)" }.joined()
      let hash = SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
      let ext = (path as NSString).pathExtension.lowercased()
      let suffix =
        !ext.isEmpty && ext.count <= 12 && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        ? ext : "bin"
      return Self.hostPrefix(host) + hash + "." + suffix
    }
  }
  public static let shared = RemoteFileCache()
  private let directory: URL
  private let byteLimit: Int
  private let countLimit: Int
  private let manager = FileManager.default
  private var lastAccess = Date.distantPast

  public init(
    directory: URL = URL.cachesDirectory.appending(path: "ai.forcas.app/Workspace"),
    byteLimit: Int = 268_435_456, countLimit: Int = 512
  ) {
    self.directory = directory
    self.byteLimit = max(0, byteLimit)
    self.countLimit = max(1, countLimit)
  }
  private func touch(_ url: URL) {
    lastAccess = max(Date(), lastAccess.addingTimeInterval(0.000_01))
    try? manager.setAttributes([.modificationDate: lastAccess], ofItemAtPath: url.path)
  }
  private static func isSensitiveKey(_ key: Key) -> Bool {
    isSensitivePath(key.path.split(separator: "/").map(String.init))
  }

  public func lookup(_ key: Key, size: Int? = nil) -> URL? {
    guard !Self.isSensitiveKey(key) else { return nil }
    let url = directory.appendingPathComponent(key.name)
    guard
      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
      values.isRegularFile == true, values.isSymbolicLink != true,
      size == nil || values.fileSize == size
    else { return nil }
    touch(url)
    return url
  }
  public func remove(_ key: Key) { try? manager.removeItem(at: directory.appendingPathComponent(key.name)) }

  public func removeHost(_ host: String) { remove(prefix: Key.hostPrefix(host)) }

  /// Every copy of a remote file. Unsaved edits live in the editor, not here.
  public func removeAll() { remove(prefix: "v2-") }

  private func remove(prefix: String) {
    guard let entries = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    else {
      return
    }
    for entry in entries where entry.lastPathComponent.hasPrefix(prefix) {
      try? manager.removeItem(at: entry)
    }
  }
  @discardableResult
  public func store(_ data: Data, for key: Key) throws -> URL {
    guard !Self.isSensitiveKey(key) else { throw OrcaFileProblem.unsupported }
    guard data.count <= byteLimit else { throw OrcaFileProblem.large }
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let url = directory.appendingPathComponent(key.name)
    try data.write(to: url, options: .atomic)
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    touch(url)
    let keys: Set<URLResourceKey> = [
      .fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey
    ]
    let entries = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
    var candidates: [(url: URL, size: Int, date: Date)] = []
    var bytes = data.count
    for entry in entries where entry.lastPathComponent != key.name && entry.lastPathComponent.hasPrefix("v2-")
    {
      guard let info = try? entry.resourceValues(forKeys: keys), info.isRegularFile == true,
        info.isSymbolicLink != true, let size = info.fileSize
      else { continue }
      candidates.append((entry, size, info.contentModificationDate ?? .distantPast))
      bytes += size
    }
    var count = candidates.count + 1
    for victim in candidates.sorted(by: { $0.date < $1.date }) {
      if count <= countLimit && bytes <= byteLimit { break }
      try manager.removeItem(at: victim.url)
      bytes -= victim.size
      count -= 1
    }
    return url
  }
}
