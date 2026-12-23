import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

final class IndicatorsAndShellPolishTests: XCTestCase {
  private let laptop = DisplayGeometry(
    frame: .init(x: 0, y: 0, width: 1512, height: 982),
    visible: .init(x: 0, y: 60, width: 1512, height: 890), scale: 2, safeTop: 32,
    leftArea: .init(x: 0, y: 950, width: 700, height: 32),
    rightArea: .init(x: 812, y: 950, width: 700, height: 32))
  private let monitor = DisplayGeometry(
    frame: .init(x: -1920, y: 200, width: 1920, height: 1080),
    visible: .init(x: -1920, y: 240, width: 1920, height: 1016), scale: 1)

  func testPointSizesAndNativeFontCascade() {
    XCTAssertEqual(CompanionType.allCases.map(\.rawValue), [10, 11, 12, 13, 14, 16])
    for token in CompanionType.allCases {
      XCTAssertEqual(token.regular, .system(size: token.rawValue, weight: .regular).monospacedDigit())
      XCTAssertEqual(token.medium, .system(size: token.rawValue, weight: .medium).monospacedDigit())
      XCTAssertEqual(token.mono, .system(size: token.rawValue, weight: .regular, design: .monospaced))
    }
  }

  func testResizeKeepsAnchorAndInterpolatesRealColumnsAt60And120Hz() throws {
    let layouts: [CompanionLayout] = [
      .init(minimal: false, files: false), .init(minimal: true, files: false),
      .init(minimal: false, files: true), .init(minimal: true, files: true)
    ]
    for screen in [laptop, monitor] {
      let anchor = CGPoint(x: screen.visible.midX + 44, y: screen.visible.maxY - 20)
      let poses = layouts.map { layout in
        IslandPose.expanded(
          screen.companion(minimal: layout.minimal, files: layout.files, anchor: anchor), layout: layout)
      }
      for start in poses {
        for end in poses where end != start {
          let motion = IslandTransition(from: start, to: end, began: 0, velocity: 0, display: screen)
          XCTAssertEqual(motion.pose(at: 0), start)
          let middle = try XCTUnwrap(motion.pose(at: 0.05))
          XCTAssertNotEqual(middle.frame.width, end.frame.width)
          for hz in [60, 120] {
            for tick in 0..<hz {
              guard let pose = motion.pose(at: Double(tick) / Double(hz)) else { break }
              XCTAssertTrue(motion.canvas.contains(pose.frame))
              XCTAssertEqual(pose.frame.midX, anchor.x, accuracy: 0.5 / screen.scale)
              XCTAssertEqual(pose.frame.maxY, anchor.y)
              let viewport = try XCTUnwrap(pose.viewport)
              XCTAssertEqual(viewport.size, pose.frame.size)
              XCTAssertTrue((0...1).contains(viewport.railOpacity))
              XCTAssertTrue((0...208).contains(viewport.drawer))
              XCTAssertGreaterThan(viewport.size.width - viewport.leading - viewport.drawer, 610)
            }
          }
          let reversal = IslandTransition(from: middle, to: start, began: 3, velocity: 0, display: screen)
          XCTAssertEqual(reversal.pose(at: 3), middle)
        }
      }
    }
  }

  @MainActor
  func testDockingPreviewAndContinuousBreakawayAcrossDisplays() throws {
    let profile = IndicatorProfile(try indicator(needs: 0, quota: true).store)
    let dock = IslandPose.indicator(profile.rect(on: laptop))
    let start = CGPoint(x: dock.frame.minX + 35, y: dock.frame.midY)
    func pull(_ distance: CGFloat) -> IslandDragSample {
      .init(
        initial: dock, docked: true, start: start, pointer: .init(x: start.x, y: start.y - distance),
        velocity: .zero, display: laptop, profile: profile, reduceMotion: false)
    }
    XCTAssertFalse(pull(31).detached)
    XCTAssertEqual(pull(31).target, dock)
    XCTAssertEqual(pull(31).pose.frame.width, pull(32).pose.frame.width)
    XCTAssertLessThan(abs(pull(31).pose.frame.midY - pull(32).pose.frame.midY), 1)
    XCTAssertNil(pull(33).target)
    XCTAssertTrue((0.01...0.99).contains(pull(55).pose.notch))
    XCTAssertEqual(pull(120).pose.frame.size, CGSize(width: 336, height: 156))
    XCTAssertEqual(pull(84).release, .returnToNotch)
    XCTAssertEqual(pull(84.5).release, .openWindow)
    XCTAssertEqual(pull(32).release, .returnToNotch)
    XCTAssertEqual(pull(55).release, .returnToNotch)
    for initial in [pull(120).pose, .expanded(laptop.companion(minimal: false, files: false))] {
      let origin = CGPoint(x: initial.frame.midX, y: initial.frame.maxY - 12)
      func approach(_ point: CGPoint, velocity: CGPoint = .zero) throws -> IslandDragSample {
        let display = try XCTUnwrap(MagneticSnapEngine.screen(at: point, on: [laptop, monitor]))
        return IslandDragSample(
          initial: initial, docked: false, start: origin, pointer: point, velocity: velocity,
          display: display, profile: profile, reduceMotion: false)
      }
      let camera = try approach(.init(x: 760, y: 980))
      XCTAssertEqual(camera.target, dock)
      XCTAssertGreaterThan(camera.pose.notch, 0)
      XCTAssertGreaterThan(camera.attraction, try approach(.init(x: 760, y: 930)).attraction)
      XCTAssertNil(try approach(.init(x: 760, y: 978), velocity: .init(x: 0, y: -600)).target)
      let external = try XCTUnwrap(approach(.init(x: -1880, y: 1270)).target)
      XCTAssertEqual(external.frame.maxY, monitor.frame.maxY)
      XCTAssertEqual(external.frame.midX, monitor.frame.midX)
      XCTAssertEqual(try approach(.init(x: 180, y: 980)).target?.frame.maxY, laptop.frame.maxY)
    }
  }

  @MainActor
  func testTickerHonorsPauseAndChangesInPinOrder() {
    let ids = ["one", "two", "three"]
    let cycle = SubscriptionTicker.Cycle(ids: ids, paused: false)
    XCTAssertEqual(cycle.next(after: nil), "two")
    XCTAssertEqual(cycle.next(after: "three"), "one")
    XCTAssertEqual(SubscriptionTicker.Cycle(ids: ids, paused: true).next(after: "two"), "two")
    XCTAssertEqual(SubscriptionTicker.Cycle(ids: ids.reversed(), paused: false).next(after: "two"), "one")
    XCTAssertNil(SubscriptionTicker.Cycle(ids: [], paused: false).next(after: nil))
    XCTAssertEqual(SubscriptionTicker.slotWidth(percentages: [84, 68]), 43)
    XCTAssertEqual(SubscriptionTicker.slotWidth(percentages: [68, 100]), 50)
    XCTAssertEqual(SubscriptionTicker.slotWidth(percentages: [100, 68]), 50)
  }

  @MainActor
  func testDismissalLeavesUnownedKeysAndIMEAlone() throws {
    let ui = try indicator(needs: 2, quota: false)
    XCTAssertFalse(ui.routeKey(53, composing: false))
    ui.toggle(.subscriptions, from: .init(x: 600, y: 16, width: 52, height: 28))
    ui.overlayFrame = .init(x: 440, y: 52, width: 376, height: 300)
    ui.dismissOutside(.init(x: 512, y: 200))
    ui.dismissOutside(.init(x: 620, y: 34))
    XCTAssertEqual(ui.overlay, .subscriptions)
    ui.dismissOutside(.init(x: 705, y: 34))
    XCTAssertNil(ui.overlay)
    ui.toggle(.ports)
    XCTAssertFalse(ui.routeKey(53, composing: true))
    XCTAssertEqual(ui.overlay, .ports)
    ui.show(.quickJump)
    var steps = 0
    ui.onNavigate = { steps += $0 }
    XCTAssertFalse(ui.routeKey(125, composing: true))
    XCTAssertTrue(ui.routeKey(125, composing: false))
    XCTAssertEqual(steps, 1)
    XCTAssertTrue(ui.routeKey(53, composing: false))
    XCTAssertNil(ui.onNavigate)
    XCTAssertFalse(ui.routeKey(126, composing: false))
    ui.launch(.add(.term), beside: .init(x: 160, y: 10, width: 68, height: 24))
    XCTAssertTrue(ui.hover.isLocked)
    ui.resignKey()
    XCTAssertNil(ui.hover.launch)
    ui.show(.addBot)
    ui.choices.open("Agent", at: .init(x: 320, y: 268, width: 288, height: 28)) { [] }
    ui.choices.frame = .init(x: 260, y: 300, width: 280, height: 144)
    ui.dismissOutside(.init(x: 304, y: 340))
    XCTAssertEqual(ui.choices.active, "Agent")
    XCTAssertTrue(ui.routeKey(53, composing: false))
    XCTAssertNil(ui.choices.active)
    XCTAssertEqual(ui.overlay, .addBot)
    ui.choices.open("Host", at: .init(x: 320, y: 196, width: 288, height: 28)) { [] }
    ui.dismissOutside(.init(x: 100, y: 500))
    XCTAssertNil(ui.choices.active)
    ui.show(.discard)
    ui.resignKey()
    XCTAssertEqual(ui.overlay, .discard)
  }

  @MainActor
  func testEscapeOwnersCloseTheirMenuBeforeThePresentation() throws {
    let ui = try indicator(needs: 2, quota: false)
    var menuOpen = true
    let closeMenu: @MainActor () -> Bool = {
      guard menuOpen else { return false }
      menuOpen = false
      return true
    }
    var minimized = false
    ui.onMinimize = { minimized = true }
    // A focused file search owns Escape without any presentation around it.
    ui.onEscape = closeMenu
    XCTAssertFalse(ui.routeKey(53, composing: true))
    XCTAssertTrue(menuOpen)
    XCTAssertTrue(ui.routeKey(53, composing: false))
    XCTAssertFalse(menuOpen)
    XCTAssertFalse(ui.routeKey(125, composing: false))
    // With nothing left to close, Escape passes on and never folds the island.
    XCTAssertFalse(ui.routeKey(53, composing: false))
    // Inside a presentation, Escape closes the open menu first and the presentation second.
    ui.show(.addBot)
    XCTAssertNil(ui.onEscape)
    menuOpen = true
    ui.onEscape = closeMenu
    XCTAssertTrue(ui.routeKey(53, composing: false))
    XCTAssertFalse(menuOpen)
    XCTAssertEqual(ui.overlay, .addBot)
    XCTAssertTrue(ui.routeKey(53, composing: false))
    XCTAssertNil(ui.overlay)
    XCTAssertNil(ui.onEscape)
    XCTAssertFalse(minimized)
  }

  @MainActor
  private func indicator(needs: Int, quota: Bool, full: Bool = false) throws -> CompanionUI {
    let bot = needs > 0 ? "firebuddy" : "forcass"
    let id = CompanionTarget.bot(source: "desktop", bot: bot, chat: nil)
    let group = CompanionGroup(
      header: .init(id, title: bot, icon: .asset("bot"), activity: needs > 0 ? .needsYou : .working))
    let agent = CompanionRow(
      RenderExamples.agent, title: "Review", icon: .asset(needs > 0 ? "codex" : "claude"),
      activity: needs > 0 ? .working : .unread, updated: 10)
    let other = ["a", "b"].map { id in
      CompanionRow(
        .worktree(source: "desktop", key: RenderExamples.main, tab: .chat(id)), title: id,
        icon: .asset("claude"), activity: .unread)
    }
    let project = CompanionGroup(
      header: .init(RenderExamples.project, title: "Forcas", icon: .asset("repo")),
      branches: [
        .init(RenderExamples.branch, title: "main", host: "Local", rail: 0, rows: other + [agent])
      ])
    let snapshot = CompanionSnapshot(
      bots: [group], projects: [project], terminals: RenderExamples.terminals(), waiting: [id: needs])
    var usage = try RenderExamples.quotas()
    if full {
      let value: JSONValue = [
        "status": "ok", "account": ["email": "test@preview.invalid"],
        "rateLimits": [
          "provider": "codex", "status": "ok", "session": ["usedPercent": 100, "windowMinutes": 300]
        ]
      ]
      let account = try XCTUnwrap(OrcaAccountUsage.parse(value)?.first)
      usage.append(.init(id: "mock", label: "Local", accounts: [account]))
    }
    let store = CompanionStore(preferences: WindowPreferences(), preview: snapshot, initialUsage: usage)
    for item in store.subscriptions.entries.prefix(2) { store.subscriptions.togglePin(item.id) }
    store.subscriptions.showInPill = quota
    XCTAssertEqual(store.snapshot.indicator.agent?.id, RenderExamples.agent)
    XCTAssertEqual(store.snapshot.indicator.waitingCount, needs)
    XCTAssertEqual(store.snapshot.indicator.finished.count, needs == 0 ? 3 : 2)
    return .init(store: store)
  }

  @MainActor
  func testRetinaIndicatorAndShellSurfaces() async throws {
    _ = NSApplication.shared
    let idle = CompanionUI(store: CompanionStore(preferences: WindowPreferences(), preview: .init()))
    let states: [(String, CompanionUI, CGFloat)] = [
      ("idle", idle, 72), ("working", RenderExamples.indicator(.working), 104),
      ("done", try indicator(needs: 0, quota: false), 112),
      ("needs", try indicator(needs: 2, quota: false), 120),
      ("quota", try indicator(needs: 0, quota: true), 144),
      ("quota-full", try indicator(needs: 0, quota: true, full: true), 144),
      ("quota-needs", try indicator(needs: 3, quota: true), 120)
    ]
    for (name, ui, width) in states {
      let profile = IndicatorProfile(ui.store)
      for screen in [laptop, monitor] {
        let rect = profile.rect(on: screen)
        XCTAssertEqual(rect.width, width)
        let pose = IslandPose.indicator(rect)
        let view = PanelCanvas(state: CanvasState(pose), files: ui.store.files, ui: ui)
        for scheme in [ColorScheme.light, .dark] {
          let pixels = try await render(
            view, rect.size, scheme, (screen == monitor ? "external-" : "notch-") + name)
          XCTAssertEqual(pixels.colorAt(x: 0, y: pixels.pixelsHigh - 1)?.alphaComponent, 0)
          let interior = try XCTUnwrap(pixels.colorAt(x: pixels.pixelsWide / 2, y: 10))
          XCTAssertGreaterThan(interior.alphaComponent, 0.1)
        }
      }
    }
    for (name, minimal, files) in [("bots", false, false), ("minimal", true, false), ("drawer", false, true)]
    {
      let mode: CompanionMode = files ? .projects : .bots
      let ui = try await RenderExamples.window(mode, minimal: minimal)
      if files {
        ui.store.showingFiles = true
        await ui.store.files.bind(.init(transport: ShellFiles(), host: "preview", root: "/Forcas"))
      }
      let content = try RenderExamples.chatContent(mode)
      let view = CompanionFrame(ui: ui) { content }
      for scheme in [ColorScheme.light, .dark] {
        _ = try await render(view, ui.companion.size, scheme, name)
        XCTAssertEqual(ui.anchors["traffic"]?.minY, 12)
        if files { XCTAssertEqual(ui.anchors["drawer"]?.maxX, 1080) }
      }
    }
  }

  @MainActor
  func testTransparentAnimatedCanvasMatchesVisibleShape() async throws {
    let ui = try indicator(needs: 0, quota: true)
    let profile = IndicatorProfile(ui.store)
    let expanded = IslandPose.expanded(laptop.companion(minimal: false, files: false), layout: ui.companion)
    for screen in [laptop, monitor] {
      let folded = IslandPose.indicator(profile.rect(on: screen))
      let motion = IslandTransition(from: folded, to: expanded, began: 0, velocity: 1, display: laptop)
      for time in [0.035, 0.095] {
        let pose = try XCTUnwrap(motion.pose(at: time))
        let state = CanvasState(folded)
        state.sample = .init(pose: pose, canvas: motion.canvas, transition: true, includesCompanion: true)
        let image = try await render(
          PanelCanvas(state: state, files: ui.store.files, ui: ui), motion.canvas.size, .light)
        let rect = pose.local(in: motion.canvas)
        func alpha(_ x: CGFloat, _ y: CGFloat) throws -> CGFloat {
          try XCTUnwrap(image.colorAt(x: Int(2 * x), y: Int(2 * y))).alphaComponent
        }
        XCTAssertEqual(try alpha(rect.minX - 2, rect.midY), 0)
        XCTAssertEqual(try alpha(rect.maxX + 2, rect.midY), 0)
        XCTAssertEqual(try alpha(rect.midX, rect.minY - 2), 0)
        XCTAssertEqual(try alpha(rect.midX, rect.maxY + 2), 0)
        XCTAssertEqual(try alpha(rect.minX + 1, rect.maxY - 1), 0)
        XCTAssertGreaterThan(try alpha(rect.midX, rect.midY), 0.45)
      }
    }
  }

  @MainActor
  func testRenderedPopoverBoundsDrivePointerDismissal() async throws {
    let ui = try await RenderExamples.window(.term)
    for overlay in [CompanionOverlay.subscriptions, .ports, .sessionList] {
      ui.overlay = overlay
      _ = try await render(CompanionFrame(ui: ui) { Color.clear }, ui.companion.size, .light)
      let frame = ui.overlayFrame
      XCTAssertGreaterThan(frame.width, 100)
      XCTAssertGreaterThan(frame.minX, 0)
      XCTAssertLessThanOrEqual(frame.maxX, ui.companion.size.width)
      ui.dismissOutside(.init(x: frame.midX, y: frame.midY))
      XCTAssertEqual(ui.overlay, overlay)
      ui.dismissOutside(.init(x: 10, y: 500))
      XCTAssertNil(ui.overlay)
    }
  }

  @MainActor
  private func render<V: View>(_ view: V, _ size: CGSize, _ scheme: ColorScheme, _ name: String? = nil)
    async throws -> NSBitmapImageRep
  {
    _ = NSApplication.shared
    let bounds = CGRect(origin: .zero, size: size)
    let root = view.frame(width: size.width, height: size.height).environment(\.colorScheme, scheme)
      .environment(\.displayScale, 2).environment(\.allowsRuntimeRequests, false)
      .environment(\.locale, Locale(identifier: "en_US"))
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    let holder = IslandPanel(rect: bounds)
    holder.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    holder.contentView = host
    defer {
      holder.contentView = nil
      holder.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(70))
    host.layoutSubtreeIfNeeded()
    XCTAssertFalse(holder.isVisible)
    XCTAssertFalse(holder.isKeyWindow)
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = size
    host.cacheDisplay(in: bounds, to: bitmap)
    if let name, let path = ProcessInfo.processInfo.environment["FORCAS_INDICATOR_RENDER_DIR"] {
      let folder = URL(fileURLWithPath: path, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let filename = name + (scheme == .dark ? "-dark" : "-light") + ".png"
      let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      try data.write(to: folder.appendingPathComponent(filename), options: .atomic)
    }
    return bitmap
  }
}

private struct ShellFiles: WorkspaceFileTransport {
  func list(_ path: [String]) -> [OrcaFileEntry] {
    ["Config", "Resources", "Sources", "Tests", "Makefile", "Package.swift", "README.md"].compactMap {
      OrcaFileEntry(["name": .string($0), "isDirectory": .bool(!$0.contains(".") && $0 != "Makefile")])
    }
  }
  func stat(_ path: [String]) throws -> OrcaFileInfo { throw OrcaFileProblem.invalidPath }
  func data(_ path: [String], size: Int) throws -> Data { throw OrcaFileProblem.invalidPath }
  func status() -> [String: String] { [:] }
  func original(_ path: [String]) -> String? { nil }
  func save(_ path: [String], baseline: String, content: String) throws { throw OrcaFileProblem.invalidPath }
}
