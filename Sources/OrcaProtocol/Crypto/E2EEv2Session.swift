import CryptoKit
import Foundation

public enum OrcaE2EETransportKind: String, Codable, Sendable {
  case direct
  case relay
}

public enum OrcaE2EEDirection: UInt8, Sendable {
  case mobileToDesktop = 0
  case desktopToMobile = 1
}

public enum OrcaE2EEPayloadKind: UInt8, Sendable {
  case text = 0
  case binary = 1
}

public struct E2EEv2Context: Codable, Equatable, Sendable {
  public let `protocol`: String
  public let initiator: String
  public let responder: String
  public let transport: String
  public let relayHostId: String?

  public init(transport: OrcaE2EETransportKind = .direct, relayHostId: String? = nil) {
    self.protocol = "orca-mobile-e2ee"
    self.initiator = "mobile"
    self.responder = "desktop"
    self.transport = transport.rawValue
    self.relayHostId = relayHostId
  }
}

public struct E2EEv2Capabilities: Codable, Equatable, Sendable {
  public let framing: [Int]
  public let payloadKinds: [String]

  public init() {
    self.framing = [2]
    self.payloadKinds = ["text", "binary"]
  }
}

public struct E2EEv2Selection: Codable, Equatable, Sendable {
  public let framing: Int
  public let payloadKinds: [String]

  public init(framing: Int, payloadKinds: [String]) {
    self.framing = framing
    self.payloadKinds = payloadKinds
  }
}

public struct E2EEv2Hello: Codable, Equatable, Sendable {
  public let type: String
  public let v: Int
  public let clientPublicKeyB64: String
  public let clientNonceB64: String
  public let capabilities: E2EEv2Capabilities
  public let context: E2EEv2Context

  public init(
    type: String,
    v: Int,
    clientPublicKeyB64: String,
    clientNonceB64: String,
    capabilities: E2EEv2Capabilities,
    context: E2EEv2Context
  ) {
    self.type = type
    self.v = v
    self.clientPublicKeyB64 = clientPublicKeyB64
    self.clientNonceB64 = clientNonceB64
    self.capabilities = capabilities
    self.context = context
  }
}

public struct E2EEv2Ready: Codable, Equatable, Sendable {
  public let type: String
  public let v: Int
  public let desktopPublicKeyB64: String
  public let clientNonceB64: String
  public let desktopNonceB64: String
  public let selection: E2EEv2Selection
  public let context: E2EEv2Context

  public init(
    type: String,
    v: Int,
    desktopPublicKeyB64: String,
    clientNonceB64: String,
    desktopNonceB64: String,
    selection: E2EEv2Selection,
    context: E2EEv2Context
  ) {
    self.type = type
    self.v = v
    self.desktopPublicKeyB64 = desktopPublicKeyB64
    self.clientNonceB64 = clientNonceB64
    self.desktopNonceB64 = desktopNonceB64
    self.selection = selection
    self.context = context
  }
}

public struct E2EEv2KeySchedule: Equatable, Sendable {
  public let mobileToDesktopKey: Data
  public let desktopToMobileKey: Data
  public let sessionId: Data
  public let transcriptHash: Data
}

public enum E2EEv2Error: Error, LocalizedError, Equatable, Sendable {
  case invalidKeyLength
  case invalidReadyFrame
  case pinnedKeyMismatch
  case notReady
  case decryptFailed

  public var errorDescription: String? {
    switch self {
    case .invalidKeyLength: return "Invalid E2EE key length"
    case .invalidReadyFrame: return "Invalid e2ee_ready frame"
    case .pinnedKeyMismatch: return "Host public key does not match paired key"
    case .notReady: return "E2EE session is not ready"
    case .decryptFailed: return "Failed to decrypt E2EE v2 frame"
    }
  }
}

/// Bit-for-bit implementation of Orca's `orca-mobile-e2ee` v2 handshake, HKDF-SHA256
/// key schedule, and counter-bound XSalsa20-Poly1305 framing.
public struct E2EEv2ClientSession: Sendable {
  public static let transcriptDomain = "orca-mobile-e2ee/v2/transcript"
  private static let saltLabel = Data("orca-mobile-e2ee/v2/salt\0".utf8)
  private static let infoLabel = Data("orca-mobile-e2ee/v2/session\0".utf8)
  private static let frameVersion: UInt8 = 2
  private static let headerLength = 32 + 1 + 1 + 8

  public let hello: E2EEv2Hello
  private let clientSecretKey: Data
  private let pinnedDesktopPublicKey: Data
  private let clientPublicKey: Data
  private let clientNonce: Data

  private var schedule: E2EEv2KeySchedule?
  private var inboundCounter: UInt64 = 0
  private var outboundCounter: UInt64 = 0

  public var isReady: Bool { schedule != nil }
  public var transcriptHashB64: String? { schedule?.transcriptHash.base64EncodedString() }

  public init(
    desktopPublicKeyB64: String,
    transport: OrcaE2EETransportKind = .direct,
    relayHostId: String? = nil,
    clientKeyPair: (publicKey: Data, secretKey: Data)? = nil,
    clientNonce: Data? = nil
  ) throws {
    guard let pinned = Data(base64Encoded: desktopPublicKeyB64), pinned.count == 32 else {
      throw E2EEv2Error.invalidKeyLength
    }
    let keyPair = clientKeyPair ?? NaClSecretBox.generateKeyPair()
    let nonce = clientNonce ?? Self.randomBytes(32)
    guard keyPair.publicKey.count == 32, keyPair.secretKey.count == 32, nonce.count == 32 else {
      throw E2EEv2Error.invalidKeyLength
    }
    self.clientSecretKey = keyPair.secretKey
    self.clientPublicKey = keyPair.publicKey
    self.pinnedDesktopPublicKey = pinned
    self.clientNonce = nonce
    self.hello = E2EEv2Hello(
      type: "e2ee_hello",
      v: 2,
      clientPublicKeyB64: keyPair.publicKey.base64EncodedString(),
      clientNonceB64: nonce.base64EncodedString(),
      capabilities: E2EEv2Capabilities(),
      context: E2EEv2Context(transport: transport, relayHostId: relayHostId)
    )
  }

  public func helloJSON() throws -> String {
    let data = try JSONEncoder().encode(hello)
    return String(decoding: data, as: UTF8.self)
  }

  public mutating func acceptReadyJSON(_ text: String) throws {
    guard let data = text.data(using: .utf8),
      let ready = try? JSONDecoder().decode(E2EEv2Ready.self, from: data)
    else {
      throw E2EEv2Error.invalidReadyFrame
    }
    try acceptReady(ready)
  }

  public mutating func acceptReady(_ ready: E2EEv2Ready) throws {
    guard ready.type == "e2ee_ready",
      ready.v == 2,
      ready.clientNonceB64 == hello.clientNonceB64,
      ready.selection.framing == 2,
      ready.selection.payloadKinds == ["text", "binary"],
      ready.context == hello.context,
      let desktopPub = Data(base64Encoded: ready.desktopPublicKeyB64), desktopPub.count == 32,
      let desktopNonce = Data(base64Encoded: ready.desktopNonceB64), desktopNonce.count == 32
    else {
      throw E2EEv2Error.invalidReadyFrame
    }
    guard NaClSecretBox.constantTimeEquals(Array(desktopPub), Array(pinnedDesktopPublicKey)) else {
      throw E2EEv2Error.pinnedKeyMismatch
    }

    let transcript = Self.encodeTranscript(
      hello: hello,
      ready: ready,
      clientPublicKey: clientPublicKey,
      desktopPublicKey: desktopPub,
      clientNonce: clientNonce,
      desktopNonce: desktopNonce
    )
    let sharedSecret = try NaClSecretBox.deriveBoxSharedKey(
      ourSecretKey: clientSecretKey,
      peerPublicKey: desktopPub
    )
    self.schedule = Self.deriveKeySchedule(
      sharedSecret: sharedSecret,
      transcript: transcript,
      clientNonce: clientNonce,
      desktopNonce: desktopNonce
    )
  }

  public mutating func sealTokenAuth(
    deviceToken: String,
    clientCapabilities: [String]? = nil
  ) throws -> String {
    guard let transcriptHashB64 else { throw E2EEv2Error.notReady }
    var payload: [String: JSONValue] = [
      "type": .string("e2ee_auth"),
      "v": .int(2),
      "transcriptHashB64": .string(transcriptHashB64),
      "deviceToken": .string(deviceToken)
    ]
    if let clientCapabilities {
      payload["clientCapabilities"] = .array(clientCapabilities.map(JSONValue.string))
    }
    let text = try JSONValue.object(payload).encodeToString()
    return try sealText(text)
  }

  public func isAuthenticatedReply(_ plaintext: String) -> Bool {
    guard let transcriptHashB64,
      let parsed = try? JSONValue.decode(from: plaintext),
      let dict = parsed.objectValue,
      dict.count == 3,
      dict["type"]?.stringValue == "e2ee_authenticated",
      dict["v"]?.intValue == 2,
      dict["transcriptHashB64"]?.stringValue == transcriptHashB64
    else {
      return false
    }
    return true
  }

  public mutating func sealText(_ plaintext: String) throws -> String {
    let sealed = try seal(Data(plaintext.utf8), payloadKind: .text)
    return sealed.base64EncodedString()
  }

  public mutating func openText(_ frameB64: String) throws -> String {
    guard let frame = Data(base64Encoded: frameB64) else {
      throw E2EEv2Error.decryptFailed
    }
    let opened = try open(frame, payloadKind: .text)
    return String(decoding: opened, as: UTF8.self)
  }

  public mutating func seal(_ payload: Data, payloadKind: OrcaE2EEPayloadKind) throws -> Data {
    guard let schedule else { throw E2EEv2Error.notReady }
    let frame = Self.sealFrame(
      payload: payload,
      key: schedule.mobileToDesktopKey,
      sessionId: schedule.sessionId,
      direction: .mobileToDesktop,
      payloadKind: payloadKind,
      counter: outboundCounter
    )
    outboundCounter &+= 1
    return frame
  }

  public mutating func open(_ frame: Data, payloadKind: OrcaE2EEPayloadKind) throws -> Data {
    guard let schedule else { throw E2EEv2Error.notReady }
    guard
      let plaintext = Self.openFrame(
        frame: frame,
        key: schedule.desktopToMobileKey,
        sessionId: schedule.sessionId,
        direction: .desktopToMobile,
        payloadKind: payloadKind,
        expectedCounter: inboundCounter
      )
    else {
      throw E2EEv2Error.decryptFailed
    }
    inboundCounter &+= 1
    return plaintext
  }

  // MARK: - Canonical Transcript & Key Schedule

  public static func encodeTranscript(
    hello: E2EEv2Hello,
    ready: E2EEv2Ready,
    clientPublicKey: Data,
    desktopPublicKey: Data,
    clientNonce: Data,
    desktopNonce: Data
  ) -> Data {
    let fields: [(String, Data)] = [
      ("domain", Data(transcriptDomain.utf8)),
      ("mobile-to-desktop.type", Data(hello.type.utf8)),
      ("mobile-to-desktop.version", beUInt32(UInt32(hello.v))),
      ("mobile-to-desktop.client-public-key", clientPublicKey),
      ("mobile-to-desktop.client-nonce", clientNonce),
      ("mobile-to-desktop.capabilities.framing", encodeNumberList(hello.capabilities.framing)),
      (
        "mobile-to-desktop.capabilities.payload-kinds",
        encodeStringList(hello.capabilities.payloadKinds)
      ),
      ("mobile-to-desktop.context.protocol", Data(hello.context.protocol.utf8)),
      ("mobile-to-desktop.context.initiator", Data(hello.context.initiator.utf8)),
      ("mobile-to-desktop.context.responder", Data(hello.context.responder.utf8)),
      ("mobile-to-desktop.context.transport", Data(hello.context.transport.utf8)),
      ("mobile-to-desktop.context.relay-host-id", Data((hello.context.relayHostId ?? "").utf8)),
      ("desktop-to-mobile.type", Data(ready.type.utf8)),
      ("desktop-to-mobile.version", beUInt32(UInt32(ready.v))),
      ("desktop-to-mobile.desktop-public-key", desktopPublicKey),
      ("desktop-to-mobile.client-nonce-echo", clientNonce),
      ("desktop-to-mobile.desktop-nonce", desktopNonce),
      ("desktop-to-mobile.selection.framing", beUInt32(UInt32(ready.selection.framing))),
      ("desktop-to-mobile.selection.payload-kinds", encodeStringList(ready.selection.payloadKinds)),
      ("desktop-to-mobile.context.protocol", Data(ready.context.protocol.utf8)),
      ("desktop-to-mobile.context.initiator", Data(ready.context.initiator.utf8)),
      ("desktop-to-mobile.context.responder", Data(ready.context.responder.utf8)),
      ("desktop-to-mobile.context.transport", Data(ready.context.transport.utf8)),
      ("desktop-to-mobile.context.relay-host-id", Data((ready.context.relayHostId ?? "").utf8))
    ]
    var out = Data()
    for (name, value) in fields {
      let nameBytes = Data(name.utf8)
      out.append(beUInt32(UInt32(nameBytes.count)))
      out.append(nameBytes)
      out.append(beUInt32(UInt32(value.count)))
      out.append(value)
    }
    return out
  }

  public static func deriveKeySchedule(
    sharedSecret: Data,
    transcript: Data,
    clientNonce: Data,
    desktopNonce: Data
  ) -> E2EEv2KeySchedule {
    let transcriptHash = Data(SHA256.hash(data: transcript))
    var saltInput = Data(capacity: saltLabel.count + clientNonce.count + desktopNonce.count)
    saltInput.append(saltLabel)
    saltInput.append(clientNonce)
    saltInput.append(desktopNonce)
    let salt = Data(SHA256.hash(data: saltInput))

    var info = Data(capacity: infoLabel.count + transcriptHash.count)
    info.append(infoLabel)
    info.append(transcriptHash)

    let derived = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: sharedSecret),
      salt: salt,
      info: info,
      outputByteCount: 96
    )
    let expanded = derived.withUnsafeBytes { Data($0) }
    return E2EEv2KeySchedule(
      mobileToDesktopKey: expanded.subdata(in: 0..<32),
      desktopToMobileKey: expanded.subdata(in: 32..<64),
      sessionId: expanded.subdata(in: 64..<96),
      transcriptHash: transcriptHash
    )
  }

  public static func sealFrame(
    payload: Data,
    key: Data,
    sessionId: Data,
    direction: OrcaE2EEDirection,
    payloadKind: OrcaE2EEPayloadKind,
    counter: UInt64
  ) -> Data {
    let header = encodeHeader(
      sessionId: sessionId,
      direction: direction,
      payloadKind: payloadKind,
      counter: counter
    )
    let nonce = encodeNonce(
      sessionId: sessionId,
      direction: direction,
      payloadKind: payloadKind,
      counter: counter
    )
    var plaintext = Data(capacity: header.count + payload.count)
    plaintext.append(header)
    plaintext.append(payload)
    let box = NaClSecretBox.seal(message: plaintext, nonce: nonce, key: key)
    var frame = Data(capacity: nonce.count + box.count)
    frame.append(nonce)
    frame.append(box)
    return frame
  }

  public static func openFrame(
    frame: Data,
    key: Data,
    sessionId: Data,
    direction: OrcaE2EEDirection,
    payloadKind: OrcaE2EEPayloadKind,
    expectedCounter: UInt64
  ) -> Data? {
    let minLen = NaClSecretBox.nonceLength + NaClSecretBox.macLength + headerLength
    guard frame.count >= minLen else { return nil }
    let expectedNonce = encodeNonce(
      sessionId: sessionId,
      direction: direction,
      payloadKind: payloadKind,
      counter: expectedCounter
    )
    let receivedNonce = frame.subdata(in: 0..<NaClSecretBox.nonceLength)
    guard NaClSecretBox.constantTimeEquals(Array(receivedNonce), Array(expectedNonce)) else {
      return nil
    }
    let box = frame.subdata(in: NaClSecretBox.nonceLength..<frame.count)
    guard let plaintext = NaClSecretBox.open(box: box, nonce: expectedNonce, key: key),
      plaintext.count >= headerLength
    else {
      return nil
    }
    let expectedHeader = encodeHeader(
      sessionId: sessionId,
      direction: direction,
      payloadKind: payloadKind,
      counter: expectedCounter
    )
    let receivedHeader = plaintext.subdata(in: 0..<headerLength)
    guard NaClSecretBox.constantTimeEquals(Array(receivedHeader), Array(expectedHeader)) else {
      return nil
    }
    return plaintext.subdata(in: headerLength..<plaintext.count)
  }

  private static func encodeHeader(
    sessionId: Data,
    direction: OrcaE2EEDirection,
    payloadKind: OrcaE2EEPayloadKind,
    counter: UInt64
  ) -> Data {
    var out = Data(capacity: headerLength)
    out.append(sessionId)
    out.append(direction.rawValue)
    out.append(payloadKind.rawValue)
    out.append(beUInt64(counter))
    return out
  }

  private static func encodeNonce(
    sessionId: Data,
    direction: OrcaE2EEDirection,
    payloadKind: OrcaE2EEPayloadKind,
    counter: UInt64
  ) -> Data {
    var out = Data(capacity: 24)
    out.append(sessionId.subdata(in: 0..<12))
    out.append(frameVersion)
    out.append(direction.rawValue)
    out.append(payloadKind.rawValue)
    out.append(0)
    out.append(beUInt64(counter))
    return out
  }

  private static func encodeNumberList(_ values: [Int]) -> Data {
    var out = beUInt32(UInt32(values.count))
    for value in values {
      out.append(beUInt32(UInt32(value)))
    }
    return out
  }

  private static func encodeStringList(_ values: [String]) -> Data {
    var out = beUInt32(UInt32(values.count))
    for string in values {
      let bytes = Data(string.utf8)
      out.append(beUInt32(UInt32(bytes.count)))
      out.append(bytes)
    }
    return out
  }

  private static func beUInt32(_ value: UInt32) -> Data {
    var big = value.bigEndian
    return withUnsafeBytes(of: &big) { Data($0) }
  }

  private static func beUInt64(_ value: UInt64) -> Data {
    var big = value.bigEndian
    return withUnsafeBytes(of: &big) { Data($0) }
  }

  private static func randomBytes(_ count: Int) -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
    precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
    return Data(bytes)
  }
}
