import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// Run alongside LocalRuntimeProbe via make probe. Never subscribe to an existing PTY:
/// even an output-only viewer can change which pane owns terminal query responses.
final class TerminalLocalRuntimeProbe: XCTestCase {
  func testReadOnlyForegroundContract() async throws {
    guard ProcessInfo.processInfo.environment["FORCAS_LOCAL_PROBE"] == "read-only" else {
      throw XCTSkip("Run make probe with a local Orca runtime.")
    }
    guard let runtime = SystemLocalRuntimeDiscoverer().discoverLocal(),
      let socket = runtime.metadata.unixSocketPath, let proof = runtime.metadata.authToken
    else { return XCTFail("No local Orca Unix runtime discovered") }
    let rpc = CompanionRPC(LiveOrcaTransportFactory().makeUnixClient(socketPath: socket, authToken: proof))
    let inventory: [OrcaTerminal]
    do { inventory = try await rpc.terminals() } catch {
      return XCTFail("Could not read the terminal inventory")
    }
    XCTAssertTrue(inventory.allSatisfy { $0.currentDirectory == nil && $0.command == nil })
    for local in [true, false] {
      let sample = inventory.filter { ($0.workspace.host == "local") == local && !$0.unverifiable }.prefix(4)
      var observed = 0
      var running = 0
      var commands = 0
      for terminal in sample {
        // A shell can disappear between inventory and inspection. Report only anonymous counts.
        if let foreground = try? await rpc.inspect(terminal) {
          observed += 1
          if foreground.work == .running { running += 1 }
          if foreground.command != nil { commands += 1 }
        }
      }
      print(
        "Read-only \(local ? "local" : "other host") terminal samples \(sample.count), inspections \(observed), foreground names \(commands), running \(running)"
      )
    }
  }
}
