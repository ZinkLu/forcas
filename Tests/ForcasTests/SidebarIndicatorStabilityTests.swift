import AppKit
import ForcasChatUI
import OrcaProtocol
import QuartzCore
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

final class SidebarIndicatorStabilityTests: XCTestCase {
  func testModeStripRowLayoutWidthsAreContinuousAndPreserveDefaultProportions() {
    let ideals: [CGFloat] = [42, 61, 45]
    // Default expanded sidebar (240 pt): 240 - 24 outer - 8 inner - 8 gaps = 200 pt available.
    let defaultFrames = ModeStripRowLayout.segmentFrames(
      ideals: ideals, bounds: CGRect(x: 0, y: 0, width: 208, height: 24), spacing: 4)
    XCTAssertEqual(defaultFrames.count, 3)
    XCTAssertEqual(defaultFrames[0], CGRect(x: 0, y: 0, width: 64, height: 24))
    XCTAssertEqual(defaultFrames[1], CGRect(x: 68, y: 0, width: 72, height: 24))
    XCTAssertEqual(defaultFrames[2], CGRect(x: 144, y: 0, width: 64, height: 24))

    // Sweep available width 1 pt at a time across narrow compact to wide expanded sidebars.
    // Widths must stay monotonic and C0-continuous with no sudden jumps at threshold crossings.
    var previous = ModeStripRowLayout.segmentWidths(ideals: ideals, available: 120)
    for available in stride(from: CGFloat(121), through: CGFloat(340), by: 1) {
      let current = ModeStripRowLayout.segmentWidths(ideals: ideals, available: available)
      XCTAssertEqual(current.reduce(0, +), available, accuracy: 0.001)
      for index in ideals.indices {
        let delta = current[index] - previous[index]
        XCTAssertGreaterThanOrEqual(
          delta, -0.001, "segment \(index) shrank as available grew to \(available)")
        XCTAssertLessThanOrEqual(
          delta, 1.001, "segment \(index) jumped by \(delta) at available=\(available)")
      }
      previous = current
    }

    // Rendered frames must tile contiguously across the full track width with exact spacing.
    for totalWidth in [CGFloat(158), 163, 180, 188, 208, 328] {
      let spacing: CGFloat = totalWidth < 185 ? 2 : 4
      let bounds = CGRect(x: 0, y: 0, width: totalWidth, height: 24)
      let frames = ModeStripRowLayout.segmentFrames(ideals: ideals, bounds: bounds, spacing: spacing)
      XCTAssertEqual(frames.first?.minX, 0)
      XCTAssertEqual(frames.last?.maxX, totalWidth)
      for idx in 0..<(frames.count - 1) {
        XCTAssertEqual(frames[idx + 1].minX - frames[idx].maxX, spacing, accuracy: 0.001)
      }
    }
  }

  @MainActor
  func testStandardSidebarModeSwitchKeepsSingleThumbAndInvariantSegmentsAcrossResize() async throws {
    _ = NSApplication.shared
    let ui = try await RenderExamples.window(.bots, minimal: false)
    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    controller.panel.alphaValue = 0
    controller.panel.ignoresMouseEvents = true
    controller.panel.orderBack(nil)
    let host = controller.host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(160))

    func modeThumbs(visibleOnly: Bool) -> [(rect: CGRect, opacity: Float, scale: CGFloat)] {
      guard let root = host.layer else { return [] }
      var found: [(CGRect, Float, CGFloat)] = []
      func walk(_ layer: CALayer, visible: Bool) {
        let isVis = visible && !layer.isHidden && layer.opacity > 0.001
        let rect = root.convert(layer.bounds, from: layer)
        if !visibleOnly || isVis, rect.minY >= 46, rect.maxY <= 86, rect.minX < 360,
          rect.width >= 30, rect.width < 130, layer.backgroundColor != nil
        {
          let scale = hypot(layer.transform.m11, layer.transform.m12)
          found.append((rect, layer.opacity, scale))
        }
        for sub in layer.sublayers ?? [] { walk(sub, visible: isVis) }
      }
      walk(root, visible: true)
      return found
    }

    // Switching through all 3 modes (including rapid reversal mid-flight) must never duplicate
    // safeAreaBar pockets or spawn multiple overlapping/scaled matchedGeometryEffect capsules.
    XCTAssertEqual(modeThumbs(visibleOnly: false).count, 1)
    let initial = try XCTUnwrap(modeThumbs(visibleOnly: true).first)
    XCTAssertEqual(initial.rect, CGRect(x: 16, y: 52, width: 64, height: 24))

    ui.store.mode = .projects
    try await Task.sleep(for: .milliseconds(80))
    let midProjects = modeThumbs(visibleOnly: false)
    XCTAssertEqual(midProjects.count, 1, "safeAreaBar must not duplicate ModeStrip on first switch")
    XCTAssertEqual(midProjects[0].opacity, 1, accuracy: 0.001)
    XCTAssertEqual(midProjects[0].scale, 1, accuracy: 0.001)
    XCTAssertEqual(midProjects[0].rect.minY, 52, accuracy: 0.5)
    XCTAssertGreaterThan(midProjects[0].rect.minX, 16)
    XCTAssertLessThan(midProjects[0].rect.minX, 84)

    ui.store.mode = .term
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(modeThumbs(visibleOnly: false).count, 1)

    // Rapid switch back to Bots mid-spring.
    ui.store.mode = .bots
    for _ in 0..<4 {
      try await Task.sleep(for: .milliseconds(50))
      let active = modeThumbs(visibleOnly: false)
      XCTAssertEqual(active.count, 1)
      XCTAssertEqual(active[0].opacity, 1, accuracy: 0.001)
      XCTAssertEqual(active[0].scale, 1, accuracy: 0.001)
      XCTAssertEqual(active[0].rect.minY, 52, accuracy: 0.5)
    }
    try await Task.sleep(for: .milliseconds(160))
    XCTAssertEqual(modeThumbs(visibleOnly: true).first?.rect, CGRect(x: 16, y: 52, width: 64, height: 24))

    // Resize sidebar after switching modes; anchors and narrow-width segment boundaries stay exact.
    let frame = controller.panel.frame
    for (width, expectedMinX, expectedGap) in [(CGFloat(220), CGFloat(12), CGFloat(4)), (185, 8, 2)] {
      controller.beginDividerDrag(.left, at: CGPoint(x: frame.minX + ui.companion.leading, y: frame.midY))
      controller.updateDividerDrag(to: CGPoint(x: frame.minX + width, y: frame.midY))
      controller.endDividerDrag()
      try await Task.sleep(for: .milliseconds(60))
      host.layoutSubtreeIfNeeded()
      XCTAssertEqual(ui.anchors["modes"]?.minX ?? -1, expectedMinX, accuracy: 0.5)

      var settled: [CompanionMode: CGRect] = [:]
      for mode in CompanionMode.allCases {
        ui.store.mode = mode
        try await Task.sleep(for: .milliseconds(320))
        host.layoutSubtreeIfNeeded()
        let thumbs = modeThumbs(visibleOnly: false)
        XCTAssertEqual(thumbs.count, 1)
        settled[mode] = thumbs[0].rect
      }
      let bots = try XCTUnwrap(settled[.bots])
      let projects = try XCTUnwrap(settled[.projects])
      let term = try XCTUnwrap(settled[.term])
      // Exact segment tiling proves boundaries did not shift when switching active font weight.
      XCTAssertEqual(projects.minX - bots.maxX, expectedGap, accuracy: 0.5)
      XCTAssertEqual(term.minX - projects.maxX, expectedGap, accuracy: 0.5)
    }
  }

  @MainActor
  func testMinimalSidebarModeStripKeepsSingleVerticalThumbAcrossSwitches() async throws {
    _ = NSApplication.shared
    let ui = try await RenderExamples.window(.bots, minimal: true)
    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    controller.panel.alphaValue = 0
    controller.panel.ignoresMouseEvents = true
    controller.panel.orderBack(nil)
    let host = controller.host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(160))

    XCTAssertEqual(ui.anchors["modes"], CGRect(x: 4, y: 56, width: 28, height: 84))

    func railThumbs() -> [(rect: CGRect, opacity: Float, scale: CGFloat)] {
      guard let root = host.layer else { return [] }
      var found: [(CGRect, Float, CGFloat)] = []
      func walk(_ layer: CALayer, visible: Bool) {
        let isVis = visible && !layer.isHidden && layer.opacity > 0.001
        let rect = root.convert(layer.bounds, from: layer)
        if isVis, rect.minX < 40, rect.minY >= 52, rect.maxY <= 144,
          rect.width >= 20, rect.width <= 28, rect.height >= 20, rect.height <= 28,
          layer.backgroundColor != nil
        {
          let scale = hypot(layer.transform.m11, layer.transform.m12)
          found.append((rect, layer.opacity, scale))
        }
        for sub in layer.sublayers ?? [] { walk(sub, visible: isVis) }
      }
      walk(root, visible: true)
      return found
    }

    let expectedY: [(CompanionMode, CGFloat)] = [(.bots, 58), (.projects, 86), (.term, 114), (.bots, 58)]
    for (mode, targetY) in expectedY {
      ui.store.mode = mode
      for _ in 0..<4 {
        try await Task.sleep(for: .milliseconds(50))
        let active = railThumbs()
        XCTAssertEqual(active.count, 1)
        XCTAssertEqual(active[0].opacity, 1, accuracy: 0.001)
        XCTAssertEqual(active[0].scale, 1, accuracy: 0.001)
        XCTAssertEqual(active[0].rect.minX, 6, accuracy: 0.5)
        XCTAssertEqual(active[0].rect.width, 24, accuracy: 0.5)
        XCTAssertEqual(active[0].rect.height, 24, accuracy: 0.5)
      }
      try await Task.sleep(for: .milliseconds(160))
      let settled = try XCTUnwrap(railThumbs().first)
      XCTAssertEqual(settled.rect, CGRect(x: 6, y: targetY, width: 24, height: 24))
    }
  }

  @MainActor
  func testWorkingRingTracksRowGeometryImmediatelyWithoutLagOrDrift() async throws {
    _ = NSApplication.shared
    let ui = try await RenderExamples.window(.bots, minimal: false)
    let origBots = ui.store.snapshot.bots
    let bot0 = CompanionGroup(
      header: .init(origBots[0].id, title: "Alpha", icon: origBots[0].header.icon, activity: .idle),
      main: origBots[0].main,
      rows: [
        CompanionRow(
          .bot(source: "desktop", bot: "forcass", chat: "c1"), title: "Chat 1",
          icon: .asset("claude"), activity: .idle)
      ])
    let bot1 = CompanionGroup(
      header: .init(origBots[1].id, title: "Beta", icon: origBots[1].header.icon, activity: .working),
      main: origBots[1].main,
      rows: [
        CompanionRow(
          .bot(source: "desktop", bot: "firebuddy", chat: "w1"), title: "Running chat",
          icon: .asset("codex"), activity: .working)
      ])
    ui.store.snapshot = CompanionSnapshot(
      bots: [bot0, bot1], projects: ui.store.snapshot.projects,
      terminals: ui.store.snapshot.terminals, hosts: ui.store.snapshot.hosts)

    let controller = try XCTUnwrap(IslandWindowController(ui: ui))
    defer { controller.stop() }
    controller.panel.alphaValue = 0
    controller.panel.ignoresMouseEvents = true
    controller.panel.orderBack(nil)
    let host = controller.host
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(200))

    func workingRings() -> [(midX: CGFloat, midY: CGFloat, opacity: Float)] {
      guard let root = host.layer else { return [] }
      var rings: [(CGFloat, CGFloat, Float)] = []
      func walk(_ layer: CALayer) {
        let rect = root.convert(layer.bounds, from: layer)
        if rect.minX < 360, rect.minY > 85, rect.minY < 580,
          rect.width >= 6.5, rect.width <= 8.5, abs(rect.width - rect.height) < 0.25
        {
          rings.append((rect.midX, rect.midY, layer.opacity))
        }
        for sub in layer.sublayers ?? [] { walk(sub) }
      }
      walk(root)
      return rings.sorted { $0.1 < $1.1 }
    }

    // 1. Live sidebar divider resize (240 -> 300 -> 185 -> 240):
    // Working ring in SidebarLeaf must track its row's trailing slot immediately on every width
    // rather than drifting across the sidebar over the 0.75s breathing period.
    let frame = controller.panel.frame
    var opacities: [Float] = []
    for width: CGFloat in [300, 185, 240] {
      controller.beginDividerDrag(.left, at: CGPoint(x: frame.minX + ui.companion.leading, y: frame.midY))
      controller.updateDividerDrag(to: CGPoint(x: frame.minX + width, y: frame.midY))
      controller.endDividerDrag()
      try await Task.sleep(for: .milliseconds(50))
      host.layoutSubtreeIfNeeded()
      let botFrame = try XCTUnwrap(ui.sidebarTargets[bot1.id])
      let leafFrame = try XCTUnwrap(ui.sidebarTargets[bot1.rows[0].id])
      let rings = workingRings()
      XCTAssertEqual(rings.count, 2, "expected exact 2 Working rings at width=\(width)")
      guard rings.count == 2 else { return }
      // Bot avatar ring sits 2 pt inside avatar's bottom-right corner (minX+8+18, minY+6+18).
      XCTAssertEqual(rings[0].midX, botFrame.minX + 26, accuracy: 0.5)
      XCTAssertEqual(rings[0].midY, botFrame.minY + 24, accuracy: 0.5)
      // Leaf trailing slot is 24 pt wide with 4 pt trailing padding -> center is maxX - 16.
      XCTAssertEqual(rings[1].midX, leafFrame.maxX - 16, accuracy: 0.5)
      XCTAssertEqual(rings[1].midY, leafFrame.midY, accuracy: 0.5)
      opacities.append(rings[1].opacity)
    }

    // 2. Snapshot update inserting rows above the working Bot: rings follow immediately.
    let expandedBot0 = CompanionGroup(
      header: bot0.header, main: bot0.main,
      rows: bot0.rows
        + (2...4).map { i in
          CompanionRow(
            .bot(source: "desktop", bot: "forcass", chat: "c\(i)"), title: "Chat \(i)",
            icon: .asset("claude"), activity: .idle)
        })
    ui.store.snapshot = CompanionSnapshot(
      bots: [expandedBot0, bot1], projects: ui.store.snapshot.projects,
      terminals: ui.store.snapshot.terminals, hosts: ui.store.snapshot.hosts)
    try await Task.sleep(for: .milliseconds(50))
    host.layoutSubtreeIfNeeded()
    let shiftedBot = try XCTUnwrap(ui.sidebarTargets[bot1.id])
    let shiftedLeaf = try XCTUnwrap(ui.sidebarTargets[bot1.rows[0].id])
    let shiftedRings = workingRings()
    XCTAssertEqual(shiftedRings.count, 2)
    XCTAssertEqual(shiftedRings[0].midY, shiftedBot.minY + 24, accuracy: 0.5)
    XCTAssertEqual(shiftedRings[1].midX, shiftedLeaf.maxX - 16, accuracy: 0.5)
    XCTAssertEqual(shiftedRings[1].midY, shiftedLeaf.midY, accuracy: 0.5)

    // 3. Verify breathing animation is actively running (opacity varies over time).
    for _ in 0..<6 {
      try await Task.sleep(for: .milliseconds(70))
      if let op = workingRings().last?.opacity { opacities.append(op) }
    }
    let minOp = try XCTUnwrap(opacities.min())
    let maxOp = try XCTUnwrap(opacities.max())
    XCTAssertGreaterThan(maxOp - minOp, 0.12, "Working ring should continue breathing smoothly")
  }

  @MainActor
  func testBotGroupUnreadDotDoesNotShiftHorizontallyOnHover() async throws {
    _ = NSApplication.shared
    let ui = try await RenderExamples.window(.bots, minimal: false)
    let first = ui.store.snapshot.bots[0]
    let unreadBot = CompanionGroup(
      header: .init(first.id, title: "UnreadBot", icon: first.header.icon, activity: .unread),
      main: first.main, rows: [])
    ui.store.snapshot = CompanionSnapshot(
      bots: [unreadBot], projects: ui.store.snapshot.projects,
      terminals: ui.store.snapshot.terminals, hosts: ui.store.snapshot.hosts)

    try await withWindow(ui, .light, EmptyView()) { view in
      let window = try XCTUnwrap(view.window)
      window.alphaValue = 0
      window.isExcludedFromWindowsMenu = true
      window.orderBack(nil)
      defer { window.orderOut(nil) }

      @MainActor func findUnreadDots() -> [CGRect] {
        guard let root = view.layer else { return [] }
        var dots: [CGRect] = []
        func walk(_ layer: CALayer, visible: Bool) {
          let isVis = visible && !layer.isHidden && layer.opacity > 0.01
          let rect = root.convert(layer.bounds, from: layer)
          if isVis, rect.minX > 100, rect.minX < 228, rect.minY >= 90, rect.maxY <= 122,
            abs(rect.width - 4.5) < 0.6, abs(rect.height - 4.5) < 0.6
          {
            dots.append(rect)
          }
          for sub in layer.sublayers ?? [] { walk(sub, visible: isVis) }
        }
        walk(root, visible: true)
        return dots
      }

      let row = try XCTUnwrap(ui.sidebarTargets[unreadBot.id])
      let idleDots = findUnreadDots()
      XCTAssertEqual(idleDots.count, 1)
      let idleDotX = idleDots[0].midX
      // Sits directly to the left of the 24 pt LaunchButton (4 pt trailing + 24 pt button + 4 pt gap + 4 pt half-dot).
      XCTAssertEqual(idleDotX, row.maxX - 36, accuracy: 1.5)

      // Move pointer over the Bot row: hover replaces the unread dot with More instead of shoving it left.
      let hoverEvent = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: .mouseMoved,
          location: NSPoint(x: row.midX, y: view.bounds.height - row.midY),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
      NSApplication.shared.sendEvent(hoverEvent)
      try await Task.sleep(for: .milliseconds(80))
      view.layoutSubtreeIfNeeded()
      let hoveredDots = findUnreadDots()
      if let dot = hoveredDots.first {
        // If AppKit did not dispatch hover to the hidden window, the dot must at least never shift left.
        XCTAssertEqual(dot.midX, idleDotX, accuracy: 0.5)
      }
    }
  }

  @MainActor
  func testSegmentsSwitchesCleanlyBetweenSelectionsAndNil() async throws {
    _ = NSApplication.shared
    final class Model: ObservableObject {
      @Published var selected: String? = "Agent"
    }
    struct Host: View {
      @ObservedObject var model: Model
      var body: some View {
        Segments(values: ["Agent", "Terminal"], selection: model.selected, title: { $0 }) {
          model.selected = $0
        }
        .frame(width: 240)
        .padding(16)
      }
    }

    let model = Model()
    let bounds = CGRect(x: 0, y: 0, width: 272, height: 64)
    let host = NSHostingView(rootView: Host(model: model).environment(\.colorScheme, .light))
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.contentView = host
    host.frame = bounds
    window.orderBack(nil)
    defer {
      window.orderOut(nil)
      window.contentView = nil
      window.close()
    }

    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    let initialBounds = host.fittingSize
    XCTAssertEqual(initialBounds.width, 272, accuracy: 0.5)
    XCTAssertEqual(initialBounds.height, 64, accuracy: 0.5)

    for next in [Optional("Terminal"), nil, Optional("Agent"), Optional("Terminal")] {
      model.selected = next
      try await Task.sleep(for: .milliseconds(80))
      host.layoutSubtreeIfNeeded()
      XCTAssertEqual(host.fittingSize, initialBounds)
    }
  }
}
