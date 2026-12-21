import Darwin
import Foundation

/// Event-driven NDJSON Unix domain socket client for local Orca runtime discovery and unary RPCs.
/// Uses a single serial GCD I/O queue with non-blocking `DispatchSource` read/write/timer events
/// (no blocking `poll()` loops or concurrent thread explosion) and reuses persistent connections
/// when the local server keeps them open.
public final class UnixSocketRpcClient: OrcaUnaryRpcTransport {
  public let socketPath: String
  public let authToken: String
  private let engine: UnixSocketEngine

  public init(socketPath: String, authToken: String) {
    self.socketPath = socketPath
    self.authToken = authToken
    self.engine = UnixSocketEngine(socketPath: socketPath)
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
    var framed = try JSONValue.object(payload).encodeToData()
    framed.append(0x0a)
    let requestData = framed

    let seconds = timeoutSeconds.isFinite ? min(300, max(timeoutSeconds, 0.1)) : 12
    let opID = UUID()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        Task {
          await engine.start(
            id: opID,
            requestData: requestData,
            expectedId: requestId,
            timeoutSeconds: seconds,
            continuation: continuation
          )
        }
      }
    } onCancel: {
      Task {
        await engine.cancel(id: opID)
      }
    }
  }
}

/// Actor-confined non-blocking AF_UNIX I/O engine backed by a single serial `DispatchQueue`.
private actor UnixSocketEngine {
  private struct Operation {
    let id: UUID
    let fd: Int32
    let requestData: Data
    var bytesWritten: Int = 0
    let expectedId: String
    var readBuffer = Data()
    var searchFrom: Int = 0
    var connecting: Bool
    let reused: Bool
    var readSource: (any DispatchSourceRead)?
    var writeSource: (any DispatchSourceWrite)?
    var writeSuspended: Bool = false
    var readSuspended: Bool = false
    var timer: (any DispatchSourceTimer)?
    var continuation: CheckedContinuation<JSONValue, any Error>?
  }

  private let socketPath: String
  private let ioQueue = DispatchQueue(label: "ai.forcas.unix-rpc", qos: .userInitiated)
  private var operations: [UUID: Operation] = [:]
  private var cancelledBeforeStart: Set<UUID> = []
  private var idleFD: Int32?
  private var idleMonitor: (any DispatchSourceRead)?

  init(socketPath: String) {
    self.socketPath = socketPath
  }

  deinit {
    idleMonitor?.cancel()
    if let fd = idleFD {
      Darwin.close(fd)
    }
    for op in operations.values {
      if op.writeSuspended { op.writeSource?.resume() }
      op.writeSource?.cancel()
      if op.readSuspended { op.readSource?.resume() }
      op.readSource?.cancel()
      op.timer?.cancel()
      Darwin.close(op.fd)
    }
  }

  func start(
    id: UUID,
    requestData: Data,
    expectedId: String,
    timeoutSeconds: TimeInterval,
    continuation: CheckedContinuation<JSONValue, any Error>
  ) {
    if cancelledBeforeStart.remove(id) != nil {
      continuation.resume(throwing: CancellationError())
      return
    }

    let fd: Int32
    let connecting: Bool
    let reused: Bool

    if let pooled = takeHealthyIdleFD() {
      fd = pooled
      connecting = false
      reused = true
    } else {
      do {
        let opened = try openNonBlockingSocket()
        fd = opened.fd
        connecting = opened.connecting
        reused = false
      } catch {
        continuation.resume(throwing: error)
        return
      }
    }

    var op = Operation(
      id: id,
      fd: fd,
      requestData: requestData,
      expectedId: expectedId,
      connecting: connecting,
      reused: reused,
      continuation: continuation
    )

    let timer = DispatchSource.makeTimerSource(queue: ioQueue)
    timer.schedule(deadline: .now() + timeoutSeconds)
    timer.setEventHandler { [weak self] in
      Task { await self?.fail(id: id, error: OrcaRpcError.timeout, reusable: false) }
    }
    op.timer = timer

    let writeSource = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: ioQueue)
    writeSource.setEventHandler { [weak self] in
      writeSource.suspend()
      Task { await self?.handleWritable(id: id) }
    }
    op.writeSource = writeSource
    op.writeSuspended = true

    let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
    readSource.setEventHandler { [weak self] in
      readSource.suspend()
      Task { await self?.handleReadable(id: id) }
    }
    op.readSource = readSource
    op.readSuspended = true

    operations[id] = op
    timer.resume()

    if connecting {
      resumeWrite(id: id)
    } else {
      flushWrite(id: id)
    }
  }

  func cancel(id: UUID) {
    if operations[id] != nil {
      fail(id: id, error: CancellationError(), reusable: false)
    } else {
      cancelledBeforeStart.insert(id)
    }
  }

  // MARK: - Socket Creation & Idle Pool

  private func openNonBlockingSocket() throws -> (fd: Int32, connecting: Bool) {
    let pathBytes = Array(socketPath.utf8)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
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

    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
      throw OrcaRpcError.socketCreationFailed(errno)
    }

    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

    guard Darwin.fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
      let err = errno
      Darwin.close(fd)
      throw OrcaRpcError.socketCreationFailed(err)
    }

    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let connectResult = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        Darwin.connect(fd, sockPtr, addrLen)
      }
    }
    if connectResult == 0 {
      return (fd, false)
    }
    let err = errno
    if err == EINPROGRESS || err == EINTR || err == EALREADY {
      return (fd, true)
    }
    Darwin.close(fd)
    throw OrcaRpcError.connectFailed(err)
  }

  private func takeHealthyIdleFD() -> Int32? {
    guard let fd = idleFD else { return nil }
    idleFD = nil
    idleMonitor?.cancel()
    idleMonitor = nil

    // Non-blocking peek: EAGAIN/EWOULDBLOCK means alive with no stray buffered bytes;
    // 0 means peer closed (EOF); >0 means unexpected unread data. Discard unless clean.
    var probe: UInt8 = 0
    let peek = Darwin.recv(fd, &probe, 1, MSG_PEEK | MSG_DONTWAIT)
    if peek < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
      return fd
    }
    Darwin.close(fd)
    return nil
  }

  private func returnToPool(_ fd: Int32) {
    // Keep at most one warm connection; discard any previous idle fd.
    if let previous = idleFD {
      idleMonitor?.cancel()
      idleMonitor = nil
      idleFD = nil
      Darwin.close(previous)
    }
    var probe: UInt8 = 0
    let peek = Darwin.recv(fd, &probe, 1, MSG_PEEK | MSG_DONTWAIT)
    guard peek < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) else {
      Darwin.close(fd)
      return
    }
    idleFD = fd
    let monitor = DispatchSource.makeReadSource(fileDescriptor: fd, queue: ioQueue)
    monitor.setEventHandler { [weak self] in
      monitor.cancel()
      Task { await self?.discardIdleFDIfMatching(fd) }
    }
    idleMonitor = monitor
    monitor.resume()
  }

  private func discardIdleFDIfMatching(_ fd: Int32) {
    guard idleFD == fd else { return }
    idleFD = nil
    idleMonitor = nil
    Darwin.close(fd)
  }

  // MARK: - Event Handlers

  private func resumeWrite(id: UUID) {
    guard var op = operations[id], op.writeSuspended else { return }
    op.writeSuspended = false
    operations[id] = op
    op.writeSource?.resume()
  }

  private func resumeRead(id: UUID) {
    guard var op = operations[id], op.readSuspended else { return }
    op.readSuspended = false
    operations[id] = op
    op.readSource?.resume()
  }

  private func handleWritable(id: UUID) {
    guard var op = operations[id] else { return }
    op.writeSuspended = true
    operations[id] = op

    if op.connecting {
      var sockErr: Int32 = 0
      var length = socklen_t(MemoryLayout<Int32>.size)
      guard Darwin.getsockopt(op.fd, SOL_SOCKET, SO_ERROR, &sockErr, &length) == 0 else {
        fail(id: id, error: OrcaRpcError.connectFailed(errno), reusable: false)
        return
      }
      guard sockErr == 0 else {
        fail(id: id, error: OrcaRpcError.connectFailed(sockErr), reusable: false)
        return
      }
      op.connecting = false
      operations[id] = op
    }

    flushWrite(id: id)
  }

  private func flushWrite(id: UUID) {
    guard var op = operations[id] else { return }
    while op.bytesWritten < op.requestData.count {
      let writtenCount: Int = op.requestData.withUnsafeBytes { rawBuf in
        guard let base = rawBuf.baseAddress else { return 0 }
        return Darwin.write(op.fd, base.advanced(by: op.bytesWritten), op.requestData.count - op.bytesWritten)
      }
      if writtenCount > 0 {
        op.bytesWritten += writtenCount
        continue
      }
      if writtenCount < 0 {
        if errno == EINTR { continue }
        if errno == EAGAIN || errno == EWOULDBLOCK {
          operations[id] = op
          resumeWrite(id: id)
          return
        }
        // If a reused idle socket broke before sending any bytes, reconnect once transparently.
        if op.reused && op.bytesWritten == 0 && (errno == EPIPE || errno == ECONNRESET) {
          retryOnFreshSocket(id: id)
          return
        }
        fail(id: id, error: OrcaRpcError.writeFailed(errno), reusable: false)
        return
      }
      fail(id: id, error: OrcaRpcError.closed, reusable: false)
      return
    }

    operations[id] = op
    // Finished writing request; tear down write source and begin draining response.
    if op.writeSuspended { op.writeSource?.resume() }
    op.writeSource?.cancel()
    op.writeSource = nil
    op.writeSuspended = false
    operations[id] = op

    drainRead(id: id)
  }

  private func handleReadable(id: UUID) {
    guard var op = operations[id] else { return }
    op.readSuspended = true
    operations[id] = op
    drainRead(id: id)
  }

  private func drainRead(id: UUID) {
    guard var op = operations[id] else { return }
    var chunk = [UInt8](repeating: 0, count: 16_384)
    while true {
      if let outcome = parseNextLine(in: &op) {
        operations[id] = op
        switch outcome {
        case .result(let value):
          let canReuse = op.readBuffer.isEmpty
          succeed(id: id, value: value, reusable: canReuse)
        case .failure(let error):
          fail(id: id, error: error, reusable: false)
        }
        return
      }

      op.searchFrom = op.readBuffer.endIndex
      let bytesRead = Darwin.read(op.fd, &chunk, chunk.count)
      if bytesRead > 0 {
        guard op.readBuffer.count + bytesRead <= 16 * 1024 * 1024 else {
          operations[id] = op
          fail(id: id, error: OrcaRpcError.invalidResponse, reusable: false)
          return
        }
        op.readBuffer.append(contentsOf: chunk[0..<bytesRead])
        continue
      }
      if bytesRead == 0 {
        operations[id] = op
        fail(id: id, error: OrcaRpcError.closed, reusable: false)
        return
      }
      if errno == EINTR { continue }
      if errno == EAGAIN || errno == EWOULDBLOCK {
        operations[id] = op
        resumeRead(id: id)
        return
      }
      operations[id] = op
      fail(id: id, error: OrcaRpcError.readFailed(errno), reusable: false)
      return
    }
  }

  private enum LineOutcome {
    case result(JSONValue)
    case failure(any Error)
  }

  private func parseNextLine(in op: inout Operation) -> LineOutcome? {
    while let newlineIndex = op.readBuffer[op.searchFrom...].firstIndex(of: 0x0a) {
      let line = op.readBuffer.subdata(in: op.readBuffer.startIndex..<newlineIndex)
      op.readBuffer.removeSubrange(...newlineIndex)
      op.searchFrom = op.readBuffer.startIndex
      guard !line.isEmpty, let decoded = try? JSONValue.decode(from: line) else { continue }
      if decoded["_keepalive"]?.boolValue == true { continue }
      guard decoded["id"]?.stringValue == op.expectedId else { continue }
      if decoded["ok"]?.boolValue == true {
        return .result(decoded["result"] ?? .null)
      }
      if let err = decoded["error"] {
        let code = err["code"]?.stringValue ?? "unknown"
        let message = err["message"]?.stringValue ?? "RPC error"
        return .failure(
          OrcaRpcError.rpcError(code: code, message: message, refusal: OrcaRefusal(error: err)))
      }
      return .failure(OrcaRpcError.invalidResponse)
    }
    return nil
  }

  private func retryOnFreshSocket(id: UUID) {
    guard let old = operations.removeValue(forKey: id) else { return }
    cleanupSources(for: old, closeFD: true)
    guard let continuation = old.continuation else { return }
    do {
      let opened = try openNonBlockingSocket()
      var next = Operation(
        id: id,
        fd: opened.fd,
        requestData: old.requestData,
        expectedId: old.expectedId,
        connecting: opened.connecting,
        reused: false,
        continuation: continuation
      )
      next.timer = old.timer  // Keep original deadline timer!
      let writeSource = DispatchSource.makeWriteSource(fileDescriptor: opened.fd, queue: ioQueue)
      writeSource.setEventHandler { [weak self] in
        writeSource.suspend()
        Task { await self?.handleWritable(id: id) }
      }
      next.writeSource = writeSource
      next.writeSuspended = true

      let readSource = DispatchSource.makeReadSource(fileDescriptor: opened.fd, queue: ioQueue)
      readSource.setEventHandler { [weak self] in
        readSource.suspend()
        Task { await self?.handleReadable(id: id) }
      }
      next.readSource = readSource
      next.readSuspended = true

      operations[id] = next
      if opened.connecting {
        resumeWrite(id: id)
      } else {
        flushWrite(id: id)
      }
    } catch {
      old.timer?.cancel()
      continuation.resume(throwing: error)
    }
  }

  private func succeed(id: UUID, value: JSONValue, reusable: Bool) {
    guard let op = operations.removeValue(forKey: id) else { return }
    op.timer?.cancel()
    cleanupSources(for: op, closeFD: !reusable)
    if reusable {
      returnToPool(op.fd)
    }
    op.continuation?.resume(returning: value)
  }

  private func fail(id: UUID, error: any Error, reusable: Bool) {
    guard let op = operations.removeValue(forKey: id) else { return }
    op.timer?.cancel()
    cleanupSources(for: op, closeFD: !reusable)
    op.continuation?.resume(throwing: error)
  }

  private func cleanupSources(for op: Operation, closeFD: Bool) {
    if op.writeSuspended { op.writeSource?.resume() }
    op.writeSource?.cancel()
    if op.readSuspended { op.readSource?.resume() }
    op.readSource?.cancel()
    if closeFD {
      let fd = op.fd
      // Close on ioQueue after cancel handlers execute so kqueue never observes a reused fd.
      ioQueue.async {
        Darwin.close(fd)
      }
    }
  }
}
