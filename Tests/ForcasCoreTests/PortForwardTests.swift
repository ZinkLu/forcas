import Darwin
import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// Bind both ends to kernel-assigned loopback ports. Never open a public listener or contact a server.
final class LoopbackEndpoint: Sendable {
  let descriptor: Int32
  let port: UInt16

  init(connectingTo port: UInt16 = 0, listeningOn local: UInt16 = 0) throws {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Self.failure() }
    do {
      var noSignal: Int32 = 1
      guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0
      else { throw Self.failure() }
      var address = sockaddr_in()
      address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      address.sin_family = sa_family_t(AF_INET)
      address.sin_addr.s_addr = inet_addr("127.0.0.1")
      address.sin_port = (port == 0 ? local : port).bigEndian
      var length = socklen_t(MemoryLayout<sockaddr_in>.size)
      try withUnsafeMutablePointer(to: &address) { ptr in
        try ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { ptr in
          if port != 0 {
            guard Darwin.connect(fd, ptr, length) == 0 else { throw Self.failure() }
          } else {
            guard Darwin.bind(fd, ptr, length) == 0, Darwin.listen(fd, 4) == 0,
              getsockname(fd, ptr, &length) == 0
            else { throw Self.failure() }
          }
        }
      }
      self.descriptor = fd
      self.port = UInt16(bigEndian: address.sin_port)
    } catch {
      Darwin.close(fd)
      throw error
    }
  }

  deinit { Darwin.close(descriptor) }

  static func availablePort() throws -> UInt16 { try LoopbackEndpoint().port }

  private enum ReadFailure: Error { case earlyEnd(received: Int, expected: Int) }

  private static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

  private static func wait(_ fd: Int32) throws {
    var state = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    guard Darwin.poll(&state, 1, 3_000) > 0 else { throw POSIXError(.ETIMEDOUT) }
  }

  static func send(_ bytes: Data, to fd: Int32) throws {
    try bytes.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let length = Darwin.send(fd, buffer.baseAddress?.advanced(by: offset), buffer.count - offset, 0)
        guard length > 0 else { throw failure() }
        offset += length
      }
    }
  }

  static func read(_ fd: Int32, count: Int) throws -> Data {
    var data = Data(count: count)
    try data.withUnsafeMutableBytes { buffer in
      var offset = 0
      while offset < count {
        try wait(fd)
        let length = Darwin.recv(fd, buffer.baseAddress?.advanced(by: offset), count - offset, 0)
        if length == 0 { throw ReadFailure.earlyEnd(received: offset, expected: count) }
        guard length > 0 else { throw failure() }
        offset += length
      }
    }
    return data
  }

  func exchange(via port: UInt16, request: Data, response: Data, rounds: Int = 1) throws -> (Data, Data) {
    let client = try LoopbackEndpoint(connectingTo: port)
    return try withExtendedLifetime(client) {
      try Self.send(request, to: client.descriptor)
      try Self.wait(descriptor)
      let child = Darwin.accept(descriptor, nil, nil)
      guard child >= 0 else { throw Self.failure() }
      defer { Darwin.close(child) }
      var received = Data()
      var returned = Data()
      for round in 0..<rounds {
        if round > 0 { try Self.send(request, to: client.descriptor) }
        if round == rounds - 1 { Darwin.shutdown(client.descriptor, SHUT_WR) }
        received.append(try Self.read(child, count: request.count))
        try Self.send(response, to: child)
        if round == rounds - 1 { Darwin.shutdown(child, SHUT_WR) }
        returned.append(try Self.read(client.descriptor, count: response.count))
      }
      return (received, returned)
    }
  }
}

final class PortForwardTests: XCTestCase {
  func testInputRejectsInvalidAndOutOfRangePorts() throws {
    XCTAssertEqual(PortMapping.port(" :65535\n"), 65535)
    XCTAssertEqual(PortMapping.port("1"), 1)
    for invalid in ["", ":", ":0", "0", "65536", "::12", "-1", "0xFF", "9x", "１", "8 0", "127.0.0.1:3000"] {
      XCTAssertNil(PortMapping.port(invalid))
    }
  }

  @MainActor
  func testOwnedLoopbackForwardsBytesInBothDirectionsAcrossHalfClose() async throws {
    let server = try LoopbackEndpoint()
    let local = try LoopbackEndpoint.availablePort()
    let store = ForcasStore()
    let directory = WorkspaceDirectory(primary: store)
    let center = PortForwardCenter(store.ports)
    defer { center.stop() }
    let host = CompanionHost(id: "here", source: "primary", title: "Local", connected: true, local: true)
    await center.add(host: host, local: local, remote: server.port, directory: directory)
    XCTAssertNil(center.issue)
    let mapping = try XCTUnwrap(center.active.first)
    XCTAssertTrue(mapping.managed)
    XCTAssertEqual(mapping.target, "Local:\(server.port)")
    XCTAssertEqual(mapping.url?.absoluteString, "http://127.0.0.1:\(local)/")
    let payload = Data((0...255).map(UInt8.init))
    let reply = Data("↵\u{0}response".utf8)
    // Exercise independent half-closes. A completed outbound FIN can race the
    // final inbound write, particularly when both peers respond immediately.
    for _ in 0..<12 {
      let result = try await Task.detached {
        try server.exchange(via: local, request: payload, response: reply)
      }.value
      XCTAssertEqual(result.0, payload)
      XCTAssertEqual(result.1, reply)
    }
    await center.add(host: host, local: local, remote: server.port, directory: directory)
    XCTAssertEqual(center.issue, PortIssue.inUse.localizedDescription)
    XCTAssertEqual(center.active, [mapping])
    await center.toggle(mapping, host: host, directory: directory)
    XCTAssertTrue(center.active.isEmpty)
    await center.close(mapping.id)
    XCTAssertTrue(center.active.isEmpty)
  }

  @MainActor
  func testRejectsBusyAndCircularLocalForwardAndUnknownSource() async throws {
    let server = try LoopbackEndpoint()
    let other = try LoopbackEndpoint()
    let store = ForcasStore()
    let directory = WorkspaceDirectory(primary: store)
    let center = PortForwardCenter(store.ports)
    defer { center.stop() }
    let host = CompanionHost(id: "here", source: "primary", title: "Local", connected: true, local: true)
    await center.add(host: host, local: server.port, remote: server.port, directory: directory)
    XCTAssertEqual(center.issue, PortIssue.invalidPort.localizedDescription)
    await center.add(host: host, local: server.port, remote: other.port, directory: directory)
    XCTAssertEqual(center.issue, PortIssue.inUse.localizedDescription)
    await center.add(
      host: .init(id: "gone", source: "gone", title: "Unavailable", connected: false),
      local: other.port, remote: server.port, directory: directory)
    XCTAssertEqual(center.issue, PortIssue.unavailable.localizedDescription)
    XCTAssertTrue(center.active.isEmpty)
    XCTAssertFalse(center.starting)
  }
}

actor EchoPortRuntime: PortTunnelTransport {
  private let receive: @Sendable (Data) -> Void
  private let approved: Bool
  private let gate: AsyncStream<Void>?
  private let generation: UInt32 = 72
  private(set) var frames: [PortForwardFrame] = []
  private(set) var disconnected = false

  init(approved: Bool = true, gate: AsyncStream<Void>? = nil, receive: @escaping @Sendable (Data) -> Void) {
    self.gate = gate
    self.approved = approved
    self.receive = receive
  }
  func setStateHandler(_ handler: @escaping @Sendable (OrcaRpcTransportState) -> Void) {}
  func connect() async throws {}
  func disconnect(failureReason: String?) async { disconnected = true }
  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) async throws
    -> JSONValue
  {
    throw OrcaRpcError.invalidResponse
  }
  func cancelLocalStream(requestId: String) async {}

  func subscribe(
    method: String, params: [String: JSONValue]?,
    onFrame: @escaping @Sendable (OrcaRpcStreamFrame) -> Void
  ) async throws -> String {
    guard method == "network.portForward", params == [:] else { throw OrcaRpcError.invalidResponse }
    if let gate {
      for await _ in gate { break }
      try Task.checkCancellation()
    }
    onFrame(
      OrcaRpcStreamFrame(
        id: "ports", ok: approved,
        result: [
          "type": "ready", "tunnelGeneration": .int(Int64(generation))
        ]))
    return "ports"
  }

  func sendAuxiliaryBinary(_ data: Data) async throws {
    let frame = try PortForwardFrame(decoding: data)
    guard frame.generation == generation else { throw OrcaRpcError.invalidResponse }
    frames.append(frame)
    switch frame.opcode {
    case .open:
      receive(try PortForwardFrame(.opened, generation: generation, stream: frame.stream).encoded)
      receive(
        try PortForwardFrame.window(
          generation: generation, stream: frame.stream, count: PortForwardFrame.initialWindow
        ).encoded)
    case .data:
      receive(data)
      receive(
        try PortForwardFrame.window(generation: generation, stream: frame.stream, count: frame.payload.count)
          .encoded)
    case .halfClose: receive(data)
    case .window, .close, .pong: break
    default: throw OrcaRpcError.invalidResponse
    }
  }
  func invalidate() throws {
    receive(try PortForwardFrame(.ping, generation: generation + 1, stream: 0).encoded)
  }
}

extension PortForwardTests {
  @MainActor
  func testPairedLoopbackEchoConsumesAndReplenishesCreditThenRejectsStaleGeneration() async throws {
    let (host, factory) = AsyncStream<EchoPortRuntime>.makeStream()
    let (events, pipe) = AsyncStream<Bool>.makeStream()
    let paired = PairedPortTunnel(
      onFailure: {
        pipe.yield(true)
        pipe.finish()
      },
      transport: { receive in
        let runtime = EchoPortRuntime(receive: receive)
        factory.yield(runtime)
        factory.finish()
        return runtime
      })
    var hosts = host.makeAsyncIterator()
    let created = await hosts.next()
    let runtime = try XCTUnwrap(created)
    try await paired.start()
    let local = try LoopbackEndpoint.availablePort()
    let tunnel = LoopbackTunnel(local: local, remote: 8123, paired: paired)
    do {
      try await tunnel.start()
      let data = Data(repeating: 0x61, count: 41_112)
      let result = try await Task.detached {
        let client = try LoopbackEndpoint(connectingTo: local)
        return try withExtendedLifetime(client) {
          for _ in 0..<9 {
            try LoopbackEndpoint.send(data, to: client.descriptor)
            let received = try LoopbackEndpoint.read(client.descriptor, count: data.count)
            guard received == data else { return false }
          }
          Darwin.shutdown(client.descriptor, SHUT_WR)
          return true
        }
      }.value
      XCTAssertTrue(result)
      for _ in 0..<200 {
        if await runtime.frames.contains(where: { $0.opcode == .halfClose }) { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      let frames = await runtime.frames
      XCTAssertEqual(frames.first, try .open(generation: 72, stream: 1, port: 8123))
      XCTAssertTrue(frames.contains(where: { $0.opcode == .halfClose }))
      XCTAssertEqual(
        frames.dropFirst().first,
        try .window(
          generation: 72, stream: 1, count: PortForwardFrame.initialWindow))
      XCTAssertEqual(frames.reduce(0) { $0 + $1.credit }, PortForwardFrame.initialWindow + data.count * 9)
      XCTAssertGreaterThan(data.count * 9, PortForwardFrame.initialWindow)
      try await runtime.invalidate()
      let timeout = Task {
        try? await Task.sleep(for: .seconds(2))
        pipe.finish()
      }
      var iterator = events.makeAsyncIterator()
      let closed = await iterator.next()
      timeout.cancel()
      XCTAssertEqual(closed, true)
      let disconnected = await runtime.disconnected
      XCTAssertTrue(disconnected)
    } catch {
      await tunnel.stop()
      throw error
    }
    await tunnel.stop()
  }

  @MainActor
  func testRejectedPairedForwardReleasesTransportWithoutListener() async throws {
    let (host, factory) = AsyncStream<EchoPortRuntime>.makeStream()
    let paired = PairedPortTunnel(
      onFailure: { XCTFail("Rejected before activation") },
      transport: { receive in
        let runtime = EchoPortRuntime(approved: false, receive: receive)
        factory.yield(runtime)
        factory.finish()
        return runtime
      })
    do {
      try await paired.start()
      XCTFail("Unsupported server must not open a listener")
    } catch {
      XCTAssertEqual(error.localizedDescription, PortIssue.unavailable.localizedDescription)
    }
    var hosts = host.makeAsyncIterator()
    let created = await hosts.next()
    let runtime = try XCTUnwrap(created)
    let disconnected = await runtime.disconnected
    XCTAssertTrue(disconnected)
    await paired.stop()
  }
}
