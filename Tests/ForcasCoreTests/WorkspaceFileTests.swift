import Foundation
import OrcaProtocol
import XCTest

@testable import ForcasCore

private actor DelayedFiles: WorkspaceFileReading {
  private(set) var validating = false
  private(set) var reading = false
  let entry = WorkspaceFile(components: ["one.txt"], isDirectory: false, canOpen: true)

  func list(scope: FileScope, folder: [String]) async throws -> [WorkspaceFile] {
    guard scope.workspace.worktree == "one" else { return [] }
    reading = true
    try await Task.sleep(for: .milliseconds(80))
    return [entry]
  }

  func validatedURL(scope: FileScope, file: WorkspaceFile) async throws -> URL {
    validating = true
    try await Task.sleep(for: .milliseconds(80))
    return URL(fileURLWithPath: "/one.txt")
  }
}

@MainActor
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

  func testListAllowsOnlyLocalDocumentsAndRevalidatesChangedLinks() async throws {
    let root = try temporaryFolder()
    let scope = try fileScope(root.path)
    let fm = FileManager.default
    let child = root.appendingPathComponent("folder")
    let doc = child.appendingPathComponent("中文.txt")
    try fm.createDirectory(at: child, withIntermediateDirectories: false)
    try fm.createDirectory(at: root.appendingPathComponent("Unsafe.app"), withIntermediateDirectories: false)
    try Data().write(to: doc)
    for name in ["one.md", "run.command", ".secret", "script.txt", "link.webloc", "source.swift"] {
      try Data().write(to: root.appendingPathComponent(name))
    }
    try fm.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("script.txt").path)
    try fm.createSymbolicLink(at: root.appendingPathComponent("alias.txt"), withDestinationURL: doc)
    try fm.createSymbolicLink(at: root.appendingPathComponent("entry"), withDestinationURL: child)

    let browser = FileBrowser()
    await browser.load(scope)
    XCTAssertNil(browser.error)
    XCTAssertEqual(browser.files.first?.name, "folder")
    XCTAssertEqual(browser.files.filter(\.canOpen).map(\.name), ["folder", "one.md", "source.swift"])
    XCTAssertFalse(browser.files.contains { $0.name == ".secret" })
    let childEntry = try XCTUnwrap(browser.files.first)
    await browser.open(childEntry, in: scope) { _ in
      XCTFail("A folder must stay in the browser")
      return false
    }
    XCTAssertEqual(browser.folder, ["folder"])
    let document = try XCTUnwrap(browser.files.first)
    XCTAssertEqual(document.name, "中文.txt")
    await browser.open(document, in: scope) { url in
      XCTAssertEqual(url.path, doc.path)
      return true
    }
    XCTAssertEqual(browser.lastOpened, document)
    await browser.open(document, in: scope) { _ in false }
    XCTAssertNil(browser.lastOpened)
    XCTAssertEqual(browser.error, .openFailed)
    try fm.removeItem(at: doc)
    try fm.createSymbolicLink(at: doc, withDestinationURL: root.appendingPathComponent("one.md"))
    await browser.open(document, in: scope) { _ in
      XCTFail("A replaced target cannot open")
      return true
    }
    XCTAssertEqual(browser.error, .unsafe)
    XCTAssertNil(browser.lastOpened)
    for components in [
      [".."], ["."], ["folder/file"], ["entry"], [".secret"], ["Unsafe.app"], ["folder", ".."]
    ] {
      await browser.load(scope, folder: components)
      XCTAssertEqual(browser.error, .unsafe)
      XCTAssertTrue(browser.files.isEmpty)
    }
    await browser.load(try fileScope(root.appendingPathComponent("entry").path))
    XCTAssertEqual(browser.error, .unsafe)
  }

  func testNoListingOfRemoteInaccessibleOrRootLocations() async throws {
    let root = try temporaryFolder()
    let browser = FileBrowser()
    for scope in [try fileScope(root.path, host: "ssh:example"), try fileScope(root.path, local: false)] {
      await browser.load(scope)
      XCTAssertEqual(browser.error, .remote)
      XCTAssertTrue(browser.files.isEmpty)
    }
    await browser.load(try fileScope("/"))
    XCTAssertEqual(browser.error, .unsafe)
    await browser.load(try fileScope(root.path + "/missing"))
    XCTAssertEqual(browser.error, .unavailable)
    if getuid() != 0 {
      try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
      defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
      await browser.load(try fileScope(root.path))
      XCTAssertEqual(browser.error, .denied)
    }
    await browser.load(nil)
    XCTAssertNil(browser.error)
    XCTAssertFalse(browser.isLoading)
  }

  func testDelayedListAndOpenCannotCrossWorkspaceSelection() async throws {
    let reader = DelayedFiles()
    let browser = FileBrowser(reader: reader)
    let first = try fileScope("/one")
    let second = try fileScope("/two", id: "two")
    let loading = Task { await browser.load(first) }
    while !(await reader.reading) { await Task.yield() }
    await browser.load(second)
    await loading.value
    XCTAssertTrue(browser.files.isEmpty)
    await browser.load(first)
    let doc = try XCTUnwrap(browser.files.first)
    var launches = 0
    await browser.open(doc, in: second) { _ in
      launches += 1
      return true
    }
    let opening = Task {
      await browser.open(doc, in: first) { _ in
        launches += 1
        return true
      }
    }
    while !(await reader.validating) { await Task.yield() }
    await browser.load(second)
    await opening.value
    XCTAssertEqual(launches, 0)
    XCTAssertNil(browser.lastOpened)
    XCTAssertTrue(browser.files.isEmpty)
  }
}
