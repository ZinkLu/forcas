import Foundation
import OrcaProtocol
import XCTest

final class PortForwardFrameTests: XCTestCase {
  func testWireHeaderAndLoopbackPayload() throws {
    let open = try PortForwardFrame.open(generation: 0x12345678, stream: 0x80, port: 8080)
    let bytes =
      Data([0x6e, 1, 1, 0, 0x12, 0x34, 0x56, 0x78, 0, 0, 0, 0x80, 0, 0, 0, 13, 0x1f, 0x90, 0, 9])
      + Data("127.0.0.1".utf8)
    XCTAssertEqual(open.encoded, bytes)
    XCTAssertEqual(try PortForwardFrame(decoding: bytes), open)
    let packet = Data([1, 2, 3, 4]) + bytes
    XCTAssertEqual(try PortForwardFrame(decoding: packet.dropFirst(4)), open)
    for op: PortForwardFrame.Opcode in [.opened, .data, .halfClose, .close, .error, .ping, .pong] {
      let raw = try PortForwardFrame(op, generation: 2, stream: 4)
      XCTAssertEqual(try PortForwardFrame(decoding: raw.encoded), raw)
    }
    let count = PortForwardFrame.initialWindow
    let frame = try PortForwardFrame.window(generation: 10, stream: 5, count: count)
    XCTAssertEqual(try PortForwardFrame(decoding: frame.encoded).credit, count)
    XCTAssertEqual(frame.payload, Data([0, 4, 0, 0]))
  }

  func testInvalidFramesFailBeforeDispatch() throws {
    XCTAssertThrowsError(try PortForwardFrame(.opened, generation: 0, stream: 1))
    XCTAssertThrowsError(try PortForwardFrame(.data, generation: 1, stream: 0))
    XCTAssertThrowsError(try PortForwardFrame.open(generation: 1, stream: 1, port: 0))
    XCTAssertThrowsError(
      try PortForwardFrame(
        .open, generation: 1, stream: 1, payload: Data([0, 80, 0, 7]) + Data("example".utf8)))
    XCTAssertThrowsError(
      try PortForwardFrame(.data, generation: 1, stream: 1, payload: Data(repeating: 0, count: 65_537)))
    XCTAssertThrowsError(try PortForwardFrame.window(generation: 1, stream: 1, count: -1))
    XCTAssertThrowsError(try PortForwardFrame.window(generation: 1, stream: 1, count: 0))
    XCTAssertThrowsError(try PortForwardFrame.window(generation: 1, stream: 1, count: 16_777_217))
    let packet = try PortForwardFrame.open(generation: 5, stream: 7, port: 8).encoded
    for index in [0, 1, 2, 3, 15] {
      var data = packet
      data[index] = 0xff
      XCTAssertThrowsError(try PortForwardFrame(decoding: data))
    }
    XCTAssertThrowsError(try PortForwardFrame(decoding: Data(packet.dropLast())))
  }
}
