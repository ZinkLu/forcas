import AppKit
import ForcasChatUI
import ForcasCore
import PDFKit
import SwiftUI
import WebKit
import XCTest

@testable import Forcas

final class OffscreenTests: XCTestCase {
  @MainActor
  @discardableResult
  func render<Content: View>(
    _ name: String, scheme: ColorScheme, size: CGSize, _ content: Content,
    settle: Duration = .milliseconds(80)
  ) async throws -> NSBitmapImageRep {
    _ = NSApplication.shared
    let bounds = CGRect(origin: .zero, size: size)
    let root = content.frame(width: size.width, height: size.height)
      .environment(\.colorScheme, scheme).environment(\.allowsRuntimeRequests, false)
      .environment(\.agentChoices, ["claude", "codex", "antigravity"])
      .environment(\.locale, Locale(identifier: "en_US"))
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    let holder = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    holder.isReleasedWhenClosed = false
    holder.isOpaque = false
    holder.backgroundColor = .clear
    holder.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    holder.contentView = host
    defer {
      holder.contentView = nil
      holder.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: settle)
    host.layoutSubtreeIfNeeded()
    XCTAssertFalse(holder.isVisible)
    XCTAssertFalse(holder.isKeyWindow)
    XCTAssertEqual(host.bounds.size, size)
    Self.checkScrollers(in: host, scene: name)
    if name == "editor" {
      let editor: WKWebView = try XCTUnwrap(Self.find(WKWebView.self, in: host))
      try await Self.checkEditor(editor, scheme: scheme)
    } else if name == "media" {
      let viewer = try XCTUnwrap(Self.find(PDFView.self, in: host))
      XCTAssertEqual(viewer.document?.pageCount, 4)
      let page = try XCTUnwrap(viewer.currentPage)
      XCTAssertTrue(page.string?.contains("Remote File Cache") == true)
      // A hidden window never asks PDFView's tiled backing layer to paint. Ask
      // PDFKit for the very same page at the viewer's own display scale and bounds.
      let pageRect = viewer.convert(page.bounds(for: viewer.displayBox), from: page)
      let representation = page.thumbnail(of: pageRect.size, for: viewer.displayBox)
      let nativePage = NSImageView(frame: pageRect)
      nativePage.image = representation
      nativePage.imageScaling = .scaleAxesIndependently
      viewer.addSubview(nativePage)
    }
    func capture(scale: Int) throws -> NSBitmapImageRep {
      let bitmap = try XCTUnwrap(
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
          pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
          isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
      bitmap.size = size
      host.cacheDisplay(in: bounds, to: bitmap)
      XCTAssertEqual(bitmap.size, size)
      XCTAssertEqual(bitmap.pixelsWide, Int(size.width) * scale)
      let encoded = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
      XCTAssertGreaterThan(encoded.count, Int(size.width * size.height / 100))
      try Self.export(encoded, name: name, scheme: scheme, scale: scale)
      return bitmap
    }
    let bitmap = try capture(scale: 1)
    if name.hasPrefix("composer-") {
      Self.checkComposerMenu(in: bitmap, name: name, scheme: scheme)
    }
    if ProcessInfo.processInfo.environment["FORCAS_RENDER_DIR"] != nil
      || ["notch-quota", "pill-quota", "ports", "approval", "port-actions"].contains(name)
    {
      _ = try capture(scale: 2)
    }
    return bitmap
  }

  @MainActor
  static func checkScrollers(in node: NSView, scene: String) {
    if let scroll = node as? NSScrollView {
      XCTAssertFalse(scroll.hasVerticalScroller, scene)
      XCTAssertFalse(scroll.hasHorizontalScroller, scene)
    }
    for child in node.subviews { checkScrollers(in: child, scene: scene) }
  }

  @MainActor
  private static func find<ViewType: NSView>(_ type: ViewType.Type, in node: NSView) -> ViewType? {
    if let view = node as? ViewType { return view }
    for child in node.subviews {
      if let view = find(type, in: child) { return view }
    }
    return nil
  }

  static func export(_ data: Data, name: String, scheme: ColorScheme, scale: Int = 1) throws {
    guard let path = ProcessInfo.processInfo.environment["FORCAS_RENDER_DIR"] else { return }
    var destination = URL(fileURLWithPath: path, isDirectory: true)
    if scale > 1 { destination.append(path: "retina", directoryHint: .isDirectory) }
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let filename = name + (scheme == .dark ? "-dark" : "-light") + ".png"
    try data.write(to: destination.appendingPathComponent(filename), options: .atomic)
  }

  @MainActor
  func testStandardCompanion() async throws {
    for mode in CompanionMode.allCases {
      let ui = try await RenderExamples.window(mode)
      XCTAssertEqual(ui.store.forwards.active.count, 2)
      for scheme in [ColorScheme.light, .dark] {
        if mode == .term {
          let terminal = try RenderExamples.terminalContent()
          try await render(
            "terminal", scheme: scheme, size: ui.companion.size, CompanionFrame(ui: ui) { terminal })
        } else {
          let conversation = try RenderExamples.chatContent(mode)
          try await render(
            mode == .bots ? "bots" : "projects", scheme: scheme, size: ui.companion.size,
            CompanionFrame(ui: ui) { conversation })
        }
        XCTAssertEqual(ui.anchors["traffic"]?.midY, 30)
        XCTAssertEqual(ui.anchors["subscriptions"]?.midY, 22)
        XCTAssertEqual(ui.anchors["avatar"]?.midX, 32)
        XCTAssertEqual(ui.anchors["groupAction"]?.midX, 210)
        XCTAssertEqual(ui.anchors["groupAction"]?.size, .init(width: 20, height: 20))
        if mode != .term { XCTAssertEqual(ui.anchors["status"]?.midX, 210) }
        let row = try XCTUnwrap(ui.store.selection.flatMap { ui.sidebarTargets[$0] })
        XCTAssertEqual(row.minX, 40)
        XCTAssertEqual(row.width, 188)
        XCTAssertEqual(row.height, 28)
        XCTAssertEqual(row.minY, mode == .projects ? 154 : 132)
      }
    }
  }

  @MainActor
  func testPanelsAndRail() async throws {
    let samples: [(String, CompanionMode, Bool, CompanionOverlay?)] = [
      ("subscriptions", .bots, false, .subscriptions), ("jump", .bots, false, .quickJump),
      ("new-session", .projects, false, .newSession(RenderExamples.project, worktree: false)),
      ("quick-create", .projects, false, nil),
      ("minimal", .bots, true, nil), ("cascade", .projects, true, nil), ("term-hosts", .term, false, .hosts),
      ("ports", .term, false, .ports), ("approval", .bots, false, nil),
      ("settings", .bots, false, .settings),
      ("new-worktree", .projects, false, .newSession(RenderExamples.project, worktree: true)),
      ("sessions", .bots, false, .sessionList), ("minimal-usage", .term, true, .subscriptions),
      ("context-group", .term, false, .context(RenderExamples.terminal, CGPoint(x: 148, y: 178))),
      ("minimal-hosts", .term, true, .hosts), ("minimal-hosts-low", .term, true, .hosts),
      ("jump-long", .bots, false, .quickJump)
    ]
    for (name, mode, minimal, overlay) in samples {
      let ui = try await RenderExamples.window(mode, minimal: minimal, snapshot: Self.snapshot(for: name))
      ui.overlay = overlay
      if name == "cascade" {
        ui.hover.enter(
          RenderExamples.project, anchor: .init(x: 11, y: 189, width: 34, height: 34), immediate: true)
        await Task.yield()
      }
      if name == "cascade" || name == "quick-create" {
        let position =
          minimal
          ? CGRect(x: 268, y: 200, width: 20, height: 20) : CGRect(x: 200, y: 132, width: 20, height: 20)
        ui.hover.enterBranch(RenderExamples.branch, anchor: position, immediate: true)
        await Task.yield()
      }
      for scheme in [ColorScheme.light, .dark] {
        if mode == .term {
          let terminal = try RenderExamples.terminalContent()
          try await render(name, scheme: scheme, size: ui.companion.size, CompanionFrame(ui: ui) { terminal })
        } else {
          let chat = try RenderExamples.chatContent(mode, approval: name == "approval")
          try await render(name, scheme: scheme, size: ui.companion.size, CompanionFrame(ui: ui) { chat })
        }
        if name == "quick-create" { XCTAssertEqual(ui.anchors["worktreeAction"]?.midX, 210) }
        if name.hasPrefix("minimal-hosts") { try checkRailHostPicker(ui, low: name.hasSuffix("low")) }
      }
      ui.hover.clear()
    }
  }

  /// The samples that need other content than the standard sample snapshot.
  @MainActor
  private static func snapshot(for name: String) -> CompanionSnapshot? {
    switch name {
    case "minimal-hosts-low":
      // Enough hosts to put the rail's add button near the bottom of the companion.
      let extra = (1...4).map { index in
        CompanionGroup(
          header: .init(.host("extra-\(index)"), title: "extra-\(index)", icon: .host(local: false)))
      }
      return RenderExamples.snapshot(terminals: RenderExamples.terminals() + extra)
    case "jump-long":
      // A host title far wider than the tag slot. The tag must end in an ellipsis inside it.
      let title = "Studio Mac · build-farm-eu-west-1.internal"
      let hosts = RenderExamples.hosts.map { host in
        guard host.id == "desktop" else { return host }
        return CompanionHost(id: host.id, source: host.source, title: title, connected: true, local: true)
      }
      return RenderExamples.snapshot(hosts: hosts)
    default: return nil
    }
  }

  /// The minimal rail's host picker opens beside the add button and inside the companion.
  @MainActor
  private func checkRailHostPicker(_ ui: CompanionUI, low: Bool) throws {
    let add = try XCTUnwrap(ui.anchors["sidebarAdd"])
    let picker = ui.overlayFrame
    let height = SSHHostPicker.height(rows: ui.store.quickJump("", hostsOnly: true).count)
    XCTAssertEqual(picker.height, height, accuracy: 0.5)
    XCTAssertEqual(picker.origin.x, CompanionLayout.rail + 4, accuracy: 0.5)
    XCTAssertEqual(
      picker.origin.y, SSHHostPicker.railOffset(beside: add, height: height).height, accuracy: 0.5)
    XCTAssertGreaterThanOrEqual(picker.minY, 12)
    XCTAssertLessThanOrEqual(picker.maxY, CompanionLayout.height - 12 + 0.5)
    XCTAssertTrue((picker.minY...picker.maxY).contains(add.midY))
    if low {
      XCTAssertGreaterThan(add.midY - SSHHostPicker.fieldCenter, picker.minY + 8)
    } else {
      XCTAssertEqual(picker.minY + SSHHostPicker.fieldCenter, add.midY, accuracy: 4)
    }
  }

  @MainActor
  func testIndicatorForms() async throws {
    let display = DisplayGeometry(
      frame: .init(x: 0, y: 0, width: 1440, height: 900),
      visible: .init(x: 0, y: 48, width: 1440, height: 820), scale: 2, safeTop: 32,
      leftArea: .init(x: 0, y: 868, width: 664, height: 32),
      rightArea: .init(x: 776, y: 868, width: 664, height: 32))
    let active = try await RenderExamples.window(.bots)
    let idle = CompanionUI(store: CompanionStore(preferences: WindowPreferences(), preview: .init()))
    let finished = RenderExamples.indicator(.unread)
    let running = RenderExamples.indicator(.working)
    for (name, ui) in [
      ("idle", idle), ("quota", active), ("needs", active), ("done", finished), ("working", running)
    ] {
      ui.store.subscriptions.showInPill = name == "quota"
      let profile = IndicatorProfile(ui.store)
      for floating in [true, false] {
        let size = profile.rect(on: display, floating: floating).size
        let radius = floating ? size.height / 2 : 16
        for scheme in [ColorScheme.light, .dark] {
          let indicator = IslandIndicator(ui: ui, notchWidth: floating ? 0 : 112)
            .frame(width: size.width, height: size.height)
            .clipShape(DynamicIslandShape(top: floating ? radius : 0, bottom: radius))
          try await render((floating ? "pill-" : "notch-") + name, scheme: scheme, size: size, indicator)
        }
      }
    }
  }
}
