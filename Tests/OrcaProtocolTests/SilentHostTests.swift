import CryptoKit
import Darwin
import Foundation
import OrcaProtocol
import XCTest
import os

/// A paired host on 127.0.0.1 that can stop answering partway through a connection. The forwarded
/// port of an SSH session that died during sleep behaves like `.upgrade`: it accepts, then nothing.
final class LoopbackHost: Sendable {
  /// The first message this host receives and never answers.
  enum Silence: Sendable {
    case upgrade
    case hello
    case never
  }

  /// A call that reaches the host and stays open.
  static let unanswered = "test.unanswered"

  private struct State {
    var sockets: [Int32] = []
    var holding = false
  }

  let offer: OrcaPairingOffer
  private let silence: Silence
  private let publicKey: Data
  private let secretKey: Data
  private let listener: Int32
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(silentAt silence: Silence = .never) throws {
    let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard socket >= 0 else { throw POSIXError(.EMFILE) }
    var address = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    address.sin_len = UInt8(length)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let listening = withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
        Darwin.bind(socket, raw, length) == 0 && Darwin.listen(socket, 8) == 0
          && Darwin.getsockname(socket, raw, &length) == 0
      }
    }
    guard listening else {
      Darwin.close(socket)
      throw POSIXError(.EADDRNOTAVAIL)
    }
    let keys = NaClSecretBox.generateKeyPair()
    self.silence = silence
    publicKey = keys.publicKey
    secretKey = keys.secretKey
    listener = socket
    offer = OrcaPairingOffer(
      endpoint: "ws://127.0.0.1:\(UInt16(bigEndian: address.sin_port))", deviceToken: "fixture",
      publicKeyB64: keys.publicKey.base64EncodedString())
    DispatchQueue(label: "ai.forcas.test.loopback-host").async { [weak self] in
      while let client = self?.acceptClient() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in self?.serve(client) }
      }
    }
  }

  /// A client now waits for an answer that never comes.
  var isHolding: Bool { state.withLock { $0.holding } }

  /// Close every connection and keep listening, as a restarted server would.
  func hangUp() {
    let sockets = state.withLock { state in
      defer { state.sockets = [] }
      return state.sockets
    }
    for socket in sockets {
      Darwin.shutdown(socket, SHUT_RDWR)
      Darwin.close(socket)
    }
  }

  func stop() {
    Darwin.shutdown(listener, SHUT_RDWR)
    Darwin.close(listener)
    hangUp()
  }

  private func acceptClient() -> Int32? {
    let socket = Darwin.accept(listener, nil, nil)
    guard socket >= 0 else { return nil }
    var on: Int32 = 1
    setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    state.withLock { $0.sockets.append(socket) }
    return socket
  }

  /// True at the chosen silence. The connection then stays open with nobody behind it.
  private func holds(_ point: Silence) -> Bool {
    guard silence == point else { return false }
    state.withLock { $0.holding = true }
    return true
  }

  private func serve(_ socket: Int32) {
    var wire = HostWire(socket)
    guard let request = wire.request(), !holds(.upgrade) else { return }
    wire.acceptUpgrade(request)
    guard let hello = wire.message(), !holds(.hello), let keys = try? agree(on: hello, over: wire) else {
      return
    }
    var received: UInt64 = 0
    var sent: UInt64 = 0
    while let sealed = wire.message(), let frame = Data(base64Encoded: sealed),
      let plain = E2EEv2ClientSession.openFrame(
        frame: frame, key: keys.mobileToDesktopKey, sessionId: keys.sessionId,
        direction: .mobileToDesktop, payloadKind: .text, expectedCounter: received),
      let message = try? JSONValue.decode(from: plain)
    {
      received += 1
      guard let reply = try? answer(to: message, in: keys)?.encodeToData() else { continue }
      let box = E2EEv2ClientSession.sealFrame(
        payload: reply, key: keys.desktopToMobileKey, sessionId: keys.sessionId,
        direction: .desktopToMobile, payloadKind: .text, counter: sent)
      sent += 1
      wire.send(box.base64EncodedString())
    }
  }

  private func agree(on text: String, over wire: HostWire) throws -> E2EEv2KeySchedule {
    let hello = try JSONDecoder().decode(E2EEv2Hello.self, from: Data(text.utf8))
    guard let clientKey = Data(base64Encoded: hello.clientPublicKeyB64),
      let clientNonce = Data(base64Encoded: hello.clientNonceB64)
    else { throw E2EEv2Error.invalidKeyLength }
    let nonce = Data(repeating: 7, count: 32)
    let ready = E2EEv2Ready(
      type: "e2ee_ready", v: 2, desktopPublicKeyB64: offer.publicKeyB64,
      clientNonceB64: hello.clientNonceB64, desktopNonceB64: nonce.base64EncodedString(),
      selection: E2EEv2Selection(framing: 2, payloadKinds: ["text", "binary"]), context: hello.context)
    let keys = E2EEv2ClientSession.deriveKeySchedule(
      sharedSecret: try NaClSecretBox.deriveBoxSharedKey(ourSecretKey: secretKey, peerPublicKey: clientKey),
      transcript: E2EEv2ClientSession.encodeTranscript(
        hello: hello, ready: ready, clientPublicKey: clientKey, desktopPublicKey: publicKey,
        clientNonce: clientNonce, desktopNonce: nonce),
      clientNonce: clientNonce, desktopNonce: nonce)
    wire.send(String(decoding: try JSONEncoder().encode(ready), as: UTF8.self))
    return keys
  }

  private func answer(to message: JSONValue, in keys: E2EEv2KeySchedule) -> JSONValue? {
    if message["type"]?.stringValue == "e2ee_auth" {
      return [
        "type": "e2ee_authenticated", "v": 2,
        "transcriptHashB64": .string(keys.transcriptHash.base64EncodedString())
      ]
    }
    guard let method = message["method"]?.stringValue, method != Self.unanswered else { return nil }
    return ["id": message["id"] ?? .null, "ok": true, "result": ["method": .string(method)]]
  }
}

/// Blocking reads and writes on one accepted socket, with as much of RFC 6455 as one client needs.
private struct HostWire {
  private let socket: Int32
  private var buffer = Data()

  init(_ socket: Int32) { self.socket = socket }

  mutating func request() -> String? {
    let end = Data("\r\n\r\n".utf8)
    while true {
      if let range = buffer.range(of: end) {
        return take(range.upperBound).map { String(decoding: $0, as: UTF8.self) }
      }
      guard fill() else { return nil }
    }
  }

  func acceptUpgrade(_ request: String) {
    let name = "sec-websocket-key:"
    let header = request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix(name) } ?? ""
    let key = header.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
    let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
    let answer = [
      "HTTP/1.1 101 Switching Protocols", "Upgrade: websocket", "Connection: Upgrade",
      "Sec-WebSocket-Accept: " + Data(digest).base64EncodedString(), "", ""
    ]
    write(Array(answer.joined(separator: "\r\n").utf8))
  }

  /// The next text message, or nil once the client is gone.
  mutating func message() -> String? {
    while let head = take(2) {
      var length = Int(head[1] & 0x7F)
      if length > 125 {
        guard let extended = take(length == 126 ? 2 : 8) else { return nil }
        length = extended.reduce(0) { $0 << 8 | Int($1) }
      }
      guard let mask = take(4), let body = take(length) else { return nil }
      guard head[0] & 0x0F == 1 else { continue }
      return String(decoding: body.enumerated().map { $0.element ^ mask[$0.offset % 4] }, as: UTF8.self)
    }
    return nil
  }

  func send(_ text: String) {
    let body = Array(text.utf8)
    let length: [UInt8] =
      body.count < 126 ? [UInt8(body.count)] : [126, UInt8(body.count >> 8), UInt8(body.count & 0xFF)]
    write([0x81] + length + body)
  }

  private func write(_ bytes: [UInt8]) {
    _ = bytes.withUnsafeBytes { Darwin.write(socket, $0.baseAddress, $0.count) }
  }

  private mutating func take(_ count: Int) -> [UInt8]? {
    while buffer.count < count {
      guard fill() else { return nil }
    }
    let bytes = [UInt8](buffer.prefix(count))
    buffer = Data(buffer.dropFirst(count))
    return bytes
  }

  private mutating func fill() -> Bool {
    var chunk = [UInt8](repeating: 0, count: 4096)
    let count = Darwin.read(socket, &chunk, chunk.count)
    guard count > 0 else { return false }
    buffer.append(contentsOf: chunk[0..<count])
    return true
  }
}

/// A call that is watched, never awaited, because a lost one does not return.
final class WatchedAttempt: Sendable {
  private let result = OSAllocatedUnfairLock<Result<Void, any Error>?>(initialState: nil)
  private let task: Task<Void, Never>

  init(_ call: @escaping @Sendable () async throws -> Void) {
    task = Task { [result] in
      do {
        try await call()
        result.withLock { $0 = .success(()) }
      } catch {
        result.withLock { $0 = .failure(error) }
      }
    }
  }

  convenience init(_ client: WebSocketRpcClient) { self.init { try await client.connect() } }

  func cancel() { task.cancel() }

  /// Nil while the attempt is still running. URLSession's own request timeout ends some lost attempts
  /// after 10 seconds, so a longer wait would hide them.
  func outcome(within limit: Duration = .seconds(3)) async throws -> Result<Void, any Error>? {
    let end = ContinuousClock.now + limit
    while ContinuousClock.now < end {
      if let result = result.withLock({ $0 }) { return result }
      try await Task.sleep(for: .milliseconds(10))
    }
    return nil
  }
}

/// An attempt that is given up must return to its caller, because only the caller can try again. These
/// tests use nothing newer than 501e8cd and pass there too: on a Mac that stays awake, URLSession resumes
/// the calls of a cancelled socket. `MuteSocketTests` cover the sleep that lost them.
final class SilentHostTests: XCTestCase {
  func testCancellingEndsAnAttemptWhoseUpgradeIsNeverAnswered() async throws {
    try await expectEnd(at: .upgrade) { attempt, _ in attempt.cancel() }
  }

  func testDisconnectingEndsAnAttemptWhoseUpgradeIsNeverAnswered() async throws {
    try await expectEnd(at: .upgrade) { _, client in await client.disconnect(failureReason: nil) }
  }

  func testCancellingEndsAnAttemptWhoseHelloIsNeverAnswered() async throws {
    try await expectEnd(at: .hello) { attempt, _ in attempt.cancel() }
  }

  func testDisconnectingEndsAnAttemptWhoseHelloIsNeverAnswered() async throws {
    try await expectEnd(at: .hello) { _, client in await client.disconnect(failureReason: nil) }
  }

  private func expectEnd(
    at silence: LoopbackHost.Silence, after giveUp: (WatchedAttempt, WebSocketRpcClient) async -> Void
  ) async throws {
    let host = try LoopbackHost(silentAt: silence)
    defer { host.stop() }
    let client = WebSocketRpcClient(offer: host.offer)
    let attempt = WatchedAttempt(client)
    let end = ContinuousClock.now + .seconds(3)
    while !host.isHolding, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(host.isHolding, "The client never reached the host")
    // The host has read the request. Let the client settle into waiting for its answer.
    try await Task.sleep(for: .milliseconds(100))
    await giveUp(attempt, client)
    switch try await attempt.outcome() {
    case .failure: break
    case .success: XCTFail("A silent host cannot complete a handshake")
    case nil: XCTFail("The attempt outlived its socket")
    }
  }

  func testAnAnsweringHostServesCallsAndItsLossEndsThem() async throws {
    let host = try LoopbackHost()
    defer { host.stop() }
    let client = WebSocketRpcClient(offer: host.offer)
    let failed = OSAllocatedUnfairLock(initialState: false)
    await client.setStateHandler { state in
      if case .failed = state { failed.withLock { $0 = true } }
    }
    try await client.connect()
    let answer = try await client.call(method: "status.get")
    XCTAssertEqual(answer["method"]?.stringValue, "status.get")
    let open = Task { try await client.call(method: LoopbackHost.unanswered) }
    try await Task.sleep(for: .milliseconds(100))
    host.hangUp()
    do {
      _ = try await open.value
      XCTFail("A call outlived its socket")
    } catch OrcaRpcError.closed {}
    guard case .failed = await client.state else { return XCTFail("The loss was not reported") }
    XCTAssertTrue(failed.withLock { $0 })
    try await client.connect()
    let again = try await client.call(method: "bots.list")
    XCTAssertEqual(again["method"]?.stringValue, "bots.list")
    await client.disconnect(failureReason: nil)
  }
}
