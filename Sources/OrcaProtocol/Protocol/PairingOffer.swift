import Darwin
import Foundation

public struct OrcaPairingOffer: Codable, Equatable, Sendable {
  public let v: Int
  public let endpoint: String
  public let deviceToken: String
  public let publicKeyB64: String
  public let pairedDeviceId: String?
  public let scope: String?

  public init(
    v: Int = 2,
    endpoint: String,
    deviceToken: String,
    publicKeyB64: String,
    pairedDeviceId: String? = nil,
    scope: String? = "runtime"
  ) {
    self.v = v
    self.endpoint = endpoint
    self.deviceToken = deviceToken
    self.publicKeyB64 = publicKeyB64
    self.pairedDeviceId = pairedDeviceId
    self.scope = scope
  }
}

public enum OrcaPairingError: Error, LocalizedError, Equatable, Sendable {
  case invalidURL
  case invalidBase64
  case invalidPayload

  public var errorDescription: String? {
    switch self {
    case .invalidURL:
      return "Invalid pairing URL (expected orca://pair?code=... or forcas://pair?code=...)"
    case .invalidBase64:
      return "Pairing code is not valid base64url"
    case .invalidPayload:
      return "Pairing payload could not be decoded"
    }
  }
}

public enum OrcaPairingParser {
  public static func parse(_ rawInput: String) throws -> OrcaPairingOffer {
    let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw OrcaPairingError.invalidURL }

    let lower = trimmed.lowercased()
    let code: String
    if lower.hasPrefix("orca://") || lower.hasPrefix("forcas://") {
      guard let components = URLComponents(string: trimmed),
        let scheme = components.scheme?.lowercased(),
        scheme == "orca" || scheme == "forcas",
        components.host?.lowercased() == "pair"
      else {
        throw OrcaPairingError.invalidURL
      }
      if let queryCode = components.queryItems?.first(where: { $0.name == "code" })?.value,
        !queryCode.isEmpty
      {
        code = queryCode
      } else if let fragment = components.fragment, !fragment.isEmpty {
        code = fragment
      } else {
        throw OrcaPairingError.invalidURL
      }
    } else if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
      guard let components = URLComponents(string: trimmed),
        let fragment = components.fragment, !fragment.isEmpty
      else {
        throw OrcaPairingError.invalidURL
      }
      if let pairIdx = fragment.range(of: "pair=") {
        code = String(fragment[pairIdx.upperBound...])
      } else if let codeIdx = fragment.range(of: "code=") {
        code = String(fragment[codeIdx.upperBound...])
      } else {
        code = fragment
      }
    } else {
      code = trimmed
    }

    let base64 = normalizeBase64URL(code)
    guard let data = Data(base64Encoded: base64) else {
      throw OrcaPairingError.invalidBase64
    }
    guard let offer = try? JSONDecoder().decode(OrcaPairingOffer.self, from: data),
      !offer.endpoint.isEmpty,
      !offer.deviceToken.isEmpty,
      !offer.publicKeyB64.isEmpty
    else {
      throw OrcaPairingError.invalidPayload
    }
    return offer
  }

  private static func normalizeBase64URL(_ input: String) -> String {
    var s =
      input
      .replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    let rem = s.count % 4
    if rem != 0 {
      s.append(String(repeating: "=", count: 4 - rem))
    }
    return s
  }
}

public struct OrcaRuntimeTransportMeta: Codable, Equatable, Sendable {
  public let kind: String
  public let endpoint: String

  public init(kind: String, endpoint: String) {
    self.kind = kind
    self.endpoint = endpoint
  }
}

public struct OrcaRuntimeMetadata: Codable, Equatable, Sendable {
  public let runtimeId: String
  public let pid: Int
  public let transports: [OrcaRuntimeTransportMeta]
  public let authToken: String?
  public let startedAt: Double

  public init(
    runtimeId: String,
    pid: Int,
    transports: [OrcaRuntimeTransportMeta],
    authToken: String?,
    startedAt: Double
  ) {
    self.runtimeId = runtimeId
    self.pid = pid
    self.transports = transports
    self.authToken = authToken
    self.startedAt = startedAt
  }

  public var unixSocketPath: String? {
    transports.first(where: { $0.kind == "unix" })?.endpoint
  }

  public var websocketEndpoint: String? {
    transports.first(where: { $0.kind == "websocket" })?.endpoint
  }

  public static func defaultUserDataPaths() -> [URL] {
    var urls: [URL] = []
    // Explicit profiles must never fall through to the user's production runtime.
    for key in ["ORCA_USER_DATA_PATH", "ORCA_USER_DATA"] {
      if let path = ProcessInfo.processInfo.environment[key], !path.isEmpty {
        return [URL(fileURLWithPath: path, isDirectory: true)]
      }
    }
    let home = FileManager.default.homeDirectoryForCurrentUser
    let appSupport = home.appendingPathComponent("Library/Application Support", isDirectory: true)
    urls.append(appSupport.appendingPathComponent("orca", isDirectory: true))
    urls.append(appSupport.appendingPathComponent("Orca", isDirectory: true))
    return urls
  }

  public static func discoverLocal() -> DiscoveredLocalRuntime? {
    for dir in defaultUserDataPaths() {
      let file = dir.appendingPathComponent("orca-runtime.json")
      guard let data = try? Data(contentsOf: file),
        let meta = try? JSONDecoder().decode(OrcaRuntimeMetadata.self, from: data),
        meta.unixSocketPath != nil
      else {
        continue
      }
      if let pid = pid_t(exactly: meta.pid), pid > 0, kill(pid, 0) == 0 || errno == EPERM {
        return DiscoveredLocalRuntime(metadata: meta, userDataPath: dir)
      }
    }
    return nil
  }
}

public struct DiscoveredLocalRuntime: Equatable, Sendable {
  public let metadata: OrcaRuntimeMetadata
  public let userDataPath: URL

  public init(metadata: OrcaRuntimeMetadata, userDataPath: URL) {
    self.metadata = metadata
    self.userDataPath = userDataPath
  }
}

public protocol LocalRuntimeDiscovering: Sendable {
  func discoverLocal() -> DiscoveredLocalRuntime?
}

public struct SystemLocalRuntimeDiscoverer: LocalRuntimeDiscovering {
  public init() {}

  public func discoverLocal() -> DiscoveredLocalRuntime? {
    OrcaRuntimeMetadata.discoverLocal()
  }
}
