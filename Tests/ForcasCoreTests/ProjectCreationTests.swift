import Foundation
import OrcaProtocol
import XCTest
import os

@testable import ForcasCore

/// Adding a project to one of several hosts, and clones whose answer never comes.
@MainActor
final class ProjectCreationTests: XCTestCase {
  private let url = "https://example.com/acme/tool.git"
  private nonisolated static let made: JSONValue = [
    "id": "tool", "path": "/home/me/orca/projects/tool", "displayName": "tool", "kind": "git"
  ]

  /// East can clone and cancel. West answers the same questions, so a wrong host would show.
  private func rig(retryAfter delay: TimeInterval = 60) async throws -> Rig {
    let rig = try await Rig(retryAfter: delay)
    for server in [rig.east, rig.west] {
      let name = server.name
      await server.peer.on("status.get") { _ in
        ["runtimeId": .string(name), "capabilities": ["mobile.clone-cancel.v1"]]
      }
      await server.peer.on("repo.gitAvailable") { _ in ["available": .bool(name == "East")] }
      await server.peer.on("repo.defaultCreateParent") { _ in
        ["parentPath": .string("/home/" + (name == "East" ? "me" : "west") + "/orca/projects")]
      }
      await server.peer.on("repo.checkCloneTarget") { params in
        ["target": ["status": "free", "folderName": params?["folderName"] ?? "tool"]]
      }
    }
    try await rig.start()
    return rig
  }

  private func calls(_ server: PairedServer, _ method: String) async -> [[String: JSONValue]] {
    await server.peer.calls.filter { $0.method == method }.map { $0.params ?? [:] }
  }

  /// From here on the host lists the cloned project and its first worktree.
  private func list(on rig: Rig) async {
    let seed = pairedAnswers("East", project: "App")
    let trees = seed["worktree.ps"]?["worktrees"]?.arrayValue ?? []
    let projects = seed["project.list"]?["projects"]?.arrayValue ?? []
    let tree: JSONValue = [
      "worktreeId": "tool-main", "hostId": "local", "projectId": "github:acme/tool", "repoId": "tool",
      "displayName": "main", "path": "/home/me/orca/projects/tool"
    ]
    let project: JSONValue = [
      "id": "github:acme/tool", "displayName": "tool", "sourceRepoIds": ["tool"]
    ]
    await rig.east.peer.on("worktree.ps") { _ in ["worktrees": .array(trees + [tree])] }
    await rig.east.peer.on("project.list") { _ in ["projects": .array(projects + [project])] }
    await rig.east.peer.on("repo.list") { _ in ["repos": [Self.made]] }
  }

  private func form(on rig: Rig) async throws -> NewProject {
    let form = NewProject(source: rig.east.id)
    await rig.app.prepare(form)
    form.url = url
    await rig.app.check(form)
    XCTAssertTrue(form.canClone)
    return form
  }

  private var tree: CompanionTarget {
    .worktree(source: "paired:East", key: .init(host: "local", worktree: "tool-main"), tab: nil)
  }

  func testACloneRunsWithoutItsFormAndOpensItsProject() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.west.session)
    await rig.east.peer.setDelay(method: "repo.cloneCancellable", duration: .milliseconds(80))
    await rig.east.peer.on("repo.cloneCancellable") { _ in ["repo": Self.made] }
    let form = try await form(on: rig)
    XCTAssertEqual(form.parent, "/home/me/orca/projects")
    XCTAssertEqual(form.target?.folderName, "tool")
    await list(on: rig)

    let started = await rig.app.startClone(form)
    let clone = try XCTUnwrap(started)
    XCTAssertEqual(clone.state, .cloning)
    XCTAssertTrue(clone.canCancel)
    XCTAssertEqual(clone.path, "/home/me/orca/projects/tool")
    XCTAssertEqual(rig.app.clones.map(\.id), [clone.id])
    XCTAssertFalse(form.canClone, "one press, one clone")
    try await until { rig.app.selection == tree }
    XCTAssertEqual(clone.state, .done)
    XCTAssertTrue(rig.app.clones.isEmpty)
    let sent = await calls(rig.east, "repo.cloneCancellable")
    XCTAssertEqual(
      sent,
      [
        [
          "url": .string(url), "destination": "/home/me/orca/projects", "folderName": "tool",
          "operationId": .string(clone.id.uuidString.lowercased())
        ]
      ])
    let elsewhere = await calls(rig.west, "repo.cloneCancellable") + calls(rig.west, "repo.clone")
    XCTAssertTrue(elsewhere.isEmpty)
  }

  func testAFormThatClosedLeavesTheWindowAlone() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.west.session)
    await rig.east.peer.setDelay(method: "repo.cloneCancellable", duration: .milliseconds(50))
    await rig.east.peer.on("repo.cloneCancellable") { _ in ["repo": Self.made] }
    let form = try await form(on: rig)
    await list(on: rig)
    let started = await rig.app.startClone(form)
    let clone = try XCTUnwrap(started)
    clone.opensWhenDone = false
    try await until { rig.app.snapshot.projects.contains { $0.header.title == "tool" } }
    XCTAssertEqual(clone.state, .done)
    XCTAssertEqual(rig.app.selection, rig.west.session)
  }

  func testALostAnswerIsLookedUpAndNeverClonedAgain() async throws {
    let rig = try await rig(retryAfter: 0.05)
    defer { rig.stop() }
    await rig.app.select(rig.west.session)
    await rig.east.peer.setDelay(method: "repo.cloneCancellable", duration: .milliseconds(150))
    await rig.east.peer.on("repo.cloneCancellable") { _ in throw OrcaRpcError.closed }
    await rig.east.peer.on("repo.list") { _ in ["repos": []] }
    let form = try await form(on: rig)
    let started = await rig.app.startClone(form)
    let clone = try XCTUnwrap(started)
    try await rig.drop(rig.east)
    try await until { clone.state == .unknown }
    XCTAssertEqual(clone.note, "Connection lost. The host may still be cloning.")
    XCTAssertEqual(form.url, url)

    // Back again, and not there yet: the host may still be at it.
    let before = await calls(rig.east, "repo.list").count
    await rig.restore(rig.east)
    try await until { rig.isLive(rig.east) }
    try await until { await calls(rig.east, "repo.list").count > before + 1 }
    XCTAssertEqual(clone.state, .unknown)
    XCTAssertEqual(rig.app.clones.count, 1)

    await list(on: rig)
    await rig.east.peer.emit(method: "runtime.clientEvents.subscribe", result: ["type": "reposChanged"])
    try await until { clone.state == .done }
    try await until { rig.app.snapshot.projects.contains { $0.header.title == "tool" } }
    XCTAssertTrue(rig.app.clones.isEmpty)
    XCTAssertEqual(rig.app.selection, rig.west.session, "minutes can have passed")
    let sent = await calls(rig.east, "repo.cloneCancellable") + calls(rig.east, "repo.clone")
    XCTAssertEqual(sent.count, 1)
  }

  func testAskingAgainFindsAFinishedCloneFirst() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("repo.cloneCancellable") { _ in throw OrcaRpcError.timeout }
    await rig.east.peer.on("repo.list") { _ in ["repos": []] }
    let form = try await form(on: rig)
    let started = await rig.app.startClone(form)
    let clone = try XCTUnwrap(started)
    try await until { clone.state == .unknown }
    await list(on: rig)
    let again = await rig.app.startClone(form)
    XCTAssertTrue(again === clone)
    XCTAssertEqual(clone.state, .done)
    XCTAssertEqual(rig.app.selection, tree)
    let sent = await calls(rig.east, "repo.cloneCancellable")
    XCTAssertEqual(sent.count, 1)
  }

  func testGitsReasonStaysAndSoDoesTheForm() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("repo.cloneCancellable") { _ in
      throw OrcaRpcError.rpcError(code: "runtime_error", message: "Clone failed: Repository not found.")
    }
    let form = try await form(on: rig)
    let started = await rig.app.startClone(form)
    let clone = try XCTUnwrap(started)
    try await until { clone.state != .cloning }
    XCTAssertEqual(clone.state, .failed("Clone failed: Repository not found."))
    XCTAssertEqual(clone.note, "Clone failed: Repository not found.")
    XCTAssertEqual(form.url, url)
    XCTAssertTrue(form.canClone)
    XCTAssertEqual(rig.app.clones.count, 1)
    rig.app.dismiss(clone)
    XCTAssertTrue(rig.app.clones.isEmpty)
  }

  func testCancelBelievesOnlyWhatTheHostConfirms() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let answer = OSAllocatedUnfairLock(initialState: "unconfirmed")
    await rig.east.peer.on("repo.cloneCancel") { _ in
      let outcome = answer.withLock { $0 }
      return ["cancelled": .bool(outcome == "cancelled"), "outcome": .string(outcome)]
    }
    await rig.east.peer.setDelay(method: "repo.cloneCancellable", duration: .milliseconds(200))
    await rig.east.peer.on("repo.cloneCancellable") { _ in ["cancelled": true] }
    let form = try await form(on: rig)
    var started = await rig.app.startClone(form)
    let clone = try XCTUnwrap(started)
    await rig.app.cancel(clone)
    XCTAssertEqual(clone.state, .cloning)
    XCTAssertEqual(clone.note, "Couldn’t confirm the cancel.")
    answer.withLock { $0 = "cancelled" }
    await rig.app.cancel(clone)
    XCTAssertEqual(clone.state, .cancelled)
    XCTAssertTrue(rig.app.clones.isEmpty)
    XCTAssertEqual(form.url, url)
    let named = await calls(rig.east, "repo.cloneCancel").map { $0["operationId"] }
    XCTAssertEqual(Set(named), [.string(clone.id.uuidString.lowercased())])

    // Its answer is lost, it is not listed, and the host says that nothing runs: it failed.
    await rig.east.peer.setDelay(method: "repo.cloneCancellable", duration: .zero)
    await rig.east.peer.on("repo.cloneCancellable") { _ in throw OrcaRpcError.timeout }
    await rig.east.peer.on("repo.list") { _ in ["repos": []] }
    started = await rig.app.startClone(form)
    let second = try XCTUnwrap(started)
    XCTAssertNotEqual(second.id, clone.id)
    try await until { second.state == .unknown }
    answer.withLock { $0 = "finished" }
    await rig.app.cancel(second)
    XCTAssertEqual(second.state, .failed("The clone didn’t finish. Try again."))
  }

  func testATakenFolderStopsTheCloneBeforeItStarts() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let form = try await form(on: rig)
    // Someone else took it after the check.
    await rig.east.peer.on("repo.checkCloneTarget") { params in
      params?["folderName"] == "tool-2"
        ? ["target": ["status": "free", "folderName": "tool-2", "existingDirectory": true]]
        : [
          "target": [
            "status": "taken", "folderName": "tool", "reason": "not-empty", "suggestedFolderName": "tool-2"
          ]
        ]
    }
    let refused = await rig.app.startClone(form)
    XCTAssertNil(refused)
    XCTAssertEqual(form.target?.conflict, .notEmpty)
    XCTAssertEqual(form.target?.suggestion, "tool-2")
    XCTAssertFalse(form.canClone)

    form.folder = "tool-2"
    await rig.app.check(form)
    await rig.east.peer.on("repo.clone") { _ in ["repo": Self.made] }
    let started = await rig.app.startClone(form)
    // The host can't cancel a clone into a folder that is already there.
    XCTAssertEqual(started?.canCancel, false)
    try await until { started?.state == .done }
    let sent = await calls(rig.east, "repo.clone")
    XCTAssertEqual(sent.map { $0["folderName"] }, ["tool-2"])
    XCTAssertNil(sent.first?["operationId"])
  }

  func testAnotherHostHasItsOwnFoldersAndLimits() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    let form = try await form(on: rig)
    form.move(to: rig.west.id)
    XCTAssertEqual(form.parent, "")
    XCTAssertNil(form.target)
    XCTAssertEqual(form.url, url)
    await rig.app.prepare(form)
    XCTAssertEqual(form.parent, "/home/west/orca/projects")
    XCTAssertFalse(form.hasGit)
    XCTAssertFalse(form.canClone)
    form.parent = "/data"
    form.move(to: rig.east.id)
    await rig.app.prepare(form)
    XCTAssertEqual(form.parent, "/data", "a typed folder stays")
    form.parent = "projects"
    XCTAssertFalse(form.canClone, "Orca only takes full paths")
  }

  func testAFolderIsAddedAsWhatItIs() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("files.browseServerDir") { _ in
      ["resolvedPath": "/home/me/notes", "entries": [], "isGitRepo": false]
    }
    await rig.east.peer.on("repo.add") { _ in
      throw OrcaRpcError.rpcError(code: "runtime_error", message: "This folder is not readable.")
    }
    let form = NewProject(source: rig.east.id)
    form.path = " ~/notes "
    var added = await rig.app.addFolder(form)
    XCTAssertFalse(added)
    XCTAssertEqual(form.problem, "This folder is not readable.")
    XCTAssertEqual(form.path, " ~/notes ")

    await rig.east.peer.on("repo.add") { _ in ["repo": Self.made] }
    await list(on: rig)
    added = await rig.app.addFolder(form)
    XCTAssertTrue(added)
    XCTAssertEqual(rig.app.selection, tree)
    let sent = await calls(rig.east, "repo.add")
    XCTAssertEqual(sent.last, ["path": "/home/me/notes", "kind": "folder"])

    // An older host can't look at it first.
    await rig.east.peer.on("files.browseServerDir") { _ in
      throw OrcaRpcError.rpcError(code: "method_not_found", message: "")
    }
    form.path = "notes"
    added = await rig.app.addFolder(form)
    XCTAssertFalse(added)
    XCTAssertEqual(form.problem, "Enter a full path, like /home/me/projects.")
  }

  func testAPathOffersTheHostsFoldersWhileItIsTyped() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("files.browseServerDir") { params in
      switch params?["path"]?.stringValue {
      case "", "~", "~/":
        return [
          "resolvedPath": "/home/me",
          "entries": [
            ["name": ".config", "isDirectory": true],
            ["name": "app", "isDirectory": true, "isGitRepo": true],
            ["name": "Archive", "isDirectory": true], ["name": "a.txt", "isDirectory": false],
            ["name": "work", "isDirectory": true]
          ]
        ]
      case "~/work":
        return ["resolvedPath": "/home/me/work", "entries": [["name": "tool", "isDirectory": true]]]
      default: throw OrcaRpcError.rpcError(code: "runtime_error", message: "Permission denied")
      }
    }
    let form = NewProject(source: rig.east.id)
    func offered(_ text: String) async -> [String] {
      await rig.app.browse(text, in: form)
      return form.folders(for: text).map(\.path)
    }
    var paths = await offered("")
    XCTAssertEqual(paths, ["~/app", "~/Archive", "~/work"])
    paths = await offered("~/a")
    XCTAssertEqual(paths, ["~/app", "~/Archive"])
    paths = await offered("~/.")
    XCTAssertEqual(paths, ["~/.config"])
    let asked = await calls(rig.east, "files.browseServerDir").count
    paths = await offered("~/w")
    XCTAssertEqual(paths, ["~/work"])
    let later = await calls(rig.east, "files.browseServerDir").count
    XCTAssertEqual(asked, later, "the folder is known already")

    form.choose(try XCTUnwrap(form.folders(for: "~/w").first))
    XCTAssertEqual(form.path, "~/work/", "the next folder is in it")
    paths = await offered(form.path)
    XCTAssertEqual(paths, ["~/work/tool"])
    _ = await offered("~/a")
    form.choose(try XCTUnwrap(form.folders(for: "~/ap").first))
    XCTAssertEqual(form.path, "~/app", "a repository is where the path ends")
    paths = await offered("/root/")
    XCTAssertEqual(paths, [])
    XCTAssertNil(form.problem, "adding it says why")
  }

  func testTheClonesPathFollowsTheURLUntilSomeoneTypesOne() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.on("files.browseServerDir") { _ in ["resolvedPath": "/home/me", "entries": []] }
    let form = NewProject(source: rig.east.id)
    XCTAssertEqual(form.destination, "")
    await rig.app.prepare(form)
    XCTAssertEqual(form.destination, "~/orca/projects")
    form.url = url
    XCTAssertEqual(form.destination, "~/orca/projects/tool")
    form.url = "git@example.com:acme/site.git"
    XCTAssertEqual(form.destination, "~/orca/projects/site")
    XCTAssertEqual(form.draft.parent, "/home/me/orca/projects")
    XCTAssertNil(form.draft.folder, "the host names it like the repository")

    form.destination = "~/work/"
    XCTAssertEqual(form.destination, "~/work/", "nothing is put behind the cursor")
    XCTAssertEqual(form.draft.parent, "/home/me/work")
    XCTAssertNil(form.draft.folder)
    form.destination = "~/work/old-site"
    XCTAssertEqual(form.draft.parent, "/home/me/work")
    XCTAssertEqual(form.draft.folder, "old-site")
    await rig.app.check(form)
    let sent = await calls(rig.east, "repo.checkCloneTarget").last
    XCTAssertEqual(sent?["destination"], "/home/me/work", "Orca reads ~ only where it lists folders")
    XCTAssertEqual(sent?["folderName"], "old-site")

    await rig.east.peer.on("repo.checkCloneTarget") { _ in
      [
        "target": [
          "status": "taken", "folderName": "old-site", "reason": "other-repository",
          "suggestedFolderName": "old-site-2"
        ]
      ]
    }
    form.destination = "/srv/old-site"
    await rig.app.check(form)
    XCTAssertEqual(form.conflict?.text, "Another repository is there")
    form.rename(to: try XCTUnwrap(form.conflict?.suggestion))
    XCTAssertEqual(form.destination, "/srv/old-site-2")
    form.cloneInto("~/work")
    XCTAssertEqual(form.destination, "~/work/old-site-2", "another folder keeps the name")

    form.destination = "work/site"
    await rig.app.check(form)
    XCTAssertEqual(form.problem, "Enter a full path, like /home/me/projects.")
  }

  func testAFormComesBackWithItsCloneUntilThatIsDone() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.west.session)
    XCTAssertEqual(NewProject(in: rig.app).source, rig.west.id, "the host in use")
    await rig.app.select(rig.east.session)
    await rig.east.peer.setDelay(method: "repo.cloneCancellable", duration: .milliseconds(50))
    await rig.east.peer.on("repo.cloneCancellable") { _ in
      throw OrcaRpcError.rpcError(code: "runtime_error", message: "Repository not found.")
    }
    let form = NewProject(in: rig.app)
    XCTAssertFalse(form.isUnfinished)
    await rig.app.prepare(form)
    form.url = url
    XCTAssertTrue(form.isUnfinished)
    await rig.app.check(form)
    let started = await rig.app.startClone(form)
    let clone = try XCTUnwrap(started)

    // It was closed meanwhile. The clone went on and brings its form back.
    let again = NewProject(resuming: clone)
    XCTAssertEqual(again.source, rig.east.id)
    XCTAssertEqual(again.url, url)
    XCTAssertEqual(again.destination, "/home/me/orca/projects/tool")
    XCTAssertEqual(again.draft.parent, "/home/me/orca/projects")
    XCTAssertEqual(again.draft.folder, "tool")
    XCTAssertFalse(again.canClone, "it is still running")
    XCTAssertTrue(clone.opensWhenDone)
    try await until { clone.state != .cloning }
    XCTAssertEqual(again.clone?.note, "Repository not found.")
    XCTAssertTrue(again.canClone)
    XCTAssertTrue(again.isUnfinished)

    await rig.east.peer.on("repo.cloneCancellable") { _ in ["repo": Self.made] }
    await list(on: rig)
    let retried = await rig.app.startClone(again)
    let second = try XCTUnwrap(retried)
    XCTAssertNotIdentical(second, clone)
    try await until { second.state == .done }
    XCTAssertFalse(again.isUnfinished)
  }

  func testAFormThatMovesOnLeavesItsCloneBehind() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.app.select(rig.east.session)
    await rig.east.peer.setDelay(method: "repo.cloneCancellable", duration: .milliseconds(80))
    await rig.east.peer.on("repo.cloneCancellable") { _ in ["repo": Self.made] }
    let form = try await form(on: rig)
    await list(on: rig)
    let started = await rig.app.startClone(form)
    let clone = try XCTUnwrap(started)
    form.move(to: rig.west.id)
    XCTAssertNil(form.clone)
    XCTAssertEqual(form.url, url)
    try await until { clone.state == .done }
    XCTAssertEqual(rig.app.selection, rig.east.session, "somebody was busy with another host")
  }

  func testACloneThatFailsWithoutItsFormSaysSoInTheWindow() async throws {
    let rig = try await rig()
    defer { rig.stop() }
    await rig.east.peer.setDelay(method: "repo.cloneCancellable", duration: .milliseconds(50))
    await rig.east.peer.on("repo.cloneCancellable") { _ in
      throw OrcaRpcError.rpcError(code: "runtime_error", message: "Repository not found.")
    }
    let form = try await form(on: rig)
    let started = await rig.app.startClone(form)
    let clone = try XCTUnwrap(started)
    clone.opensWhenDone = false
    try await until { clone.state != .cloning }
    XCTAssertEqual(rig.app.error, "tool: Repository not found.")
    XCTAssertEqual(rig.app.clones.count, 1, "the form shows it again")
  }
}
