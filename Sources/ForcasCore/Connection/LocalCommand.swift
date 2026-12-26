import Darwin
import Foundation
import OrcaProtocol

enum LocalCommand {
  struct Exit: Error { let status: Int32 }

  /// Unlinked temporary descriptors avoid both pipe deadlocks and retained copies of file contents.
  static func run(
    executable: String, arguments: [String], input: Data, limit: Int,
    directory: URL? = nil, timeout: Duration = .seconds(75)
  ) async throws -> Data {
    func scratch() throws -> FileHandle {
      let path = FileManager.default.temporaryDirectory.appendingPathComponent("forcas-\(UUID().uuidString)")
      let fd = Darwin.open(path.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw OrcaFileProblem.unavailable }
      Darwin.unlink(path.path)
      return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    try Task.checkCancellation()
    let request = try scratch()
    let response = try scratch()
    try request.write(contentsOf: input)
    try request.seek(toOffset: 0)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = directory
    process.standardInput = request
    process.standardOutput = response
    process.standardError = FileHandle.nullDevice
    try process.run()
    let deadline = ContinuousClock.now.advanced(by: timeout)
    do {
      while process.isRunning {
        try Task.checkCancellation()
        var info = Darwin.stat()
        guard fstat(response.fileDescriptor, &info) == 0, info.st_size <= limit else {
          throw OrcaFileProblem.large
        }
        guard ContinuousClock.now < deadline else { throw OrcaRpcError.timeout }
        try await Task.sleep(for: .milliseconds(35))
      }
    } catch {
      if process.isRunning { process.terminate() }
      throw error
    }
    guard process.terminationStatus == 0 else {
      throw Exit(status: process.terminationStatus)
    }
    try response.seek(toOffset: 0)
    let data = try response.read(upToCount: limit + 1) ?? Data()
    guard data.count <= limit else { throw OrcaFileProblem.large }
    return data
  }
}
