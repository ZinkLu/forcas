import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

extension IsolatedRuntimeProbe {
  /// Executed only on a fresh PTY in the verified private profile. This includes the key encoder,
  /// WebSocket, shell PTY, decoder, paint scheduling and publication, but not display composition.
  @MainActor
  func verifyTerminalInteraction(
    _ session: TerminalSession, terminal: OrcaTerminal, transport: any OrcaUnaryRpcTransport
  ) async throws {
    func waitFor(_ marker: String, timeout: Duration = .seconds(3)) async throws {
      let deadline = ContinuousClock.now + timeout
      while session.screen?.visibleText.contains(marker) != true {
        guard ContinuousClock.now < deadline else { throw OrcaRpcError.timeout }
        try await Task.sleep(for: .milliseconds(1))
      }
    }
    let raw = #"""
      /usr/bin/python3 -c 'import os,select,termios,tty
      saved=termios.tcgetattr(0)
      try:
       tty.setraw(0)
       for i in range(101):
        os.write(1,b"\r\x1b[2KSTEP_"+str(i).encode()+b"#")
        if i==100: break
        if not select.select([0],[],[],3)[0] or os.read(0,1)!=b"x": break
      finally:
       termios.tcsetattr(0,termios.TCSANOW,saved)
      print()'
      """#
    session.type(raw.replacingOccurrences(of: "\n", with: "\r") + "\r")
    try await waitFor("STEP_0#")
    var samples: [Double] = []
    for index in 1...100 {
      let start = ContinuousClock.now
      session.input(.key(.init(.printable(120), text: "x", unshifted: 120)))
      try await waitFor("STEP_\(index)#")
      let elapsed = start.duration(to: .now).components
      samples.append(Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) * 1e-15)
    }
    samples.sort()
    print(
      String(format: "Private PTY key to published screen p50 %.2f ms p99 %.2f ms", samples[49], samples[98]))

    // Disable startup files, swap and viminfo. The echo of this command cannot pass the check.
    let command = #"/usr/bin/vim -Nu NONE -i NONE -n -N -c 'call setline(1, "FORCAS_" . "VIM")'"#
    let start = ContinuousClock.now
    session.type(command + "\r")
    try await waitFor("FORCAS_VIM", timeout: .seconds(5))
    XCTAssertTrue(session.screen?.alternate == true)
    print("Private PTY Vim first alternate screen \(start.duration(to: .now))")
    let reading = try await CompanionRPC(transport).inspect(terminal)
    XCTAssertEqual(reading?.work, .running)
    XCTAssertTrue(reading?.command?.lowercased().contains("vim") == true)
    let row = session.liveState.row(
      .terminal(host: "probe", handle: terminal.id), terminal: terminal, inspection: reading,
      agent: nil, worktree: nil)
    XCTAssertEqual(row.activity, .working)
    XCTAssertEqual(row.icon, .asset("pencil"))
    session.input(.key(.init(.escape)))
    session.type(":q!\r")
    for _ in 0..<200 where session.screen?.alternate == true { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(session.screen?.alternate == false)
  }
}
