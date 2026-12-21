import Foundation
import OrcaProtocol
import Security

public protocol CredentialStoring: Sendable {
  func loadPairingOffer() -> OrcaPairingOffer?
  func savePairingOffer(_ offer: OrcaPairingOffer) throws
  func clearPairingOffer()
}

public enum CredentialStoreError: Error, LocalizedError, Equatable, Sendable {
  case keychainError(OSStatus)

  public var errorDescription: String? {
    switch self {
    case .keychainError(let status):
      if let message = SecCopyErrorMessageString(status, nil) as String? {
        return "Keychain error (\(status)): \(message)"
      }
      return "Keychain error (\(status))"
    }
  }
}

/// Stores Orca pairing credentials (`deviceToken` + pinned host public key) in the macOS Keychain
/// (`Security.framework`), transparently migrating any legacy plaintext `~/.config/*/pairing.json`.
public final class KeychainCredentialStore: CredentialStoring {
  public let service: String
  public let account: String
  private let legacyURLs: [URL]

  public init(
    service: String = "ai.forcas.app",
    account: String = "orca-pairing-offer",
    legacyURLs: [URL]? = nil
  ) {
    self.service = service
    self.account = account
    if let legacyURLs {
      self.legacyURLs = legacyURLs
    } else {
      let home = FileManager.default.homeDirectoryForCurrentUser
      self.legacyURLs = [
        home.appendingPathComponent(".config/forcas/pairing.json"),
        home.appendingPathComponent(".config/orca-island/pairing.json")
      ]
    }
  }

  public func loadPairingOffer() -> OrcaPairingOffer? {
    if let keychainOffer = readFromKeychain() {
      return keychainOffer
    }
    return migrateLegacyPlaintextIfPresent()
  }

  public func savePairingOffer(_ offer: OrcaPairingOffer) throws {
    let data = try JSONEncoder().encode(offer)
    let query = baseQuery()
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    ]

    let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if updateStatus == errSecSuccess {
      removeLegacyPlaintextFiles()
      return
    }
    if updateStatus != errSecItemNotFound {
      AppLogger.credentials.error("Keychain update failed with OSStatus \(updateStatus)")
      throw CredentialStoreError.keychainError(updateStatus)
    }

    var addQuery = query
    for (key, value) in attributes {
      addQuery[key] = value
    }
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    guard addStatus == errSecSuccess else {
      AppLogger.credentials.error("Keychain add failed with OSStatus \(addStatus)")
      throw CredentialStoreError.keychainError(addStatus)
    }
    removeLegacyPlaintextFiles()
  }

  public func clearPairingOffer() {
    let status = SecItemDelete(baseQuery() as CFDictionary)
    if status != errSecSuccess && status != errSecItemNotFound {
      AppLogger.credentials.warning("Keychain delete returned OSStatus \(status)")
    }
    removeLegacyPlaintextFiles()
  }

  private func baseQuery() -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account
    ]
  }

  private func readFromKeychain() -> OrcaPairingOffer? {
    var query = baseQuery()
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne

    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound {
      return nil
    }
    guard status == errSecSuccess, let data = item as? Data else {
      AppLogger.credentials.warning("Keychain read returned OSStatus \(status)")
      return nil
    }
    do {
      return try JSONDecoder().decode(OrcaPairingOffer.self, from: data)
    } catch {
      AppLogger.credentials.error("Keychain pairing entry corrupted: \(error.localizedDescription)")
      return nil
    }
  }

  private func migrateLegacyPlaintextIfPresent() -> OrcaPairingOffer? {
    for url in legacyURLs {
      guard FileManager.default.fileExists(atPath: url.path) else { continue }
      do {
        let data = try Data(contentsOf: url)
        let offer = try JSONDecoder().decode(OrcaPairingOffer.self, from: data)
        try savePairingOffer(offer)
        AppLogger.credentials.info("Migrated legacy pairing file into macOS Keychain")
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
