import Darwin
import Foundation
import OrcaProtocol
import XCTest
import os

final class UnixSocketRpcClientTests: XCTestCase {
  private final class LocalUnixMockServer: Sendable {
    let socketPath: String
    private let listenFD: Int32
    private let queue = DispatchQueue(label: "ai.forcas.test.unix-server")
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let directory: URL

    /// - Parameter reading: Without it, clients connect and nobody takes what they write.
    init(reading: Bool = true, handler: @escaping @Sendable (JSONValue, Int32) -> Void) throws {
      let shortId = String(UUID().uuidString.prefix(8)).lowercased()
      self.directory = URL(fileURLWithPath: "/private/tmp/ForcasUnix.\(shortId)", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
      self.socketPath = directory.appendingPathComponent("rpc.sock").path

      let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      guard fd >= 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
      self.listenFD = fd

      var addr = sockaddr_un()
      addr.sun_family = sa_family_t(AF_UNIX)
      let bytes = Array(socketPath.utf8)
      withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
        ptr.withMemoryRebound(to: UInt8.self, capacity: bytes.count + 1) { dest in
          for i in 0..<bytes.count {
            dest[i] = bytes[i]
          }
          dest[bytes.count] = 0
        }
      }

      let bindRes = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      guard bindRes == 0 else {
        let err = errno
        Darwin.close(fd)
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
      }
      guard Darwin.listen(fd, 8) == 0 else {
        let err = errno
        Darwin.close(fd)
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
      }

      guard reading else { return }
      queue.async { [weak self] in
        while let self, !self.stopped.withLock({ $0 }) {
          let clientFD = Darwin.accept(self.listenFD, nil, nil)
          if clientFD < 0 { break }
          DispatchQueue.global(qos: .userInitiated).async {
            defer { Darwin.close(clientFD) }
            var noPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, socklen_t(MemoryLayout<Int32>.size))
            var buf = Data()
            var chunk = [UInt8](repeating: 0, count: 4096)
            while true {
              if let nl = buf.firstIndex(of: 0x0a) {
                let line = buf.subdata(in: 0..<nl)
                if let req = try? JSONValue.decode(from: line) {
                  handler(req, clientFD)
                }
                break
              }
              let n = Darwin.read(clientFD, &chunk, chunk.count)
              if n <= 0 { break }
              buf.append(contentsOf: chunk[0..<n])
            }
          }
        }
      }
    }

    func stop() {
      stopped.withLock { $0 = true }
      Darwin.shutdown(listenFD, SHUT_RDWR)
      Darwin.close(listenFD)
      try? FileManager.default.removeItem(at: directory)
    }

    static func writeLine(_ json: JSONValue, to fd: Int32) {
      guard var data = try? json.encodeToData() else { return }
      data.append(0x0a)
      data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        _ = Darwin.write(fd, base, data.count)
      }
    }
  }

  func testUnaryCallSkipsKeepalivesAndReturnsResult() async throws {
    let server = try LocalUnixMockServer { req, fd in
      let id = req["id"]?.stringValue ?? ""
      let token = req["authToken"]?.stringValue ?? ""
      let method = req["method"]?.stringValue ?? ""
      let probe = req["params"]?["probe"]?.boolValue ?? false

      LocalUnixMockServer.writeLine(["_keepalive": true], to: fd)
      LocalUnixMockServer.writeLine(["id": "unrelated-id", "ok": true, "result": "ignore"], to: fd)
      LocalUnixMockServer.writeLine(
        [
          "id": .string(id),
          "ok": true,
          "result": [
            "echoMethod": .string(method),
            "echoToken": .string(token),
            "echoProbe": .bool(probe)
          ]
        ],
        to: fd
      )
    }
    defer { server.stop() }

    let client = UnixSocketRpcClient(socketPath: server.socketPath, authToken: "secret-tok")
    let res = try await client.call(method: "status.get", params: ["probe": true])
    XCTAssertEqual(res["echoMethod"]?.stringValue, "status.get")
    XCTAssertEqual(res["echoToken"]?.stringValue, "secret-tok")
    XCTAssertEqual(res["echoProbe"]?.boolValue, true)
  }

  func testUnaryCallPropagatesStructuredRpcError() async throws {
    let server = try LocalUnixMockServer { req, fd in
      let id = req["id"]?.stringValue ?? ""
      LocalUnixMockServer.writeLine(
        [
          "id": .string(id),
          "ok": false,
          "error": ["code": "not_found", "message": "Bot not found"]
        ],
        to: fd
      )
    }
    defer { server.stop() }

    let client = UnixSocketRpcClient(socketPath: server.socketPath, authToken: "tok")
    do {
      _ = try await client.call(method: "bots.chat.open", params: ["botId": "missing"])
      XCTFail("Expected OrcaRpcError.rpcError")
    } catch let error as OrcaRpcError {
      XCTAssertEqual(error, .rpcError(code: "not_found", message: "Bot not found"))
      XCTAssertNil(error.refusal)
      XCTAssertEqual(error.situation, "not_found")
    }
  }

  func testUnaryCallKeepsTypedAgentSessionRefusal() async throws {
    let server = try LocalUnixMockServer { req, fd in
      let refusal: JSONValue = [
        "code": "agent_session_journal_unreadable", "details": ["reason": "journalCorrupt"]
      ]
      LocalUnixMockServer.writeLine(
        [
          "id": .string(req["id"]?.stringValue ?? ""), "ok": false,
          "error": [
            "code": "runtime_error", "message": "agent_session_journal_unreadable",
            "data": ["refusal": refusal]
          ]
        ],
        to: fd
      )
    }
    defer { server.stop() }

    let client = UnixSocketRpcClient(socketPath: server.socketPath, authToken: "tok")
    do {
      _ = try await client.call(method: "agentSession.history", params: ["sessionId": "sid"])
      XCTFail("Expected OrcaRpcError.rpcError")
    } catch let error as OrcaRpcError {
      let expected = OrcaRefusal(code: "agent_session_journal_unreadable", reason: "journalCorrupt")
      XCTAssertEqual(error.refusal, expected)
      XCTAssertEqual(error.situation, "agent_session_journal_unreadable")
      XCTAssertEqual(error.errorDescription, "[runtime_error] agent_session_journal_unreadable")
    }
  }

  func testRefusalReadsErrorDataTurnOutcomesAndOlderHosts() {
    let error: JSONValue = [
      "code": "runtime_error", "message": "structured_agent_session_unsupported",
      "data": [
        "refusal": [
          "code": "structured_agent_session_unsupported", "details": ["reason": "clientCapabilityMissing"]
        ]
      ]
    ]
    XCTAssertEqual(
      OrcaRefusal(error: error),
      OrcaRefusal(code: "structured_agent_session_unsupported", reason: "clientCapabilityMissing"))
    let outcome: JSONValue = ["code": "agent_session_operation_invalid", "details": ["reason": ""]]
    XCTAssertEqual(OrcaRefusal(outcome), OrcaRefusal(code: "agent_session_operation_invalid"))
    XCTAssertNil(OrcaRefusal(error: ["code": "runtime_error", "message": "boom"]))
    XCTAssertNil(OrcaRefusal(["code": ""]))
    XCTAssertNil(OrcaRefusal(nil))
    let older = OrcaRpcError.rpcError(code: "runtime_error", message: "structured_agent_session_unsupported")
    XCTAssertEqual(older.situation, "structured_agent_session_unsupported")
    XCTAssertNil(older.refusal)
    XCTAssertEqual(OrcaRpcError.rpcError(code: "runtime_error", message: "").situation, "runtime_error")
    XCTAssertNil(OrcaRpcError.timeout.situation)
  }

  func testUnaryCallReportsClosedOnPrematureEOF() async throws {
    let server = try LocalUnixMockServer { _, _ in
      // Close immediately without writing a response.
    }
    defer { server.stop() }

    let client = UnixSocketRpcClient(socketPath: server.socketPath, authToken: "tok")
    do {
      _ = try await client.call(method: "status.get")
      XCTFail("Expected OrcaRpcError.closed")
    } catch let error as OrcaRpcError {
      XCTAssertEqual(error, .closed)
    }
  }

  /// Orca runs a request once its whole line has arrived.
  func testARequestThatIsCutOffWasNeverSent() async throws {
    let server = try LocalUnixMockServer(reading: false) { _, _ in }
    defer { server.stop() }
    let client = UnixSocketRpcClient(socketPath: server.socketPath, authToken: "tok")
    let text = String(repeating: "a", count: 1 << 20)
    do {
      _ = try await client.call(
        method: "agentSession.send", params: ["text": .string(text)], timeoutSeconds: 0.25)
      XCTFail("Nobody read the request")
    } catch let error as OrcaRpcError {
      XCTAssertEqual(error, .notSent)
    }
  }

  func testCancellationStopsOutstandingReadWithoutWaitingForDeadline() async throws {
    let server = try LocalUnixMockServer { _, _ in Thread.sleep(forTimeInterval: 1.2) }
    defer { server.stop() }
    let client = UnixSocketRpcClient(socketPath: server.socketPath, authToken: "test")
    let request = Task { try await client.call(method: "status.get", timeoutSeconds: 2) }
    try await Task.sleep(for: .milliseconds(80))
    let start = ContinuousClock.now
    request.cancel()
    do {
      _ = try await request.value
      XCTFail("A cancelled request must not return a result")
    } catch is CancellationError {
      XCTAssertLessThan(start.duration(to: .now), .milliseconds(400))
    }
  }

  func testKeepalivesAndForeignResponsesDoNotExtendTheDeadline() async throws {
    let server = try LocalUnixMockServer { _, fd in
      for _ in 0..<24 {
        LocalUnixMockServer.writeLine(["_keepalive": true], to: fd)
        LocalUnixMockServer.writeLine(["id": "another", "ok": true, "result": true], to: fd)
        Thread.sleep(forTimeInterval: 0.03)
      }
    }
    defer { server.stop() }
    let client = UnixSocketRpcClient(socketPath: server.socketPath, authToken: "test")
    let start = ContinuousClock.now
    do {
      _ = try await client.call(method: "status.get", timeoutSeconds: 0.2)
      XCTFail("Expected a timeout")
    } catch let error as OrcaRpcError {
      XCTAssertEqual(error, .timeout)
      XCTAssertLessThan(start.duration(to: .now), .milliseconds(600))
    }
  }

  func testUnaryCallTimesOutWhenServerStalls() async throws {
    let server = try LocalUnixMockServer { _, _ in
      Thread.sleep(forTimeInterval: 1.0)
    }
    defer { server.stop() }

    let client = UnixSocketRpcClient(socketPath: server.socketPath, authToken: "tok")
    do {
      _ = try await client.call(method: "status.get", timeoutSeconds: 0.25)
      XCTFail("Expected OrcaRpcError.timeout")
    } catch let error as OrcaRpcError {
      XCTAssertEqual(error, .timeout)
    }
  }

  func testConcurrentCallsAndPersistentConnectionReuse() async throws {
    let shortId = String(UUID().uuidString.prefix(8)).lowercased()
    let dir = URL(fileURLWithPath: "/private/tmp/ForcasUnixReuse.\(shortId)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let socketPath = dir.appendingPathComponent("rpc.sock").path

    let listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    XCTAssertGreaterThanOrEqual(listenFD, 0)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8)
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
      ptr.withMemoryRebound(to: UInt8.self, capacity: pathBytes.count + 1) { dest in
        for i in 0..<pathBytes.count { dest[i] = pathBytes[i] }
        dest[pathBytes.count] = 0
      }
    }
    let bindRes = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    XCTAssertEqual(bindRes, 0)
    XCTAssertEqual(Darwin.listen(listenFD, 16), 0)

    let stopped = OSAllocatedUnfairLock(initialState: false)
    let acceptCount = OSAllocatedUnfairLock(initialState: 0)
    let acceptQueue = DispatchQueue(label: "ai.forcas.test.persistent-unix")
    acceptQueue.async {
      while !stopped.withLock({ $0 }) {
        let clientFD = Darwin.accept(listenFD, nil, nil)
        if clientFD < 0 { break }
        acceptCount.withLock { $0 += 1 }
        DispatchQueue.global(qos: .userInitiated).async {
          defer { Darwin.close(clientFD) }
          var noPipe: Int32 = 1
          setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, socklen_t(MemoryLayout<Int32>.size))
          var buf = Data()
          var chunk = [UInt8](repeating: 0, count: 4096)
          while !stopped.withLock({ $0 }) {
            while let nl = buf.firstIndex(of: 0x0a) {
              let line = buf.subdata(in: 0..<nl)
              buf.removeSubrange(...nl)
              if let req = try? JSONValue.decode(from: line), let id = req["id"]?.stringValue {
                let seq = req["params"]?["seq"] ?? .int(0)
                LocalUnixMockServer.writeLine(
                  ["id": .string(id), "ok": true, "result": ["seq": seq]], to: clientFD)
              }
            }
            let n = Darwin.read(clientFD, &chunk, chunk.count)
            if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
          }
        }
      }
    }
    defer {
      stopped.withLock { $0 = true }
      Darwin.shutdown(listenFD, SHUT_RDWR)
      Darwin.close(listenFD)
    }

    let client = UnixSocketRpcClient(socketPath: socketPath, authToken: "tok")

    // Sequential calls against a persistent server should reuse the warm AF_UNIX connection.
    for i in 1...5 {
      let res = try await client.call(method: "ping", params: ["seq": .int(Int64(i))])
      XCTAssertEqual(res["seq"]?.intValue, i)
    }
    XCTAssertEqual(acceptCount.withLock { $0 }, 1, "Sequential calls should reuse one persistent connection")

    // Concurrent burst must also complete cleanly on the single serial I/O queue.
    try await withThrowingTaskGroup(of: Int?.self) { group in
      for i in 10..<26 {
        group.addTask {
          let res = try await client.call(method: "burst", params: ["seq": .int(Int64(i))])
          return res["seq"]?.intValue
        }
      }
      var seen = Set<Int>()
      for try await value in group {
        if let value { seen.insert(value) }
      }
      XCTAssertEqual(seen, Set(10..<26))
    }
  }

  func testRepeatedCancellationRacesNeverCrash() async throws {
    let server = try LocalUnixMockServer { req, fd in
      if let id = req["id"]?.stringValue {
        // Alternate between fast responses and stalled responses to stress cancel vs readable races.
        let delayUs = req["params"]?["delayUs"]?.intValue ?? 0
        if delayUs > 0 { usleep(UInt32(delayUs)) }
        LocalUnixMockServer.writeLine(["id": .string(id), "ok": true, "result": ["ok": true]], to: fd)
      }
    }
    defer { server.stop() }
    let client = UnixSocketRpcClient(socketPath: server.socketPath, authToken: "tok")

    for i in 0..<40 {
      let delayUs = (i % 4) * 5_000
      let task = Task {
        try await client.call(method: "race", params: ["delayUs": .int(Int64(delayUs))], timeoutSeconds: 2)
      }
      if i.isMultiple(of: 2) {
        try? await Task.sleep(for: .milliseconds(2))
      }
      task.cancel()
      _ = try? await task.value
    }
    // Client remains completely healthy after rapid cancellations.
    let finalRes = try await client.call(method: "after", params: ["delayUs": .int(0)], timeoutSeconds: 2)
    XCTAssertEqual(finalRes["ok"]?.boolValue, true)
  }
}
