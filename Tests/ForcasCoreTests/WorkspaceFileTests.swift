import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class WorkspaceFileTests: XCTestCase {
  private func fileScope(_ path: String, id: String = "one", host: String = "local", local: Bool = true)
    throws -> FileScope
  {
    let workspace = try XCTUnwrap(
      OrcaWorkspace([
        "worktreeId": .string(id), "hostId": .string(host), "path": .string(path)
      ]))
    return FileScope(workspace: workspace, runtimeIsLocal: local)
  }

  private func temporaryFolder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("ForcasFileTest-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    addTeardownBlock { try FileManager.default.removeItem(at: root) }
    return root
  }

  private func expectError(
    _ expected: WorkspaceFileError, scope: FileScope, path: [String], reader: WorkspaceFileReader
  ) async {
    do {
      _ = try await reader.previewURL(scope: scope, path: path)
      XCTFail("Expected \(expected) for \(path)")
    } catch let error as WorkspaceFileError {
      XCTAssertEqual(error, expected, "path=\(path)")
    } catch {
      XCTFail("Unexpected error \(error) for \(path)")
    }
  }

  func testPreviewURLAllowsOnlyRegularLocalFilesAndRejectsSymlinksAndExecutables() async throws {
    let root = try temporaryFolder()
    let scope = try fileScope(root.path)
    let fm = FileManager.default
    let child = root.appendingPathComponent("folder")
    let doc = child.appendingPathComponent("中文.txt")
    try fm.createDirectory(at: child, withIntermediateDirectories: false)
    try fm.createDirectory(at: root.appendingPathComponent("Unsafe.app"), withIntermediateDirectories: false)
    try Data().write(to: doc)
    for name in ["one.md", ".secret", "script.txt", "source.swift"] {
      try Data().write(to: root.appendingPathComponent(name))
    }
    try fm.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("script.txt").path)
    try fm.createSymbolicLink(at: root.appendingPathComponent("alias.txt"), withDestinationURL: doc)
    try fm.createSymbolicLink(at: root.appendingPathComponent("entry"), withDestinationURL: child)

    let reader = WorkspaceFileReader()
    let resolved = try await reader.previewURL(scope: scope, path: ["folder", "中文.txt"])
    XCTAssertEqual(resolved.path, doc.path)
    let swiftFile = try await reader.previewURL(scope: scope, path: ["source.swift"])
    XCTAssertEqual(swiftFile.lastPathComponent, "source.swift")

    // Executable files, symlinks, hidden files, packages, directories, and traversal segments are rejected.
    for unsafePath in [
      [], ["script.txt"], ["alias.txt"], ["entry", "中文.txt"], ["folder"], [".secret"],
      ["Unsafe.app"], [".."], ["."], ["folder/file"], ["folder", ".."]
    ] {
      await expectError(.unsafe, scope: scope, path: unsafePath, reader: reader)
    }

    // Replacing a previously valid file with a symlink fails revalidation.
    try fm.removeItem(at: doc)
    try fm.createSymbolicLink(at: doc, withDestinationURL: root.appendingPathComponent("one.md"))
    await expectError(.unsafe, scope: scope, path: ["folder", "中文.txt"], reader: reader)
    await expectError(
      .unsafe, scope: try fileScope(root.appendingPathComponent("entry").path), path: ["中文.txt"],
      reader: reader)
  }

  func testPreviewURLRejectsRemoteInaccessibleOrRootLocations() async throws {
    let root = try temporaryFolder()
    try Data().write(to: root.appendingPathComponent("note.md"))
    let reader = WorkspaceFileReader()
    for scope in [try fileScope(root.path, host: "ssh:example"), try fileScope(root.path, local: false)] {
      await expectError(.remote, scope: scope, path: ["note.md"], reader: reader)
    }
    await expectError(.unsafe, scope: try fileScope("/"), path: ["etc", "hosts"], reader: reader)
    await expectError(
      .unavailable, scope: try fileScope(root.path + "/missing"), path: ["note.md"], reader: reader)
    if getuid() != 0 {
      try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
      defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
      await expectError(.denied, scope: try fileScope(root.path), path: ["note.md"], reader: reader)
    }
  }
}
