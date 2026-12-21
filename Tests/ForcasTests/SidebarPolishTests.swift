import AppKit
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

final class SidebarPolishTests: XCTestCase {
  @MainActor
  func testReorderUsesWholeGroupSlotsAndPersistsOnlyOnDrop() throws {
    let bots = RenderExamples.bots()
    let ids = bots.map(\.id)
    let frames = [
      ids[0]: CGRect(x: 12, y: 96, width: 216, height: 98),
      ids[1]: CGRect(x: 12, y: 198, width: 216, height: 68),
      ids[2]: CGRect(x: 12, y: 270, width: 216, height: 32)
    ]
    let prefs = WindowPreferences()
    let store = CompanionStore(preferences: prefs, preview: .init(bots: bots))
    var drag = BotDrag(id: ids[0], startY: 96, translation: 71)
    XCTAssertEqual(drag.destination(in: frames), ids[1])
    XCTAssertEqual(drag.displacement(of: ids[1], destination: ids[1], frames: frames), -102)
    XCTAssertEqual(drag.displacement(of: ids[2], destination: ids[1], frames: frames), 0)
    drag.translation = 110
    XCTAssertEqual(drag.destination(in: frames), ids[2])
    let reverse = BotDrag(id: ids[2], startY: 270, translation: -170)
    XCTAssertEqual(reverse.destination(in: frames), ids[0])
    XCTAssertEqual(reverse.displacement(of: ids[0], destination: ids[0], frames: frames), 36)
    XCTAssertEqual(drag.offset(in: frames.mapValues { $0.offsetBy(dx: 0, dy: -30) }), 140)
    XCTAssertNil(prefs.arrays["companion.bots"])
    store.reorderBot(drag.id, before: drag.destination(in: frames))
    let restored = CompanionStore(preferences: prefs)
    XCTAssertEqual(restored.botOrder, [ids[1], ids[2], ids[0], ids[3], ids[4]].map(\.orderKey))
    XCTAssertTrue(restored.retention.pinned.isEmpty)
  }

  @MainActor
  func testBotDisclosureAndDragUseDifferentGestures() async throws {
    let ui = try await RenderExamples.window(.bots)
    let first = ui.store.groups[0].id
    let last = ui.store.groups[4].id
    try await withWindow(ui, .light, EmptyView()) { view in
      let window = try XCTUnwrap(view.window)
      // AppKit drops mouse events for unordered windows. Keep the non-key test
      // window fully transparent and below the desktop's other windows.
      window.alphaValue = 0
      window.isExcludedFromWindowsMenu = true
      window.orderBack(nil)
      defer { window.orderOut(nil) }
      @MainActor func send(_ kind: NSEvent.EventType, y: CGFloat) throws {
        let event = try XCTUnwrap(
          NSEvent.mouseEvent(
            with: kind, location: NSPoint(x: 70, y: view.bounds.height - y),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        NSApplication.shared.sendEvent(event)
      }
      try send(.leftMouseDown, y: 112)
      try send(.leftMouseUp, y: 112)
      try await Task.sleep(for: .milliseconds(380))
      XCTAssertTrue(ui.store.collapsed.contains(first))
      let end = try XCTUnwrap(ui.sidebarTargets[last]).midY
      try send(.leftMouseDown, y: 112)
      try send(.leftMouseDragged, y: 126)
      try send(.leftMouseDragged, y: end)
      try await Task.sleep(for: .milliseconds(330))
      XCTAssertEqual(try XCTUnwrap(ui.sidebarTargets[first]).midY, end, accuracy: 0.1)
      XCTAssertEqual(try XCTUnwrap(ui.sidebarTargets[last]).midY, end - 36, accuracy: 0.1)
      try send(.leftMouseUp, y: end)
      try await Task.sleep(for: .milliseconds(60))
      XCTAssertEqual(ui.store.botOrder.last, first.orderKey)
      XCTAssertTrue(ui.store.collapsed.contains(first))
    }
  }

  @MainActor
  func testStaleExitCannotCancelNextIconOrOrphanTheChild() async throws {
    let hover = RailHover()
    let first = RenderExamples.projects()[1].id
    let next = RenderExamples.project
    let box = CGRect(x: 8, y: 161, width: 40, height: 40)
    hover.enter(first, anchor: box.offsetBy(dx: 0, dy: 48), immediate: true)
    hover.enter(next, anchor: box)
    hover.leave(first)
    try await Task.sleep(for: .milliseconds(160))
    XCTAssertEqual(hover.group?.id, next)
    hover.groupPanel = CGRect(x: 60, y: 132, width: 248, height: 211)
    let button = CGRect(x: 268, y: 279, width: 20, height: 20)
    hover.enterBranch(RenderExamples.branch, anchor: button, immediate: true)
    hover.track(.init(x: 620, y: 400))
    hover.leaveBranch(RenderExamples.branch)
    hover.inside(false)
    try await Task.sleep(for: .milliseconds(175))
    XCTAssertEqual(hover.branch?.id, RenderExamples.branch)
    hover.cancelBranch()
    try await Task.sleep(for: .milliseconds(175))
    XCTAssertNil(hover.group)
    XCTAssertNil(hover.branch)
  }

  @MainActor
  func testLongRetainedCapKeepsQuickCreateAtTheRightEdge() async throws {
    let ui = try await RenderExamples.window(.projects)
    let branch = CompanionBranch(
      RenderExamples.branch, title: "feature/sidebar-a11y-and-very-long-branch",
      host: "a-long-remote-development-host", rail: 1, rows: [])
    let group = CompanionGroup(header: RenderExamples.projects()[0].header, branches: [branch])
    ui.store.snapshot = .init(projects: [group])
    let ticket = ui.store.retention.sidebarAction()
    let key = try XCTUnwrap(branch.id.groupKey)
    ui.store.retention.didClose(key, remaining: 0, action: ticket)
    ui.hover.enterBranch(branch.id, anchor: .init(x: 200, y: 132, width: 20, height: 20), immediate: true)
    try await withWindow(ui, .light, EmptyView()) { _ in
      XCTAssertEqual(ui.sidebarTargets[branch.id], CGRect(x: 40, y: 132, width: 188, height: 20))
      XCTAssertEqual(ui.anchors["worktreeAction"], CGRect(x: 200, y: 132, width: 20, height: 20))
      XCTAssertEqual(ui.hover.branchPanel.minX, 224)
      XCTAssertEqual(ui.store.retention.retained, key)
      ui.quickJump()
      XCTAssertNil(ui.store.retention.retained)
      XCTAssertNil(ui.hover.branch)
    }
  }

  @MainActor
  func testRailBotAndHostMenusUseTheirOwnWidth() async throws {
    for mode in [CompanionMode.bots, .term] {
      let ui = try await RenderExamples.window(mode, minimal: true)
      let group = try XCTUnwrap(ui.store.groups.first)
      ui.hover.enter(group.id, anchor: .init(x: 8, y: 161, width: 40, height: 40), immediate: true)
      try await withWindow(ui, .light, EmptyView()) { _ in
        XCTAssertEqual(ui.hover.groupPanel, CGRect(x: 60, y: 132, width: 224, height: 123))
        let row = try XCTUnwrap(ui.sidebarTargets[group.rows[0].id])
        XCTAssertEqual(row, CGRect(x: 72, y: 185, width: 200, height: 28))
        if mode == .term { XCTAssertNil(ui.anchors["status"]) }
      }
    }
  }

  @MainActor
  func testRetinaSidebars() async throws {
    let cases: [(String, CompanionMode, Bool)] = [
      ("bots", .bots, false), ("projects", .projects, false), ("terminal", .term, false),
      ("minimal", .bots, true), ("cascade", .projects, true)
    ]
    for (name, mode, minimal) in cases {
      for scheme in [ColorScheme.light, .dark] {
        let ui = try await RenderExamples.window(mode, minimal: minimal)
        let check: @MainActor (NSView) async throws -> Void = { view in
          let groups = ui.store.groups
          if minimal {
            let icon = try XCTUnwrap(ui.sidebarTargets[groups[0].id])
            XCTAssertEqual(icon, CGRect(x: 8, y: 161, width: 40, height: 40))
            XCTAssertEqual(ui.sidebarTargets.count, groups.count)
            if name == "cascade" {
              ui.hover.enter(groups[0].id, anchor: icon)
              try await Task.sleep(for: .milliseconds(525))
              XCTAssertEqual(ui.hover.groupPanel.minX, 60, accuracy: 0.1)
              XCTAssertEqual(ui.hover.groupPanel.minY, 132, accuracy: 0.1)
              XCTAssertEqual(ui.hover.groupPanel.width, 248, accuracy: 0.1)
              let branch = groups[0].branches[1]
              let cap = try XCTUnwrap(ui.sidebarTargets[branch.id])
              ui.hover.inside(true)
              ui.hover.enterBranch(
                branch.id, anchor: .init(x: cap.maxX - 28, y: cap.minY, width: 20, height: 20))
              try await Task.sleep(for: .milliseconds(525))
              XCTAssertEqual(ui.hover.branchPanel.minX, 316, accuracy: 0.1)
              XCTAssertEqual(ui.hover.branchPanel.width, 176, accuracy: 0.1)
              XCTAssertEqual(ui.hover.branch?.anchor, ui.anchors["worktreeAction"])
              XCTAssertLessThanOrEqual(ui.hover.branchPanel.maxY, CompanionLayout.height - 12)
            }
          } else {
            XCTAssertEqual(ui.anchors["sidebarAdd"]?.midY, 30)
            XCTAssertEqual(ui.anchors["avatar"]?.midX, 32)
            XCTAssertEqual(ui.anchors["sidebarRail"]?.minX, 32)
            XCTAssertEqual(ui.anchors["groupAction"]?.midX, 210)
            XCTAssertEqual(ui.anchors["status"]?.midX, mode == .term ? nil : 210)
            for group in groups {
              XCTAssertEqual(ui.sidebarTargets[group.id]?.size, CGSize(width: 216, height: 32))
              for row in group.leaves {
                let frame = try XCTUnwrap(ui.sidebarTargets[row.id])
                XCTAssertEqual(frame.minX, 40)
                XCTAssertEqual(frame.size, CGSize(width: 188, height: 28))
              }
            }
            if mode == .projects {
              XCTAssertEqual(ui.sidebarTargets[groups[0].branches[1].id]?.minY, 250)
              XCTAssertEqual(ui.sidebarTargets[groups[1].id]?.minY, 338)
            }
          }
          try Self.capture(view, name: name, scheme: scheme)
        }
        if mode == .term {
          try await withWindow(ui, scheme, RenderExamples.terminalContent(), check)
        } else {
          try await withWindow(ui, scheme, RenderExamples.chatContent(mode), check)
        }
      }
    }
  }

  @MainActor
  private func withWindow<Content: View>(
    _ ui: CompanionUI, _ scheme: ColorScheme, _ content: Content,
    _ check: @MainActor (NSView) async throws -> Void
  ) async throws {
    _ = NSApplication.shared
    let root = CompanionFrame(ui: ui) { content }
      .environment(\.colorScheme, scheme)
      .environment(\.allowsRuntimeRequests, false)
      .environment(\.agentChoices, ["claude", "codex"])
      .environment(\.locale, Locale(identifier: "en_US"))
    let bounds = CGRect(origin: .zero, size: ui.companion.size)
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(110))
    host.layoutSubtreeIfNeeded()
    try await check(host)
  }

  @MainActor
  private static func capture(_ view: NSView, name: String, scheme: ColorScheme) throws {
    guard let path = ProcessInfo.processInfo.environment["FORCAS_SIDEBAR_RENDER_DIR"] else { return }
    let size = view.bounds.size
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = size
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try data.write(
      to: directory.appending(path: name + (scheme == .dark ? "-dark.png" : "-light.png")), options: .atomic)
  }
}
