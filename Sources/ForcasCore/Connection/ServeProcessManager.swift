import Foundation
import OrcaProtocol

public enum ServeProcessError: Error, LocalizedError, Equatable, Sendable {
  case executableNotFound
  case launchFailed(String)
  case startupTimedOut

  public var errorDescription: String? {
    switch self {
    case .executableNotFound:
      return "`orca` CLI not found in PATH or standard install locations"
    case .launchFailed(let message):
      return "Could not launch `orca serve`: \(message)"
    case .startupTimedOut:
      return "`orca serve` did not publish readiness in time"
    }
  }
}

public protocol ServeProcessManaging: Sendable {
  func launchAndAwaitReadiness(
    discoverer: any LocalRuntimeDiscovering,
    maxWaitSeconds: TimeInterval
  ) async throws
  func terminateOwnedProcess() async
}

/// Manages a Forcas-spawned `orca serve` child process safely without pipe-buffer deadlocks
/// by streaming child output to `~/Library/Logs/Forcas/orca-serve.log` (or `/dev/null`).
public actor ServeProcessManager: ServeProcessManaging {
  private static let maxLogBytes: UInt64 = 5 * 1024 * 1024

  private var ownedProcess: Process?
  private var isLaunching = false
  private let logFileURL: URL

  public init(logFileURL: URL? = nil) {
    if let logFileURL {
      self.logFileURL = logFileURL
    } else {
      let logsDir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Forcas", isDirectory: true)
      self.logFileURL = logsDir.appendingPathComponent("orca-serve.log")
    }
  }

  public func launchAndAwaitReadiness(
    discoverer: any LocalRuntimeDiscovering,
    maxWaitSeconds: TimeInterval = 12
  ) async throws {
    if discoverer.discoverLocal() != nil {
      AppLogger.process.info("Local Orca runtime already running; skipping `orca serve` launch")
      return
    }
    guard !isLaunching else { return }
    isLaunching = true
    defer { isLaunching = false }

    let process = Process()
    if let cliPath = resolveOrcaCLIPath() {
      process.executableURL = URL(fileURLWithPath: cliPath)
      process.arguments = ["serve", "--bind", "127.0.0.1", "--pairing-address", "127.0.0.1"]
      AppLogger.process.info("Launching `orca serve` via \(cliPath)")
    } else {
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      process.arguments = ["orca", "serve", "--bind", "127.0.0.1", "--pairing-address", "127.0.0.1"]
      AppLogger.process.info("Launching `orca serve` via /usr/bin/env orca")
    }

    let outputHandle = openRotatedLogFileHandle()
    process.standardOutput = outputHandle ?? FileHandle.nullDevice
    process.standardError = outputHandle ?? FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice

    do {
      try process.run()
    } catch {
      try? outputHandle?.close()
      AppLogger.process.error("Failed to launch `orca serve`: \(error.localizedDescription)")
      throw ServeProcessError.launchFailed(error.localizedDescription)
    }

    // Parent can close its descriptor once inherited by child; kernel keeps child's fd open.
    try? outputHandle?.close()
    self.ownedProcess = process
    let pid = process.processIdentifier
    AppLogger.process.info("Spawned `orca serve` (pid=\(pid)), waiting for runtime readiness")

    let deadline = Date().addingTimeInterval(max(1.0, maxWaitSeconds))
    while Date() < deadline {
      if !process.isRunning {
        let code = process.terminationStatus
        self.ownedProcess = nil
        AppLogger.process.error("`orca serve` exited prematurely with status \(code)")
        throw ServeProcessError.launchFailed("process exited with status \(code)")
      }
      if discoverer.discoverLocal() != nil {
        AppLogger.process.info("`orca serve` (pid=\(pid)) published local runtime metadata")
        return
      }
      try? await Task.sleep(for: .milliseconds(400))
    }

    AppLogger.process.error("Timed out waiting for `orca serve` readiness")
    throw ServeProcessError.startupTimedOut
  }

  public func terminateOwnedProcess() {
    guard let process = ownedProcess else { return }
    ownedProcess = nil
    if process.isRunning {
      AppLogger.process.info("Terminating Forcas-owned `orca serve` (pid=\(process.processIdentifier))")
      process.terminate()
    }
  }

  private func resolveOrcaCLIPath() -> String? {
    let candidates = [
      "/opt/homebrew/bin/orca",
      "/usr/local/bin/orca",
      FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/bin/orca").path,
      "/Applications/Orca.app/Contents/Resources/app/out/cli/index.js"
    ]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  private func openRotatedLogFileHandle() -> FileHandle? {
    let fm = FileManager.default
    let dir = logFileURL.deletingLastPathComponent()
    do {
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      if fm.fileExists(atPath: logFileURL.path),
        let attrs = try? fm.attributesOfItem(atPath: logFileURL.path),
        let size = attrs[.size] as? UInt64,
        size > Self.maxLogBytes
      {
        try Data().write(to: logFileURL, options: [.atomic])
      }
      if !fm.fileExists(atPath: logFileURL.path) {
        fm.createFile(atPath: logFileURL.path, contents: nil)
      }
      let handle = try FileHandle(forWritingTo: logFileURL)
      try handle.seekToEnd()
      return handle
    } catch {
      AppLogger.process.warning(
        "Unable to open \(logFileURL.path) (\(error.localizedDescription)); using /dev/null"
      )
      return nil
    }
  }
}
