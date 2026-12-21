import Foundation

public struct TerminalFrame: Equatable, Sendable {
  public enum Opcode: UInt8, Sendable {
    case output = 1
    case snapshotStart = 2
    case snapshotChunk = 3
    case snapshotEnd = 4
    case resized = 5
    case error = 6
    case input = 7
    case resize = 8
    case subscribe = 9
    case unsubscribe = 10
    case snapshotRequest = 11
    case metadata = 12
    case ack = 13
    case claimViewport = 14
    case outputSpan = 15
    case setOutputPaused = 16
    case writeUnavailable = 17
    case pausedOutputDropped = 19
  }

  /// Offered via inputQueryReplyFlag on multiplex only. Never set on typed or pasted text.
  public static let queryReply: UInt8 = 1
  public let opcode: Opcode
  public let flags: UInt8
  public let streamID: UInt32
  public let sequence: UInt64
  public let payload: Data

  public init(
    opcode: Opcode, streamID: UInt32, sequence: UInt64 = 0, flags: UInt8 = 0, payload: Data = Data()
  ) {
    self.opcode = opcode
    self.flags = flags
    self.streamID = streamID
    self.sequence = sequence
    self.payload = payload
  }

  public init?(decoding data: Data) {
    guard data.count >= 16, data.count <= 8_388_624 else { return nil }
    let bytes = data.prefix(16)
    let first = bytes.startIndex
    guard bytes[first] == 0x74, bytes[first + 1] == 1, let op = Opcode(rawValue: bytes[first + 2]) else {
      return nil
    }
    func read(_ offset: Int) -> UInt32 {
      bytes.withUnsafeBytes {
        UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
      }
    }
    self.init(
      opcode: op, streamID: read(4), sequence: (UInt64(read(8)) << 32) | UInt64(read(12)),
      flags: bytes[first + 3], payload: Data(data.dropFirst(16))
    )
  }

  public var encoded: Data {
    var bytes = Data([0x74, 1, opcode.rawValue, flags])
    // Orca puts the high word first, with little-endian bytes inside each word.
    for word in [streamID, UInt32(sequence >> 32), UInt32(truncatingIfNeeded: sequence)] {
      withUnsafeBytes(of: word.littleEndian) { bytes.append(contentsOf: $0) }
    }
    bytes.append(payload)
    return bytes
  }
}

public struct TerminalViewport: Equatable, Sendable {
  public let columns: Int
  public let rows: Int

  public init(columns: Int, rows: Int) {
    self.columns = max(20, min(1024, columns))
    self.rows = max(8, min(500, rows))
  }

  public init?(_ value: JSONValue) {
    guard let columns = value["cols"]?.intValue, (1...1024).contains(columns),
      let rows = value["rows"]?.intValue, (1...500).contains(rows)
    else { return nil }
    self.columns = columns
    self.rows = rows
  }

  public var json: JSONValue { ["cols": .int(Int64(columns)), "rows": .int(Int64(rows))] }
}

public protocol OrcaTerminalTransport: OrcaStreamingRpcTransport {
  /// Implementations must check ownership again immediately before writing to the socket.
  func sendTerminalFrame(_ frame: TerminalFrame, requestID: String) async throws
}

/// Transports must route control stream zero and enforce ownership of every child stream.
public protocol OrcaTerminalMultiplexTransport: AnyObject, OrcaTerminalTransport {}
