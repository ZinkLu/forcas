#if DEBUG
  import CoreGraphics
  import Foundation
  import OrcaProtocol
  import XCTest

  @testable import ForcasCore

  final class DevSessionSnapshotTests: XCTestCase {
    private func makeTempStore() throws -> (URL, DevSessionSnapshotStore) {
      let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("forcas-dev-snapshot-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
      let file = dir.appendingPathComponent("dev-state.json")
      return (file, DevSessionSnapshotStore(fileURL: file))
    }

    func testSnapshotRoundTripPreservesWindowSidebarDrawerAndAllTargets() throws {
      let targets: [CompanionTarget] = [
        .bot(source: "local", bot: "bot-1", chat: "sess-1"),
        .bot(source: "local", bot: "bot-2", chat: nil),
        .project(source: "paired-1", id: "proj-1"),
        .worktree(source: "local", key: .init(host: "local", worktree: "wt-1"), tab: .chat("chat-9")),
        .worktree(source: "local", key: .init(host: "ssh:box", worktree: "wt-2"), tab: .pane("t1:l2")),
        .worktree(source: "local", key: .init(host: "local", worktree: "wt-3"), tab: .handle("h-7")),
        .worktree(source: "local", key: .init(host: "local", worktree: "wt-4"), tab: .surface("s-3")),
        .worktree(
          source: "local", key: .init(host: "local", worktree: "wt-5"), tab: .unavailableAgent("a-1")),
        .worktree(source: "local", key: .init(host: "local", worktree: "wt-6"), tab: nil),
        .host("local|ssh:devbox"),
        .terminal(host: "local", handle: "term-42")
      ]

      let now = Date(timeIntervalSince1970: 1_750_000_000)
      let placement = DockPlacement(edge: .right, position: 0.35, display: "disp-uuid-1", onHousing: false)
      let frame = CGRect(x: 120, y: 180, width: 980, height: 680)

      for (index, target) in targets.enumerated() {
        let presentation: DevSessionSnapshot.Presentation = [
          .window, .notch, .sticky, .hidden
        ][index % 4]
        let original = DevSessionSnapshot(
          savedAt: now.timeIntervalSince1970,
          presentation: presentation,
          windowFrame: .init(frame),
          isEnlarged: index.isMultiple(of: 2),
          hasCustomSize: !index.isMultiple(of: 2),
          notchPlacement: .init(placement),
          mode: target.mode.rawValue,
          minimal: index.isMultiple(of: 3),
          showingFiles: index.isMultiple(of: 2),
          drawerPane: index.isMultiple(of: 2)
            ? BotItemsStore.Pane.items.rawValue : BotItemsStore.Pane.files.rawValue,
          selection: .init(target),
          activeHostID: "local"
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(DevSessionSnapshot.self, from: data)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.selection?.companionTarget, target)
        XCTAssertEqual(decoded.windowFrame?.cgRect, frame)
        XCTAssertEqual(decoded.notchPlacement?.dockPlacement, placement)
      }
    }

    func testSnapshotStoreWrites0600PermissionsAndConsumesOnce() throws {
      let (fileURL, store) = try makeTempStore()
      let now = Date(timeIntervalSince1970: 1_750_000_100)
      let snapshot = DevSessionSnapshot(
        savedAt: now.timeIntervalSince1970,
        presentation: .window,
        windowFrame: .init(CGRect(x: 50, y: 80, width: 880, height: 640)),
        mode: CompanionMode.projects.rawValue,
        minimal: true,
        showingFiles: true,
        selection: .init(
          .worktree(source: "local", key: .init(host: "local", worktree: "wt-1"), tab: .chat("c-1"))),
        activeHostID: "local"
      )

      try store.save(snapshot)
      XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))

      let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
      let permissions = (attrs[.posixPermissions] as? NSNumber)?.intValue
      XCTAssertEqual(permissions, 0o600, "Dev snapshot file must be created with 0600 permissions")

      let consumed = store.consume(now: now.addingTimeInterval(10))
      XCTAssertEqual(consumed, snapshot)
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: fileURL.path),
        "Consuming a snapshot must unlink the file immediately to prevent stale cold-start restore")
      XCTAssertNil(store.consume(now: now.addingTimeInterval(11)))
    }

    func testSnapshotExpiryPolicyAndCorruptFileCleanup() throws {
      let (fileURL, store) = try makeTempStore()
      let base = Date(timeIntervalSince1970: 1_750_000_500)

      // Fresh at 59s
      let fresh = DevSessionSnapshot(savedAt: base.timeIntervalSince1970, presentation: .notch)
      try store.save(fresh)
      XCTAssertEqual(store.consume(now: base.addingTimeInterval(59)), fresh)

      // Expired at 61s -> ignored and file cleaned up
      try store.save(fresh)
      XCTAssertNil(store.consume(now: base.addingTimeInterval(61)))
      XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

      // Far-future timestamp -> rejected and file cleaned up
      let future = DevSessionSnapshot(
        savedAt: base.addingTimeInterval(120).timeIntervalSince1970, presentation: .window)
      try store.save(future)
      XCTAssertNil(store.consume(now: base))
      XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

      // Unsupported version -> rejected and file cleaned up
      let wrongVersion = DevSessionSnapshot(
        version: 99, savedAt: base.timeIntervalSince1970, presentation: .window)
      try store.save(wrongVersion)
      XCTAssertNil(store.consume(now: base))
      XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))

      // Corrupt JSON -> returns nil and cleans up file
      try Data("{not json".utf8).write(to: fileURL)
      XCTAssertNil(store.consume(now: base))
      XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testEnvironmentResolutionIgnoresMissingOrBlankPath() {
      XCTAssertNil(DevSessionSnapshotStore.fromEnvironment([:]))
      XCTAssertNil(DevSessionSnapshotStore.fromEnvironment([DevSessionSnapshot.envKey: ""]))
      XCTAssertNil(DevSessionSnapshotStore.fromEnvironment([DevSessionSnapshot.envKey: "   \n "]))
      let resolved = DevSessionSnapshotStore.fromEnvironment([
        DevSessionSnapshot.envKey: "/tmp/forcas-dev-state.json"
      ])
      XCTAssertEqual(resolved?.fileURL.path, "/tmp/forcas-dev-state.json")
    }

    func testWindowPlaceRestoresFrameCustomSizeAndEnlargedState() {
      let display = DisplayGeometry(
        id: "main",
        frame: CGRect(x: 0, y: 0, width: 1728, height: 1117),
        visible: CGRect(x: 0, y: 0, width: 1728, height: 1080),
        scale: 2
      )
      let saved = CGRect(x: 160, y: 200, width: 960, height: 700)

      var custom = WindowPlace()
      custom.restoreDevFrame(saved, isEnlarged: false, hasCustomSize: true)
      XCTAssertEqual(custom.chosen, saved.size)
      XCTAssertFalse(custom.isEnlarged)
      XCTAssertEqual(custom.frame(minimal: false, files: false, on: display), saved)

      var enlarged = WindowPlace()
      enlarged.restoreDevFrame(saved, isEnlarged: true, hasCustomSize: false)
      XCTAssertTrue(enlarged.isEnlarged)
      XCTAssertNil(enlarged.chosen)
    }

    @MainActor
    func testCompanionStoreApplyDevLayoutSnapshotRestoresModeSidebarDrawerAndNotch() {
      let store = CompanionStore(preferences: TestPreferences())
      let dock = DockPlacement(edge: .left, position: 0.4, display: "disp-1", onHousing: false)
      let snapshot = DevSessionSnapshot(
        presentation: .notch,
        notchPlacement: .init(dock),
        mode: CompanionMode.term.rawValue,
        minimal: true,
        showingFiles: true
      )

      store.applyDevLayoutSnapshot(snapshot)
      XCTAssertEqual(store.mode, .term)
      XCTAssertTrue(store.minimal)
      XCTAssertTrue(store.showingFiles)
      XCTAssertEqual(store.notchPlace, dock)
    }
  }
#endif
