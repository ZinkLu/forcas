import Foundation
import OrcaProtocol
import XCTest

final class WorkspaceTransportTests: XCTestCase {
  private let id = OrcaWorkspace.Key(host: "ssh:peer", worktree: "tree")
  func testReadDirPagingAndChunkBoundaries() async throws {
    let part = Data(repeating: 65, count: 524_288)
    let tail = Data([66, 67])
    let fixture = CompanionRPCFixture([
      "files.readDir": [
        [
          "entries": [["name": "Dir", "isDirectory": true], ["name": "a", "isDirectory": false]],
          "hasMore": true
        ],
        [
          "entries": [["name": "a", "isDirectory": false], ["name": "b", "isDirectory": false]],
          "hasMore": false
        ]
      ],
      "files.readChunk": [
        ["contentBase64": .string(part.base64EncodedString()), "bytesRead": 524_288, "eof": false],
        ["contentBase64": .string(tail.base64EncodedString()), "bytesRead": 2, "eof": true]
      ]
    ])
    let files = OrcaFileClient(fixture, workspace: id)
    let list = try await files.list([])
    let data = try await files.data(["Dir", "b"], size: part.count + tail.count)
    XCTAssertEqual(list.map(\.name), ["Dir", "a", "b"])
    XCTAssertTrue(data == part + tail)
    let calls = await fixture.calls
    XCTAssertEqual(calls.count, 4)
    XCTAssertEqual(calls[1].params["after"], ["name": "a", "isDirectory": false])
    XCTAssertEqual(calls[2].params["relativePath"], "Dir/b")
    XCTAssertEqual(calls[2].params["worktree"], "id:tree")
    XCTAssertEqual(calls[2].params["followSymlinks"], false)
    XCTAssertEqual(calls[2].params["length"], 524_288)
    XCTAssertEqual(calls[3].params["offset"], 524_288)
    XCTAssertEqual(calls[3].params["length"], 2)
  }

  func testRejectsDirectoryLoopsTruncatedReadsAndInvalidComponents() async throws {
    let row: JSONValue = ["entries": [["name": "same", "isDirectory": true]], "hasMore": true]
    let fixture = CompanionRPCFixture([
      "files.readDir": [row, row],
      "files.readChunk": [
        ["contentBase64": "QQ==", "bytesRead": 1, "eof": true]
      ]
    ])
    let files = OrcaFileClient(fixture, workspace: id)
    do {
      _ = try await files.list([])
      XCTFail("Repeated page accepted")
    } catch OrcaRpcError.invalidResponse {}
    do {
      _ = try await files.data(["thing"], size: 2)
      XCTFail("Partial data accepted")
    } catch OrcaFileProblem.changed {}
    do {
      _ = try await files.stat(["..", "elsewhere"])
      XCTFail("Parent path accepted")
    } catch OrcaFileProblem.invalidPath {}
    let calls = await fixture.calls
    XCTAssertEqual(calls.count, 3)
  }

  func testGitOnlyProjectsAMAndWritesUseHostBaselineOverUTF16() async throws {
    let baseline = "let 标题 = \"🌊\"\r\n"
    let fixture = CompanionRPCFixture([
      "git.status": [
        [
          "entries": [
            ["path": "a.swift", "status": "untracked"], ["path": "a.swift", "status": "modified"],
            ["path": "b.swift", "status": "modified"], ["path": "old", "status": "deleted"],
            ["path": "c.swift", "status": "added"]
          ]
        ]
      ],
      "git.diff": [["kind": "text", "originalContent": "previous", "modifiedContent": "latest"]],
      "files.writeIfUnchanged": [["ok": true], ["ok": false]]
    ])
    let files = OrcaFileClient(fixture, workspace: id)
    let marks = try await files.status()
    let prior = try await files.original(["b.swift"])
    XCTAssertEqual(marks, ["a.swift": "A", "b.swift": "M", "c.swift": "A"])
    XCTAssertEqual(prior, "previous")
    XCTAssertEqual(OrcaFileClient.signature(baseline), "b3f3e313-bc4dd525-f")
    try await files.save(["b.swift"], baseline: baseline, content: "new")
    do {
      try await files.save(["b.swift"], baseline: baseline, content: "conflict")
      XCTFail("Conflict lost")
    } catch OrcaFileProblem.changed {}
    let calls = await fixture.calls
    XCTAssertEqual(calls[1].params["compareAgainstHead"], true)
    XCTAssertEqual(calls[2].params["expectedExecutionHostId"], "ssh:peer")
    XCTAssertEqual(calls[2].params["content"], "new")
    XCTAssertEqual(
      calls[2].params["diskPrecondition"],
      [
        "expectedSignature": "b3f3e313-bc4dd525-f", "requireLosslessUtf8": true
      ])
  }
}
