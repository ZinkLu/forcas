import Foundation
import OrcaProtocol
import XCTest

final class CryptoAndHandshakeTests: XCTestCase {
  func testMobileE2EEV2OfficialTestVector() throws {
    let clientPub = Data(repeating: 1, count: 32)
    let clientNonce = Data(repeating: 2, count: 32)
    let desktopPub = Data(repeating: 3, count: 32)
    let desktopNonce = Data(repeating: 4, count: 32)
    let sharedSecret = Data(repeating: 5, count: 32)

    let context = E2EEv2Context(transport: .relay, relayHostId: "AbCdEf0123_-xyZ9")
    let hello = E2EEv2Hello(
      type: "e2ee_hello",
      v: 2,
      clientPublicKeyB64: clientPub.base64EncodedString(),
      clientNonceB64: clientNonce.base64EncodedString(),
      capabilities: E2EEv2Capabilities(),
      context: context
    )
    let ready = E2EEv2Ready(
      type: "e2ee_ready",
      v: 2,
      desktopPublicKeyB64: desktopPub.base64EncodedString(),
      clientNonceB64: clientNonce.base64EncodedString(),
      desktopNonceB64: desktopNonce.base64EncodedString(),
      selection: E2EEv2Selection(framing: 2, payloadKinds: ["text", "binary"]),
      context: context
    )

    let transcript = E2EEv2ClientSession.encodeTranscript(
      hello: hello,
      ready: ready,
      clientPublicKey: clientPub,
      desktopPublicKey: desktopPub,
      clientNonce: clientNonce,
      desktopNonce: desktopNonce
    )
    XCTAssertEqual(transcript.count, 1347)

    let schedule = E2EEv2ClientSession.deriveKeySchedule(
      sharedSecret: sharedSecret,
      transcript: transcript,
      clientNonce: clientNonce,
      desktopNonce: desktopNonce
    )
    XCTAssertEqual(
      schedule.transcriptHash.hexString,
      "ca6385f8bbf64a223fdd59587bfb67e2373891ce9e6d85ab41df8b7a20a168e3"
    )
    XCTAssertEqual(
      schedule.mobileToDesktopKey.hexString,
      "df17ff534df77fd3a30999f4e6200c8fcedefbb15d369301ca62c3cdfea9559a"
    )
    XCTAssertEqual(
      schedule.desktopToMobileKey.hexString,
      "71365fcf8212a6d63caf909ee28de3c8f689682ef298a374136055e0ab1cde4a"
    )
    XCTAssertEqual(
      schedule.sessionId.hexString,
      "339ae1f2bdff63481857d2813c2f19dd1f5aa4824705d5e5daeb25dae7b9196e"
    )
  }

  func testTweetNaClReferenceInteroperability() throws {
    let skA = Data((0..<32).map { UInt8($0 + 1) })
    let pubB = Data(hex: "8dafcfeeae9045ee9a78d78a99fcf32e7781e441eb073096c342b8e2dcc3b612")!
    let shared = try NaClSecretBox.deriveBoxSharedKey(ourSecretKey: skA, peerPublicKey: pubB)
    XCTAssertEqual(
      shared.hexString,
      "9675937248a2e5e7b2652d6c537fd71ce10e21421ab30461afdc4d5fdc493e76"
    )

    let nonce = Data((0..<24).map { UInt8(($0 * 7) & 0xff) })
    let msg = Data("orca-island-nacl-test-payload-0123456789".utf8)
    let box = NaClSecretBox.seal(message: msg, nonce: nonce, key: shared)
    XCTAssertEqual(
      box.hexString,
      "2e690581038efc8fc47879617f4e268932dfb1ae0a70074458e407bc7bfcaf7f23ed4cf979702766bbb9b5df825847a39b06e5743c69862f"
    )
    XCTAssertEqual(NaClSecretBox.open(box: box, nonce: nonce, key: shared), msg)
  }

  func testE2EEv2FramingRejectsReplayWrongDirectionWrongKindAndTampering() {
    let key = Data((0..<32).map { UInt8($0) })
    let sessionId = Data((32..<64).map { UInt8($0) })
    let payload = Data("{\"id\":\"1\",\"method\":\"bots.list\"}".utf8)

    let frame = E2EEv2ClientSession.sealFrame(
      payload: payload,
      key: key,
      sessionId: sessionId,
      direction: .mobileToDesktop,
      payloadKind: .text,
      counter: 0
    )

    XCTAssertEqual(
      E2EEv2ClientSession.openFrame(
        frame: frame,
        key: key,
        sessionId: sessionId,
        direction: .mobileToDesktop,
        payloadKind: .text,
        expectedCounter: 0
      ),
      payload
    )
    XCTAssertNil(
      E2EEv2ClientSession.openFrame(
        frame: frame,
        key: key,
        sessionId: sessionId,
        direction: .mobileToDesktop,
        payloadKind: .text,
        expectedCounter: 1
      )
    )
    XCTAssertNil(
      E2EEv2ClientSession.openFrame(
        frame: frame,
        key: key,
        sessionId: sessionId,
        direction: .desktopToMobile,
        payloadKind: .text,
        expectedCounter: 0
      )
    )
    XCTAssertNil(
      E2EEv2ClientSession.openFrame(
        frame: frame,
        key: key,
        sessionId: sessionId,
        direction: .mobileToDesktop,
        payloadKind: .binary,
        expectedCounter: 0
      )
    )

    var tampered = frame
    tampered[tampered.count - 1] ^= 0xff
    XCTAssertNil(
      E2EEv2ClientSession.openFrame(
        frame: tampered,
        key: key,
        sessionId: sessionId,
        direction: .mobileToDesktop,
        payloadKind: .text,
        expectedCounter: 0
      )
    )
  }

  func testFullClientServerE2EEv2HandshakeAndBidirectionalMessages() throws {
    let desktopKeys = NaClSecretBox.generateKeyPair()
    let desktopNonce = Data((100..<132).map { UInt8($0) })

    var client = try E2EEv2ClientSession(
      desktopPublicKeyB64: desktopKeys.publicKey.base64EncodedString(),
      transport: .direct
    )
    let helloText = try client.helloJSON()
    let decodedHello = try JSONDecoder().decode(E2EEv2Hello.self, from: Data(helloText.utf8))
    let clientPub = try XCTUnwrap(Data(base64Encoded: decodedHello.clientPublicKeyB64))
    let clientNonce = try XCTUnwrap(Data(base64Encoded: decodedHello.clientNonceB64))

    let ready = E2EEv2Ready(
      type: "e2ee_ready",
      v: 2,
      desktopPublicKeyB64: desktopKeys.publicKey.base64EncodedString(),
      clientNonceB64: decodedHello.clientNonceB64,
      desktopNonceB64: desktopNonce.base64EncodedString(),
      selection: E2EEv2Selection(framing: 2, payloadKinds: ["text", "binary"]),
      context: decodedHello.context
    )
    let readyJSON = String(decoding: try JSONEncoder().encode(ready), as: UTF8.self)
    try client.acceptReadyJSON(readyJSON)
    XCTAssertTrue(client.isReady)

    // Simulated desktop responder derives the identical symmetric schedule.
    let serverTranscript = E2EEv2ClientSession.encodeTranscript(
      hello: decodedHello,
      ready: ready,
      clientPublicKey: clientPub,
      desktopPublicKey: desktopKeys.publicKey,
      clientNonce: clientNonce,
      desktopNonce: desktopNonce
    )
    let serverShared = try NaClSecretBox.deriveBoxSharedKey(
      ourSecretKey: desktopKeys.secretKey,
      peerPublicKey: clientPub
    )
    let serverSchedule = E2EEv2ClientSession.deriveKeySchedule(
      sharedSecret: serverShared,
      transcript: serverTranscript,
      clientNonce: clientNonce,
      desktopNonce: desktopNonce
    )

    // Client sends counter-0 sealed e2ee_auth; server decrypts and verifies token & transcript hash.
    let authFrameB64 = try client.sealTokenAuth(deviceToken: "tok_live_999")
    let authFrame = try XCTUnwrap(Data(base64Encoded: authFrameB64))
    let serverAuthPlain = try XCTUnwrap(
      E2EEv2ClientSession.openFrame(
        frame: authFrame,
        key: serverSchedule.mobileToDesktopKey,
        sessionId: serverSchedule.sessionId,
        direction: .mobileToDesktop,
        payloadKind: .text,
        expectedCounter: 0
      )
    )
    let authObj = try JSONValue.decode(from: serverAuthPlain)
    XCTAssertEqual(authObj["type"]?.stringValue, "e2ee_auth")
    XCTAssertEqual(authObj["deviceToken"]?.stringValue, "tok_live_999")
    XCTAssertEqual(
      authObj["transcriptHashB64"]?.stringValue,
      serverSchedule.transcriptHash.base64EncodedString()
    )

    // Server sends counter-0 sealed e2ee_authenticated reply; client verifies it.
    let replyObj: JSONValue = [
      "type": "e2ee_authenticated",
      "v": 2,
      "transcriptHashB64": .string(serverSchedule.transcriptHash.base64EncodedString())
    ]
    let replyFrame = E2EEv2ClientSession.sealFrame(
      payload: try replyObj.encodeToData(),
      key: serverSchedule.desktopToMobileKey,
      sessionId: serverSchedule.sessionId,
      direction: .desktopToMobile,
      payloadKind: .text,
      counter: 0
    )
    let openedReply = try client.openText(replyFrame.base64EncodedString())
    XCTAssertTrue(client.isAuthenticatedReply(openedReply))

    // Exchange subsequent RPC frame at counter=1 in both directions.
    let rpcFrameB64 = try client.sealText("{\"id\":\"req-1\",\"method\":\"bots.list\"}")
    let serverRpcPlain = try XCTUnwrap(
      E2EEv2ClientSession.openFrame(
        frame: try XCTUnwrap(Data(base64Encoded: rpcFrameB64)),
        key: serverSchedule.mobileToDesktopKey,
        sessionId: serverSchedule.sessionId,
        direction: .mobileToDesktop,
        payloadKind: .text,
        expectedCounter: 1
      )
    )
    XCTAssertEqual(
      String(decoding: serverRpcPlain, as: UTF8.self),
      "{\"id\":\"req-1\",\"method\":\"bots.list\"}"
    )

    let serverResp = E2EEv2ClientSession.sealFrame(
      payload: Data("{\"id\":\"req-1\",\"ok\":true,\"result\":{\"bots\":[]}}".utf8),
      key: serverSchedule.desktopToMobileKey,
      sessionId: serverSchedule.sessionId,
      direction: .desktopToMobile,
      payloadKind: .text,
      counter: 1
    )
    XCTAssertEqual(
      try client.openText(serverResp.base64EncodedString()),
      "{\"id\":\"req-1\",\"ok\":true,\"result\":{\"bots\":[]}}"
    )
  }

  func testEverySessionDrawsItsOwnNonce() throws {
    let hostKey = NaClSecretBox.generateKeyPair().publicKey.base64EncodedString()
    let nonces = try (0..<32).map { _ in
      try E2EEv2ClientSession(desktopPublicKeyB64: hostKey).hello.clientNonceB64
    }
    XCTAssertEqual(Set(nonces).count, nonces.count)
    XCTAssertTrue(nonces.allSatisfy { Data(base64Encoded: $0)?.count == 32 })
  }

  func testHandshakeRejectsMismatchedPinnedHostKey() throws {
    let pinnedKeys = NaClSecretBox.generateKeyPair()
    let imposterKeys = NaClSecretBox.generateKeyPair()
    var client = try E2EEv2ClientSession(
      desktopPublicKeyB64: pinnedKeys.publicKey.base64EncodedString()
    )
    let badReady = E2EEv2Ready(
      type: "e2ee_ready",
      v: 2,
      desktopPublicKeyB64: imposterKeys.publicKey.base64EncodedString(),
      clientNonceB64: client.hello.clientNonceB64,
      desktopNonceB64: Data(repeating: 7, count: 32).base64EncodedString(),
      selection: E2EEv2Selection(framing: 2, payloadKinds: ["text", "binary"]),
      context: client.hello.context
    )
    XCTAssertThrowsError(try client.acceptReady(badReady)) { error in
      XCTAssertEqual(error as? E2EEv2Error, .pinnedKeyMismatch)
    }
  }

  func testCanonicalFingerprintMatchesNodeAndEscapesStrings() {
    let fp1 = CanonicalFingerprint.payloadFingerprint(
      method: "agentSession.send",
      sessionId: "sess-1",
      fields: [
        "body": .object([
          "role": .string("user"),
          "kind": .string("message"),
          "blocks": .array([.object(["text": .string("hello"), "type": .string("text")])])
        ])
      ]
    )
    let fp2 = CanonicalFingerprint.payloadFingerprint(
      method: "agentSession.send",
      sessionId: "sess-1",
      fields: [
        "body": .object([
          "blocks": .array([.object(["type": .string("text"), "text": .string("hello")])]),
          "kind": .string("message"),
          "role": .string("user")
        ])
      ]
    )
    XCTAssertEqual(fp1, "99a1f2903094fecf2f71b84c9b505d6088775ab0918a8c993dfad7432aae8af6")
    XCTAssertEqual(fp1, fp2)

    let escaped = CanonicalFingerprint.canonicalJSON(.string("a\nb\tc\"d\\e\u{0001}"))
    XCTAssertEqual(escaped, "\"a\\nb\\tc\\\"d\\\\e\\u0001\"")
  }
}

private extension Data {
  var hexString: String {
    map { String(format: "%02x", $0) }.joined()
  }

  init?(hex: String) {
    guard hex.count.isMultiple(of: 2) else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)
      guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
      bytes.append(byte)
      index = next
    }
    self.init(bytes)
  }
}
