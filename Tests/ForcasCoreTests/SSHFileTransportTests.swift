import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

/// Exercise the actual stdin program using a private local workspace. No SSH daemon,
/// credentials, remote connections or writes to the checked-out project are needed.
final class SSHFileTransportTests: XCTestCase {
  private let directory = URL.temporaryDirectory.appending(
    path: "Forcas-SSH-files-" + UUID().uuidString, directoryHint: .isDirectory)
  private let fileName = "renamed file '1'.swift"
  private let manager = FileManager.default
  private let baseline = "let title = \"值\"\r\n"

  override func setUpWithError() throws {
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(baseline.utf8).write(to: directory.appendingPathComponent(fileName))
  }
  override func tearDownWithError() throws { try manager.removeItem(at: directory) }

  private func invoke(
    _ op: String, _ path: [String] = [], fields: [String: JSONValue] = [:], limit: Int = 262_144
  )
    async throws -> Data
  {
    var input = fields
    input["root"] = .string(directory.path)
    input["operation"] = .string(op)
    input["path"] = .array(path.map(JSONValue.string))
    return try await SSHFileTransport.exchange(
      executable: "/usr/bin/python3",
      arguments: ["-c", SSHFileTransport.program], input: JSONEncoder().encode(input), limit: limit)
  }

  func testDirectoryStatReadSaveAndPreconditions() async throws {
    let file = directory.appendingPathComponent(fileName)
    let list = try await invoke("list_dir")
    let names = try JSONValue.decode(from: list).arrayValue?.compactMap(OrcaFileEntry.init).map(\.name)
    XCTAssertEqual(names, [fileName])
    let metadata = try await invoke("stat", [fileName])
    let info = try OrcaFileInfo(JSONValue.decode(from: metadata))
    XCTAssertEqual(info.size, baseline.utf8.count)
    let result = try await invoke("read", [fileName], fields: ["size": .int(Int64(info.size))])
    XCTAssertEqual(result, Data(baseline.utf8))
    let matches = try await invoke("search", fields: ["query": "rnf1sw"])
    XCTAssertEqual(try JSONValue.decode(from: matches).stringArrayValue, [fileName])
    let new = "let title = \"最新\"\r\n"
    _ = try await invoke("save", [fileName], fields: ["baseline": .string(baseline), "text": .string(new)])
    XCTAssertEqual(try Data(contentsOf: file), Data(new.utf8))
    do {
      _ = try await invoke("save", [fileName], fields: ["baseline": .string(baseline), "text": "superseded"])
      XCTFail("Expected stale baseline")
    } catch OrcaFileProblem.changed {}
    XCTAssertEqual(try Data(contentsOf: file), Data(new.utf8))
    XCTAssertEqual(try manager.contentsOfDirectory(atPath: directory.path), [fileName])
  }

  func testSymlinksAndPathTraversalExcludedAndResponsesBounded() async throws {
    try manager.createSymbolicLink(
      at: directory.appendingPathComponent("pointer"),
      withDestinationURL: directory.appendingPathComponent(fileName))
    let list = try await invoke("list_dir")
    let names = try JSONValue.decode(from: list).arrayValue?.compactMap(OrcaFileEntry.init).map(\.name)
    XCTAssertEqual(names, [fileName])
    for bad in [["pointer"], [".."], ["missing/subdir"]] {
      do {
        _ = try await invoke("stat", bad)
        XCTFail("Unsafe path")
      } catch OrcaFileProblem.unavailable {}
    }
    do {
      _ = try await invoke("list_dir", limit: 1)
      XCTFail("Oversized response")
    } catch OrcaFileProblem.large {}
    XCTAssertNil(SSHFileTransport(alias: "bad value"))
    XCTAssertNil(SSHFileTransport(alias: "dev", root: "relative"))
  }

  func testGitStatusContainsAddedPaths() async throws {
    _ = try await SSHFileTransport.exchange(
      executable: "/usr/bin/git",
      arguments: ["-C", directory.path, "init", "--quiet"], input: Data(), limit: 4096)
    let raw = try await invoke("git_status")
    XCTAssertEqual(try JSONValue.decode(from: raw)[fileName], "A")
  }

  func testSSHMultiplexingControlPathAndArgumentsRespectPermissionsAndLength() throws {
    let dir = "/tmp/fssh-\(String(UUID().uuidString.prefix(8)).lowercased())"
    defer { try? manager.removeItem(atPath: dir) }

    let controlPath = try XCTUnwrap(SSHFileTransport.controlSocketPath(directory: dir))
    XCTAssertEqual(controlPath, "\(dir)/%C")
    XCTAssertLessThan(dir.utf8.count + 58, 104)

    let attrs = try manager.attributesOfItem(atPath: dir)
    XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o700)

    let args = SSHFileTransport.sshArguments(alias: "devbox", command: "true", controlPath: controlPath)
    XCTAssertTrue(args.contains("ControlMaster=auto"))
    XCTAssertTrue(args.contains("ControlPersist=60"))
    XCTAssertTrue(args.contains("ControlPath=\(controlPath)"))
    XCTAssertEqual(args.suffix(3), ["--", "devbox", "true"])

    // Overlong paths exceeding macOS sun_path safety budget must decline multiplexing cleanly.
    let tooLong = "/tmp/" + String(repeating: "a", count: 60)
    XCTAssertNil(SSHFileTransport.controlSocketPath(directory: tooLong))
  }
}
