import Foundation
import XCTest

@testable import OrcaProtocol

final class TerminalRoutesTests: XCTestCase {
  private func result(_ value: JSONValue, id: String = "mux") -> OrcaRpcStreamFrame {
    .init(id: id, ok: true, result: value)
  }

  private func subscribe(_ stream: Int64) throws -> TerminalFrame {
    let body: JSONValue = ["streamId": .int(stream), "terminal": "term:one"]
    return .init(opcode: .subscribe, streamID: 0, payload: try body.encodeToData())
  }

  func testSlotOwnershipAndLateEndCannotTearDownSiblingOrLegacyStreams() throws {
    var routes = TerminalRoutes()
    try routes.register("terminal.subscribe", id: "legacy")
    XCTAssertEqual(
      try routes.receive(result(["type": "subscribed", "streamId": 7], id: "legacy")), .forward)
    try routes.register("terminal.multiplex", id: "mux")
    XCTAssertThrowsError(try routes.register("terminal.multiplex", id: "second"))
    XCTAssertThrowsError(try routes.prepare(subscribe(1), request: "mux"))
    XCTAssertEqual(try routes.receive(result(["type": "ready"])), .forward)
    XCTAssertThrowsError(try routes.prepare(subscribe(7), request: "mux"))
    XCTAssertThrowsError(try routes.prepare(subscribe(0), request: "mux"))
    XCTAssertThrowsError(try routes.prepare(subscribe(2), request: "legacy"))
    XCTAssertEqual(try routes.prepare(subscribe(1), request: "mux"), 1)
    XCTAssertEqual(try routes.prepare(subscribe(2), request: "mux"), 2)
    XCTAssertEqual(routes[1], "mux")
    XCTAssertThrowsError(try routes.prepare(.init(opcode: .input, streamID: 1), request: "mux"))
    XCTAssertThrowsError(
      try routes.receive(result(["type": "subscribed", "streamId": 1, "terminal": "term:other"])))
    for slot in [1, 2] {
      let frame = result(["type": "subscribed", "streamId": .int(Int64(slot)), "terminal": "term:one"])
      XCTAssertEqual(try routes.receive(frame), .forward)
      XCTAssertNil(try routes.prepare(.init(opcode: .input, streamID: UInt32(slot)), request: "mux"))
    }
    XCTAssertThrowsError(try routes.prepare(.init(opcode: .input, streamID: 2), request: "legacy"))
    XCTAssertThrowsError(try routes.prepare(.init(opcode: .input, streamID: 7), request: "mux"))
    XCTAssertThrowsError(try routes.prepare(.init(opcode: .unsubscribe, streamID: 7), request: "legacy"))
    let end = result(["type": "end", "streamId": 1])
    XCTAssertEqual(try routes.receive(end), .forward)
    XCTAssertEqual(try routes.receive(end), .ignore)
    XCTAssertNil(routes[1])
    XCTAssertEqual(routes[0], "mux")
    XCTAssertEqual(routes[2], "mux")
    XCTAssertEqual(routes[7], "legacy")
    XCTAssertThrowsError(try routes.prepare(.init(opcode: .input, streamID: 1), request: "mux"))
    XCTAssertEqual(try routes.receive(result(["type": "end"])), .finish)
    routes.cancel("mux")
    XCTAssertNil(routes[0])
    XCTAssertNil(routes[2])
    XCTAssertEqual(routes.requests, ["legacy"])
    XCTAssertEqual(try routes.receive(result(["type": "end"], id: "legacy")), .finish)
    routes.cancel("legacy")
    XCTAssertNil(routes[7])
  }

  func testUnsubscribeBeforeSubscribeResponseAndPreSnapshotErrorsAreScoped() throws {
    var routes = TerminalRoutes()
    try routes.register("terminal.multiplex", id: "mux")
    _ = try routes.receive(result(["type": "ready"]))
    _ = try routes.prepare(subscribe(42), request: "mux")
    XCTAssertEqual(try routes.receive(result(["type": "error", "streamId": 42])), .forward)
    _ = try routes.prepare(.init(opcode: .unsubscribe, streamID: 42), request: "mux")
    routes.release(42, request: "wrong")
    XCTAssertEqual(routes[42], "mux")
    routes.release(42, request: "mux")
    XCTAssertEqual(
      try routes.receive(result(["type": "subscribed", "streamId": 42, "terminal": "term:one"])), .ignore)
    XCTAssertNil(routes[42])
    XCTAssertEqual(try routes.receive(.init(id: "mux", ok: false)), .finish)
    routes.cancel("mux")
    try routes.register("terminal.multiplex", id: "next")
  }

  func testMultiplexOpcodesAndQueryReplyFlagRoundTrip() throws {
    for number: UInt8 in [9, 10, 11, 13, 15, 16, 19] {
      let opcode = try XCTUnwrap(TerminalFrame.Opcode(rawValue: number))
      let frame = TerminalFrame(opcode: opcode, streamID: 0x7FFF_AAA1, payload: Data([123, 125]))
      XCTAssertEqual(TerminalFrame(decoding: frame.encoded), frame)
      XCTAssertEqual(frame.encoded[3], 0)
    }
    let reply = TerminalFrame(
      opcode: .input, streamID: 15, flags: TerminalFrame.queryReply, payload: Data("\u{1b}[2;1R".utf8))
    XCTAssertEqual(reply.encoded[3], 1)
    XCTAssertEqual(TerminalFrame(decoding: reply.encoded), reply)
  }
}
