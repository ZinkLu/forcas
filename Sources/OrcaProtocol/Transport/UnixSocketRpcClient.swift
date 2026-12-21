import Darwin
import Foundation

/// NDJSON Unix domain socket client for local Orca runtime discovery and unary RPCs
/// (zero side effects, no LAN exposure required).
public final class UnixSocketRpcClient: OrcaUnaryRpcTransport {
  public let socketPath: String
  public let authToken: String
  private let queue = DispatchQueue(
    label: "ai.forcas.unix-rpc",
    qos: .userInitiated,
    attributes: .concurrent
  )

  public init(socketPath: String, authToken: String) {
    self.socketPath = socketPath
    self.authToken = authToken
  }

  public func call(
    method: String,
    params: [String: JSONValue]? = nil,
    timeoutSeconds: TimeInterval = 12
  ) async throws -> JSONValue {
    try Task.checkCancellation()
    let interval = ForcasSignposts.beginRPC(method: method)
    defer { ForcasSignposts.end(interval) }
    let requestId = UUID().uuidString
    var payload: [String: JSONValue] = [
      "id": .string(requestId),
      "authToken": .string(authToken),
      "method": .string(method)
    ]
    if let params {
      payload["params"] = .object(params)
    }
    let requestData = try JSONValue.object(payload).encodeToData()

    let cancelled = DispatchSemaphore(value: 0)
    let seconds = timeoutSeconds.isFinite ? min(300, max(timeoutSeconds, 0.1)) : 12
    let deadline = DispatchTime.now() + seconds
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.async {
          do {
            let result = try self.performSyncRequest(
              requestData: requestData, expectedId: requestId, deadline: deadline, cancelled: cancelled
            )
            continuation.resume(returning: result)
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    } onCancel: {
      // Only the worker owns the descriptor. Closing it from another thread could
      // accidentally interrupt a different request after the OS reuses its number.
      cancelled.signal()
    }
  }

  private func performSyncRequest(
    requestData: Data,
    expectedId: String,
    deadline: DispatchTime,
    cancelled: DispatchSemaphore
  ) throws -> JSONValue {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
      throw OrcaRpcError.socketCreationFailed(errno)
    }
    defer { Darwin.close(fd) }

    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    guard Darwin.fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw OrcaRpcError.socketCreationFailed(errno) }
    func remaining() throws -> Int32 {
      if cancelled.wait(timeout: .now()) == .success { throw CancellationError() }
      let now = DispatchTime.now().uptimeNanoseconds
      guard deadline.uptimeNanoseconds > now else { throw OrcaRpcError.timeout }
      return Int32(max(1, min(50, (deadline.uptimeNanoseconds - now) / 1_000_000)))
    }
    func waitForSocket(_ event: Int32) throws {
      var item = pollfd(fd: fd, events: Int16(event), revents: 0)
      while true {
        let result = Darwin.poll(&item, 1, try remaining())
        if result > 0 { return }
        if result < 0 && errno != EINTR { throw OrcaRpcError.readFailed(errno) }
      }
    }

    _ = try remaining()
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard !pathBytes.isEmpty, pathBytes.count < maxLen, !pathBytes.contains(0) else {
      throw OrcaRpcError.invalidSocketPath
    }
    withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
      ptr.withMemoryRebound(to: UInt8.self, capacity: maxLen) { dest in
        for i in 0..<pathBytes.count {
          dest[i] = pathBytes[i]
        }
        dest[pathBytes.count] = 0
      }
    }

    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let connectResult = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        Darwin.connect(fd, sockPtr, addrLen)
      }
    }
    if connectResult != 0 {
      guard errno == EINPROGRESS || errno == EINTR || errno == EALREADY else {
        throw OrcaRpcError.connectFailed(errno)
      }
      try waitForSocket(POLLOUT)
      var error: Int32 = 0
      var length = socklen_t(MemoryLayout<Int32>.size)
      guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &length) == 0 else {
        throw OrcaRpcError.connectFailed(errno)
      }
      guard error == 0 else { throw OrcaRpcError.connectFailed(error) }
    }

    var framed = requestData
    framed.append(0x0a)
    try framed.withUnsafeBytes { rawBuf in
      guard let base = rawBuf.baseAddress else { return }
      var written = 0
      while written < framed.count {
        try waitForSocket(POLLOUT)
        let writtenCount = Darwin.write(fd, base.advanced(by: written), framed.count - written)
        if writtenCount < 0 {
          if errno == EINTR || errno == EAGAIN { continue }
          throw OrcaRpcError.writeFailed(errno)
        }
        guard writtenCount > 0 else { throw OrcaRpcError.closed }
        written += writtenCount
      }
    }

    // Read NDJSON lines, skipping keepalives until the matching response arrives.
    var buffer = Data()
    var searchFrom = 0
    var chunk = [UInt8](repeating: 0, count: 16_384)
    while true {
      _ = try remaining()
      if let newlineIndex = buffer[searchFrom...].firstIndex(of: 0x0a) {
        let line = buffer.subdata(in: buffer.startIndex..<newlineIndex)
        buffer.removeSubrange(...newlineIndex)
        searchFrom = buffer.startIndex
        guard !line.isEmpty, let decoded = try? JSONValue.decode(from: line) else { continue }
        if decoded["_keepalive"]?.boolValue == true { continue }
        guard decoded["id"]?.stringValue == expectedId else { continue }
        if decoded["ok"]?.boolValue == true {
          return decoded["result"] ?? .null
        }
        if let err = decoded["error"] {
          let code = err["code"]?.stringValue ?? "unknown"
          let message = err["message"]?.stringValue ?? "RPC error"
          throw OrcaRpcError.rpcError(code: code, message: message, refusal: OrcaRefusal(error: err))
        }
        throw OrcaRpcError.invalidResponse
      }

      searchFrom = buffer.endIndex
      try waitForSocket(POLLIN)
      let bytesRead = Darwin.read(fd, &chunk, chunk.count)
      if bytesRead < 0 {
        if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
        throw OrcaRpcError.readFailed(errno)
      }
      if bytesRead == 0 {
        throw OrcaRpcError.closed
      }
      guard buffer.count + bytesRead <= 16 * 1024 * 1024 else { throw OrcaRpcError.invalidResponse }
      buffer.append(contentsOf: chunk[0..<bytesRead])
    }
  }
}
