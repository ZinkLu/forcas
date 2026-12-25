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
          let terminal = try RenderExamples.terminalContent(ui, scheme)
          try await render(
            "terminal", scheme: scheme, size: ui.companion.size, CompanionFrame(ui: ui) { terminal })
        } else {
          let conversation = try RenderExamples.chatContent(mode)
          try await render(
            mode == .bots ? "bots" : "projects", scheme: scheme, size: ui.companion.size,
            CompanionFrame(ui: ui) { conversation })
        }
        XCTAssertEqual(ui.anchors["traffic"]?.midY, 22)
        XCTAssertEqual(ui.anchors["headerActions"]?.midY, 22)
        XCTAssertEqual(ui.anchors["avatar"]?.midX, 30)
        XCTAssertEqual(ui.anchors["groupAction"]?.midX, 212)
        XCTAssertEqual(ui.anchors["groupAction"]?.size, .init(width: 24, height: 24))
        if mode != .term { XCTAssertEqual(ui.anchors["status"]?.midX, 212) }
        let row = try XCTUnwrap(ui.store.selection.flatMap { ui.sidebarTargets[$0] })
        XCTAssertEqual(row.minX, 40)
        XCTAssertEqual(row.width, 188)
        XCTAssertEqual(row.height, 28)
        XCTAssertEqual(row.minY, mode == .projects ? 154 : 126)
      }
    }
  }

  @MainActor
  func testPanelsAndRail() async throws {
    typealias Sample = (String, CompanionMode, Bool, overlay: CompanionOverlay?, launch: LaunchPlace?)
    let project = LaunchPlace.row(RenderExamples.project)
    let worktree = LaunchPlace.row(RenderExamples.branch)
    let samples: [Sample] = [
      ("subscriptions", .bots, false, .subscriptions, nil), ("jump", .bots, false, .quickJump, nil),
      ("launch", .projects, false, nil, worktree), ("launch-project", .projects, false, nil, project),
      ("launch-worktree", .projects, false, nil, project),
      ("launch-rail", .projects, true, nil, .add(.projects)),
      ("projects-add", .projects, false, nil, .add(.projects)),
      ("bot-add", .bots, false, nil, .row(RenderExamples.bots()[0].id)),
      ("bot-create", .bots, true, nil, .add(.bots)), ("bot-dialog", .bots, false, .addBot, nil),
      ("project-dialog", .projects, false, .addProject, nil),
      ("minimal", .bots, true, nil, nil), ("cascade", .projects, true, nil, worktree),
      ("term-hosts", .term, false, nil, .add(.term)), ("ports", .term, false, .ports, nil),
      ("approval", .bots, false, nil, nil), ("settings", .bots, false, .settings, nil),
      ("sessions", .bots, false, .sessionList, nil), ("minimal-usage", .term, true, .subscriptions, nil),
      ("context-group", .term, false, .context(RenderExamples.terminal, CGPoint(x: 148, y: 178)), nil),
      ("minimal-hosts", .term, true, nil, .add(.term)), ("minimal-hosts-low", .term, true, nil, .add(.term)),
      ("jump-long", .bots, false, .quickJump, nil)
    ]
    for (name, mode, minimal, overlay, launch) in samples {
      let ui = try await RenderExamples.window(mode, minimal: minimal, snapshot: Self.snapshot(for: name))
      ui.overlay = overlay
      if name == "cascade" {
        ui.hover.enter(
          RenderExamples.project, anchor: .init(x: 4, y: 148, width: 28, height: 28), immediate: true)
        await Task.yield()
      }
      if let launch {
        // The + itself reports its place once it is drawn.
        ui.launch(
          launch,
          beside: minimal
            ? CGRect(x: 248, y: 196, width: 24, height: 24) : CGRect(x: 200, y: 124, width: 24, height: 24))
        if name == "launch-worktree", case .task(let form)? = ui.drafts[launch] {
          form.isNew = true
          form.branch = "feat/file-preview"
        }
        if name == "projects-add", case .projects(let draft)? = ui.drafts[launch] {
          draft.tab = .addProject
          draft.project.path = "~/projects/fireside"
        }
        await Task.yield()
      }
      for scheme in [ColorScheme.light, .dark] {
        if mode == .term {
          let terminal = try RenderExamples.terminalContent(ui, scheme)
          try await render(name, scheme: scheme, size: ui.companion.size, CompanionFrame(ui: ui) { terminal })
        } else {
          let chat = try RenderExamples.chatContent(mode, approval: name == "approval")
          try await render(name, scheme: scheme, size: ui.companion.size, CompanionFrame(ui: ui) { chat })
        }
        if name == "launch" { XCTAssertEqual(ui.anchors["worktreeAction"]?.midX, 212) }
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
      let extra = (1...6).map { index in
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
    let picker = ui.hover.launchPanel
    let height = SSHHostPicker.height(rows: ui.store.quickJump("", hostsOnly: true).count)
    XCTAssertEqual(picker.size, CGSize(width: 288, height: height))
    XCTAssertEqual(picker.minX, CompanionLayout.rail + 4)
    XCTAssertGreaterThanOrEqual(picker.minY, 8)
    XCTAssertLessThanOrEqual(picker.maxY, CompanionLayout.height - 8)
    // The header aligns with the +, unless the window ends first.
    let level = add.minY - 12
    XCTAssertEqual(picker.minY, low ? CompanionLayout.height - 8 - height : level)
    if low { XCTAssertLessThan(picker.minY, level) }
  }

  @MainActor
  func testAgentPickerModalLightAndDark() async throws {
    let ui = try await RenderExamples.window(.projects)
    let form = LaunchForm(.project(RenderExamples.project), in: ui.store)
    let view = ZStack {
      Color.clear
      AgentPickerModal(ui: ui, pick: form.pick, title: "Agents", host: form.host, isLocked: true) {}
        .padding(12).frame(width: 288).panelSurface(radius: 16)
    }
    for scheme in [ColorScheme.light, .dark] {
      try await render("agent-picker", scheme: scheme, size: .init(width: 340, height: 480), view)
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
      let forms: [(String, DockPlacement?, MenuBarState)] = [
        ("notch-", nil, .clear),
        ("menu-bar-", DockPlacement(edge: .top, position: 0.2, display: ""), .opaque),
        ("edge-top-", DockPlacement(edge: .top, position: 0.2, display: ""), .clear),
        ("edge-left-", DockPlacement(edge: .left, display: ""), .clear),
        ("edge-right-", DockPlacement(edge: .right, display: ""), .clear),
        ("edge-bottom-", DockPlacement(edge: .bottom, position: 0.1, display: ""), .clear)
      ]
      for (form, place, bar) in forms {
        let state = RenderExamples.notch(ui, on: display, at: place, bar: bar)
        for scheme in [ColorScheme.light, .dark] {
          try await render(
            form + name, scheme: scheme, size: state.sample.canvas.size,
            PanelCanvas(state: state, files: ui.store.files, ui: ui))
        }
      }
    }
  }
}
