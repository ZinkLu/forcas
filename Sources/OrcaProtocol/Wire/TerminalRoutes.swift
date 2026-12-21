import Foundation

/// A socket has one multiplex control stream (zero) and independent legacy subscriptions.
/// Reserve a client-selected ID before sending Subscribe so even pre-snapshot errors are routed.
/// A late reply for a detached slot must never re-create it or end the shared RPC.
struct TerminalRoutes {
  enum Delivery { case ignore, forward, finish }

  private(set) var requests: Set<String> = []
  private var multiplex: String?
  private var owners: [UInt32: String] = [:]
  private var pending: [UInt32: String] = [:]

  subscript(_ stream: UInt32) -> String? { owners[stream] }

  mutating func register(_ method: String, id: String) throws {
    switch method {
    case "terminal.multiplex":
      guard multiplex == nil else { throw OrcaRpcError.invalidResponse }
      multiplex = id
    case "terminal.subscribe": break
    default: return
    }
    requests.insert(id)
  }

  mutating func cancel(_ id: String) {
    guard requests.remove(id) != nil else { return }
    owners = owners.filter { $0.value != id }
    if id == multiplex {
      multiplex = nil
      pending.removeAll()
    }
  }

  mutating func receive(_ frame: OrcaRpcStreamFrame) throws -> Delivery {
    let id = frame.id
    guard frame.ok else { return .finish }
    let type = frame.result?["type"]?.stringValue
    let stream = frame.result?["streamId"]?.intValue.flatMap(UInt32.init(exactly:))
    if id == multiplex {
      if type == "ready" {
        guard owners[0] == nil else { throw OrcaRpcError.invalidResponse }
        owners[0] = id
        return .forward
      }
      guard let stream, stream > 0 else { return type == "end" ? .finish : .ignore }
      guard owners[stream] == id else { return .ignore }
      if type == "subscribed" {
        guard let terminal = pending[stream], frame.result?["terminal"]?.stringValue == terminal else {
          throw OrcaRpcError.invalidResponse
        }
        pending[stream] = nil
      } else if type == "end" {
        release(stream, request: id)
      }
      return .forward
    }
    if requests.contains(id), type == "subscribed" {
      guard let stream, stream > 0, owners[stream] == nil else { throw OrcaRpcError.invalidResponse }
      owners[stream] = id
    }
    return type == "end" ? .finish : .forward
  }

  /// Returns a new reservation to roll back if the socket write fails.
  mutating func prepare(_ frame: TerminalFrame, request: String) throws -> UInt32? {
    guard owners[frame.streamID] == request else { throw OrcaRpcError.closed }
    if frame.opcode == .subscribe {
      guard request == multiplex, frame.streamID == 0 else { throw OrcaRpcError.invalidResponse }
      let body = try JSONValue.decode(from: frame.payload)
      guard let number = body["streamId"]?.intValue, let slot = UInt32(exactly: number),
        slot > 0, owners[slot] == nil, let terminal = body["terminal"]?.stringValue, !terminal.isEmpty
      else { throw OrcaRpcError.invalidResponse }
      owners[slot] = request
      pending[slot] = terminal
      return slot
    }
    guard frame.streamID > 0, pending[frame.streamID] == nil || frame.opcode == .unsubscribe else {
      throw OrcaRpcError.closed
    }
    switch frame.opcode {
    case .input, .resize, .claimViewport: break
    case .ack, .setOutputPaused, .unsubscribe, .snapshotRequest:
      guard request == multiplex else { throw OrcaRpcError.invalidResponse }
    default: throw OrcaRpcError.invalidResponse
    }
    return nil
  }

  mutating func release(_ stream: UInt32, request: String) {
    guard stream != 0, owners[stream] == request else { return }
    owners[stream] = nil
    pending[stream] = nil
  }
}
