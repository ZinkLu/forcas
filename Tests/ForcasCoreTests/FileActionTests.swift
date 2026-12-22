import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class FileActionTests: XCTestCase {
  private let file = WorkspaceFile(components: ["a", "b.md"], isDirectory: false, canOpen: true)
  private let folder = WorkspaceFile(components: ["a"], isDirectory: true, canOpen: true)

  func testFinderIsOnlyOfferedOnThisMac() {
    XCTAssertEqual(FileAccess.mac.header(), .openInFinder)
    XCTAssertEqual(FileAccess.mac.menu(for: file), [.reveal, .copyPath])
    XCTAssertEqual(FileAccess.mac.menu(for: folder), [.openInFinder, .copyPath])
    XCTAssertEqual(FileAccess.mac.menu(for: folder, isPackage: true), [.reveal, .copyPath], "it would start")
    XCTAssertEqual(FileAccess.mac.menu(for: nil), [.openInFinder, .copyPath])
    XCTAssertFalse(FileAccess.mac.takesDrops())
    for access in [FileAccess.server(canUpload: true), .server(canUpload: false), .lookOnly] {
      for row in [file, folder, nil] {
        XCTAssertTrue(Set(access.menu(for: row)).isDisjoint(with: [.reveal, .openInFinder]))
      }
    }
  }

  func testAServerOffersBothDirections() {
    let access = FileAccess.server(canUpload: true)
    XCTAssertEqual(access.header(), .upload)
    XCTAssertNil(access.header(searching: true))
    XCTAssertTrue(access.takesDrops())
    XCTAssertFalse(access.takesDrops(searching: true))
    XCTAssertEqual(access.menu(for: file), [.download, .downloadTo, .copyPath])
    XCTAssertEqual(access.menu(for: folder), [.download, .downloadTo, .upload, .copyPath])
    XCTAssertEqual(access.menu(for: nil), [.upload, .copyPath, .clearCache])
  }

  func testAServerThatTakesNothingOffersNoUpload() {
    let access = FileAccess.server(canUpload: false)
    XCTAssertNil(access.header())
    XCTAssertFalse(access.takesDrops())
    XCTAssertEqual(access.menu(for: folder), [.download, .downloadTo, .copyPath])
    XCTAssertEqual(access.menu(for: nil), [.copyPath, .clearCache])
    // Without Orca on it there is no download either.
    XCTAssertNil(FileAccess.lookOnly.header())
    XCTAssertEqual(FileAccess.lookOnly.menu(for: file), [.copyPath])
    XCTAssertEqual(FileAccess.lookOnly.menu(for: nil), [.copyPath, .clearCache])
  }

  func testFinderGetsNoPathFromOutside() async throws {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
      .appendingPathComponent("forcas-finder-" + UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let project = root.appendingPathComponent("project", isDirectory: true)
    let outside = root.appendingPathComponent("outside", isDirectory: true)
    for folder in ["project/docs", "project/Tool.app/Contents", "outside"] {
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent(folder), withIntermediateDirectories: true)
    }
    for name in ["project/.env", "project/docs/run.sh", "outside/secret"] {
      try Data("x".utf8).write(to: root.appendingPathComponent(name))
    }
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: project.appendingPathComponent("docs/run.sh").path)
    try FileManager.default.createSymbolicLink(
      at: project.appendingPathComponent("link"), withDestinationURL: outside)
    let scope = FileScope(
      workspace: try workspace(at: project.path), runtimeIsLocal: true)

    func target(_ path: String...) async throws -> FinderTarget { try await scope.finderTarget(path) }
    func path(_ target: FinderTarget) -> String {
      switch target {
      case .folder(let url), .item(let url): url.path
      }
    }
    let base = try await target()
    XCTAssertEqual(path(base), project.path)
    guard case .folder = base else { return XCTFail("the root opens") }
    let docs = try await target("docs")
    guard case .folder = docs else { return XCTFail("a folder opens") }
    // Finder only shows these, so what they are does not matter.
    for parts in [[".env"], ["docs", "run.sh"], ["Tool.app"]] {
      let shown = try await scope.finderTarget(parts)
      guard case .item(let url) = shown else { return XCTFail("\(parts) must not be opened") }
      XCTAssertEqual(url.path, project.path + "/" + parts.joined(separator: "/"))
    }
    XCTAssertTrue(scope.isPackage(["Tool.app"]))
    XCTAssertFalse(scope.isPackage(["docs"]))
    for (parts, reason) in [
      (["link"], WorkspaceFileError.unsafe), (["link", "secret"], .unsafe), (["..", "outside"], .unsafe),
      (["docs/../../outside"], .unsafe), (["gone"], .unavailable), (["docs", "gone"], .unavailable)
    ] {
      do {
        _ = try await scope.finderTarget(parts)
        XCTFail("\(parts)")
      } catch { XCTAssertEqual(error as? WorkspaceFileError, reason, "\(parts)") }
    }
    let remote = FileScope(workspace: try workspace(at: project.path), runtimeIsLocal: false)
    do {
      _ = try await remote.finderTarget([])
      XCTFail("the same path on a server means another folder")
    } catch { XCTAssertEqual(error as? WorkspaceFileError, .remote) }
  }

  private func workspace(at path: String) throws -> OrcaWorkspace {
    try XCTUnwrap(
      OrcaWorkspace([
        "worktreeId": "main", "hostId": "local", "projectId": "p", "displayName": "main",
        "path": .string(path)
      ]))
  }
}
