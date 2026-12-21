import Foundation

/// Orca browser-network-tunnel-protocol v1, scoped to loopback-only network.portForward.
/// Generation is allocated by the authenticated host. Stream zero carries connection control only.
public struct PortForwardFrame: Sendable, Equatable {
  public static let capability = "network.portForward.v1"
  public static let initialWindow = 256 * 1024
  public static let payloadLimit = 64 * 1024
  public enum Opcode: UInt8, Sendable {
    case open = 1
    case opened, data, window, halfClose, close, error, ping, pong
  }
  public let opcode: Opcode
  public let generation: UInt32
  public let stream: UInt32
  public let payload: Data
  public init(_ opcode: Opcode, generation: UInt32, stream: UInt32, payload: Data = Data()) throws {
    guard generation > 0, stream > 0 || [.ping, .pong, .window].contains(opcode) else {
      throw OrcaRpcError.invalidResponse
    }
    switch opcode {
    case .data: guard payload.count <= Self.payloadLimit else { throw OrcaRpcError.invalidResponse }
    case .window:
      guard payload.count == 4, (1...16_777_216).contains(Self.number(payload)) else {
        throw OrcaRpcError.invalidResponse
      }
    case .open:
      guard payload.count >= 5, payload.count <= 1028, Self.number(payload.prefix(2)) > 0,
        Self.number(payload.dropFirst(2).prefix(2)) == payload.count - 4,
        ["127.0.0.1", "localhost", "::1", "[::1]"].contains(
          String(decoding: payload.dropFirst(4), as: UTF8.self))
      else { throw OrcaRpcError.invalidResponse }
    case .opened, .halfClose, .close: guard payload.isEmpty else { throw OrcaRpcError.invalidResponse }
    case .error, .ping, .pong: guard payload.count <= 1024 else { throw OrcaRpcError.invalidResponse }
    }
    self.opcode = opcode
    self.generation = generation
    self.stream = stream
    self.payload = payload
  }

  public init(decoding bytes: Data) throws {
    guard bytes.count >= 16, bytes.starts(with: [0x6e, 1]),
      let op = Opcode(rawValue: bytes[bytes.startIndex + 2]),
      bytes[bytes.startIndex + 3] == 0, Self.number(bytes.dropFirst(12).prefix(4)) == bytes.count - 16
    else { throw OrcaRpcError.invalidResponse }
    try self.init(
      op, generation: Self.number(bytes.dropFirst(4).prefix(4)),
      stream: Self.number(bytes.dropFirst(8).prefix(4)),
      payload: Data(bytes.dropFirst(16)))
  }
  public var encoded: Data {
    var data = Data([0x6e, 1, opcode.rawValue, 0])
    for n in [generation, stream, UInt32(payload.count)] { data.append(Self.bytes(n)) }
    data.append(payload)
    return data
  }
  public static func open(generation: UInt32, stream: UInt32, port: UInt16) throws -> Self {
    let host = Data("127.0.0.1".utf8)
    var body = Data([UInt8(port >> 8), UInt8(truncatingIfNeeded: port), 0, UInt8(host.count)])
    body.append(host)
    return try Self(.open, generation: generation, stream: stream, payload: body)
  }
  public static func window(generation: UInt32, stream: UInt32, count: Int) throws -> Self {
    guard let number = UInt32(exactly: count) else { throw OrcaRpcError.invalidResponse }
    return try Self(.window, generation: generation, stream: stream, payload: bytes(number))
  }
  public var credit: Int { opcode == .window ? Int(Self.number(payload)) : 0 }

  private static func number(_ bytes: Data) -> UInt32 {
    bytes.reduce(0) { ($0 << 8) | UInt32($1) }
  }
  private static func bytes(_ n: UInt32) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }
}
