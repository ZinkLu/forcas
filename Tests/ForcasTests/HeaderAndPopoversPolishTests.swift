import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

struct PreviewFileSource: WorkspaceFileTransport {
  let contents = Data(
    """
    import AppKit
    import SwiftUI

    struct NotchIndicatorState {
        var needsYouCount: Int = 0
        var completedCount: Int = 0
    }
    """.utf8)

  func list(_ path: [String]) -> [OrcaFileEntry] {
    ["NotchIsland.swift", "FilePreview.swift", "CompanionWin.swift"].compactMap {
      OrcaFileEntry(["name": .string($0), "isDirectory": false])
    }
  }
  func stat(_ path: [String]) throws -> OrcaFileInfo {
    try .init(["size": .int(Int64(contents.count)), "mtime": 1, "isDirectory": false])
  }
  func data(_ path: [String], size: Int) -> Data { contents }
  func status() -> [String: String] { [:] }
  func original(_ path: [String]) -> String? { nil }
  func save(_ path: [String], baseline: String, content: String) throws { throw OrcaFileProblem.unsupported }
}

final class HeaderAndPopoversPolishTests: XCTestCase {
  @MainActor
  func testHeaderGeometryAndPopovers() async throws {
    for mode in CompanionMode.allCases {
      let ui = try await RenderExamples.window(mode)
      let name = mode == .bots ? "bots" : mode == .projects ? "projects" : "terminal"
      try await renderWindow(ui, name: name)
      let controls = HeaderControls(ui.store)
      XCTAssertEqual(
        controls.parts, mode == .term ? [.ports, .files, .more] : [.find, .ports, .files, .more])
      XCTAssertEqual(controls.ports, "2")
      XCTAssertTrue(controls.canOpenFiles, "a Bot has a folder too")
      let actions = try XCTUnwrap(ui.anchors["headerActions"])
      XCTAssertEqual(actions.height, 28)
      XCTAssertEqual(actions.midY, 22)
      let right = try XCTUnwrap(ui.anchors["sheetHeader"]).maxX
      XCTAssertEqual(right - actions.maxX, 16, accuracy: 0.5)
      let ports = try XCTUnwrap(ui.anchors["ports"])
      XCTAssertEqual(actions.maxX - ports.maxX, 2 + 28 * 2, accuracy: 0.5)
      for key in ["headerContext", "sessions", "ports", "more"] {
        let frame = try XCTUnwrap(ui.anchors[key])
        XCTAssertEqual(frame.midY, 22)
        XCTAssertEqual(frame.height, 24)
      }
      if mode == .bots {
        ui.toggle(.sessionList)
        try await renderWindow(ui, name: "sessions")
        XCTAssertEqual(ui.overlayFrame.width, 240)
        ui.toggle(.sessionList)
        XCTAssertNil(ui.overlay)
        ui.store.snapshot = try jumpSample()
        ui.quickJump()
        try await renderWindow(ui, name: "jump")
        XCTAssertEqual(ui.overlayFrame.size, .init(width: 528, height: 344))
        XCTAssertTrue(ui.routeKey(53, composing: false))
        XCTAssertNil(ui.overlay)
      } else if mode == .term {
        ui.toggle(.ports)
        try await renderWindow(ui, name: "ports")
        XCTAssertEqual(ui.overlayFrame.size, .init(width: 344, height: 148))
        XCTAssertEqual(ui.overlayFrame.maxX, ui.companion.size.width - 16)
        XCTAssertEqual(ui.overlayFrame.minY, 40)
      }
    }
  }

  @MainActor
  func testPreviewReplacesSessionControls() async throws {
    let ui = try await RenderExamples.window(.projects)
    let cache = URL.temporaryDirectory.appending(path: "Forcas-header-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: cache) }
    let files = ui.store.files
    ui.store.showingFiles = true
    await files.bind(
      .init(
        transport: PreviewFileSource(), host: "sample", root: "/Forcas",
        cache: .init(directory: cache)))
    await files.select(try XCTUnwrap(files.visibleFiles.first { $0.name == "NotchIsland.swift" }))
    XCTAssertEqual(files.document?.name, "NotchIsland.swift")
    try await renderWindow(ui, name: "file")
    XCTAssertNil(ui.anchors["workers"])
    XCTAssertNil(ui.anchors["ports"])
    XCTAssertNil(ui.anchors["sessions"])
    XCTAssertEqual(HeaderControls(ui.store).parts, [.wrap, .find, .files, .more])
    XCTAssertEqual(ui.anchors["headerActions"], CGRect(x: 740, y: 8, width: 116, height: 28))
    ui.dismissFile()
    XCTAssertNil(files.document)
  }

  @MainActor
  func testGlobalQuotaRowsAndIndicator() async throws {
    func usage(_ provider: String, _ plan: String, _ email: String, _ percent: Int64, _ weekly: Int64)
      throws -> OrcaAccountUsage
    {
      let value: JSONValue = [
        "status": "ok",
        "account": ["email": .string(email + "@example.test"), "providerAccountId": .string(email)],
        "rateLimits": [
          "provider": .string(provider), "status": "ok", "planType": .string(plan),
          "session": ["usedPercent": .int(percent), "windowMinutes": 300, "resetDescription": "32m"],
          "weekly": ["usedPercent": .int(weekly), "windowMinutes": 10080]
        ]
      ]
      return try XCTUnwrap(OrcaAccountUsage.parse(value)?.first)
    }
    let codex = try usage("codex", "Pro", "dev", 84, 52)
    let claude = try usage("claude", "Max", "personal", 68, 41)
    let antigravity = try usage("antigravity", "", "sample", 24, 9)
    let all: [HostQuotas] = [
      .init(id: "local", label: "Local", accounts: [claude, antigravity]),
      .init(id: "box", label: "lab-1", accounts: [codex, claude, antigravity]),
      .init(id: "gpu", label: "gpu-01", accounts: [codex, try usage("claude", "Team", "ops", 19, 12)]),
      .init(id: "jump", label: "jump", accounts: [antigravity])
    ]
    let store = CompanionStore(
      primary: ForcasStore(portInventory: SamplePorts()), preferences: WindowPreferences(),
      preview: .init(bots: RenderExamples.bots(), hosts: RenderExamples.hosts), selected: RenderExamples.chat,
      initialUsage: all)
    await store.forwards.refresh()
    let center = store.subscriptions
    XCTAssertEqual(center.hostCount, 4)
    XCTAssertEqual(center.entries.count, 4)
    XCTAssertEqual(center.entries.first?.hosts, ["lab-1", "gpu-01"])
    center.showInPill = true
    // The eyes are about the sidebar. The notch has every account in the order of the cards.
    let cards = center.entries.map(\.id)
    XCTAssertEqual(store.notch.rings.map(\.id), cards)
    for item in center.entries.prefix(2) { center.togglePin(item.id) }
    XCTAssertEqual(store.notch.rings.map(\.id), cards)
    XCTAssertEqual(store.notch.page, .usage)
    let ui = CompanionUI(store: store)
    ui.toggle(.subscriptions)
    try await renderWindow(ui, name: "subscriptions")
    XCTAssertEqual(ui.overlayFrame.size, .init(width: 376, height: 436))
    for item in center.pinned { center.togglePin(item.id) }
    XCTAssertEqual(store.notch.rings.map(\.id), cards)
    center.showInPill = false
    XCTAssertEqual(store.notch.rings, [])
    XCTAssertNil(store.notch.page)
  }

  @MainActor
  func testPortInputAndOwnership() async throws {
    let mappings = [
      PortMapping(id: "app", host: "lab-1", local: 4187, remote: 4187, managed: true),
      PortMapping(id: "orca", host: "lab-1", local: 8080, remote: 8000, managed: false)
    ]
    let hosts = RenderExamples.hosts
    var input = PortInput(remote: ":5432")
    XCTAssertEqual(input.localPort, 5432)
    XCTAssertNil(input.validation(host: hosts[0], mappings: mappings))
    XCTAssertNotNil(input.validation(host: hosts[1], mappings: mappings))
    for invalid in ["0", "-2", "65536", "5432x", "1234567", ":8080"] {
      input.local = invalid
      XCTAssertNotNil(input.validation(host: hosts[0], mappings: mappings))
    }
    input.local = "65535"
    XCTAssertNil(input.validation(host: hosts[0], mappings: mappings))
    let panel = PortPanel(
      mappings: mappings, hosts: hosts, currentHost: "box", starting: false,
      issue: .constant(nil), add: { _, _, _ in XCTFail() }, close: { _ in XCTFail() })
    for scheme in [ColorScheme.light, .dark] {
      try await capture("port-owners", scheme: scheme, size: CGSize(width: 408, height: 212), view: panel)
    }
  }

  @MainActor
  func testJumpSelectionAndIdentity() async throws {
    let ui = try await RenderExamples.window(.bots)
    ui.store.snapshot = try jumpSample()
    let items = ui.store.quickJump("")
    func identity(_ target: CompanionTarget) throws -> JumpIdentity {
      JumpIdentity(try XCTUnwrap(items.first { $0.id == .show(target) }), store: ui.store)
    }
    XCTAssertEqual(try identity(RenderExamples.chat).icon, .asset("claude"))
    XCTAssertEqual(try identity(RenderExamples.agent).icon, .asset("claude"))
    XCTAssertEqual(try identity(RenderExamples.branch).avatar?.id, RenderExamples.project)
    XCTAssertEqual(try identity(RenderExamples.terminal).icon, .asset("activity"))
    let parent = try XCTUnwrap(ui.store.snapshot.bots.first?.header)
    XCTAssertEqual(try identity(parent.id).avatar, parent)
    let command = try XCTUnwrap(ui.store.quickJump("swift").first)
    XCTAssertEqual(command.title, "Forcas · main · swift")
    XCTAssertEqual(JumpIdentity(command, store: ui.store).icon, .asset("swift"))
    var selection = JumpSelection()
    XCTAssertEqual(selection.current(in: items), items.first)
    selection.move(-1, in: items)
    XCTAssertEqual(selection.current(in: items), items.last)
    XCTAssertEqual(selection.current(in: Array(items.reversed())), items.last)
    selection.move(1, in: items)
    XCTAssertEqual(selection.current(in: items), items.first)
    selection.move(1, in: [])
    XCTAssertNil(selection.current(in: []))
  }

  @MainActor
  private func jumpSample() throws -> CompanionSnapshot {
    let bot = try XCTUnwrap(RenderExamples.bots().first)
    let chat = try XCTUnwrap(bot.rows.first)
    let group = CompanionGroup(
      header: .init(
        bot.id, title: bot.header.title,
        icon: .bot(data: nil, avatar: "🦊", color: "#D3780F"), agent: "claude"),
      rows: [
        .init(
          chat.id, title: chat.title, icon: .harness("claude"), activity: chat.activity,
          updated: chat.updated, agent: "claude")
      ])
    let original = try XCTUnwrap(RenderExamples.projects().first?.branches.first)
    let main = CompanionBranch(
      original.id, title: original.title, host: original.host, rail: original.rail,
      rows: original.rows.filter { $0.id == RenderExamples.agent || $0.id.isTerminal })
    let project = CompanionGroup(
      header: .init(
        RenderExamples.project, title: "Forcas",
        icon: .project(icon: .lucide("Code2"), color: "#6E72A8")), branches: [main])
    return .init(
      bots: [group], projects: [project], terminals: RenderExamples.terminals(),
      hosts: RenderExamples.hosts)
  }

  @MainActor
  private func renderWindow(_ ui: CompanionUI, name: String) async throws {
    for scheme in [ColorScheme.light, .dark] {
      let size = ui.companion.size
      if ui.store.mode == .term {
        let content = try RenderExamples.terminalContent(ui, scheme)
        try await capture(name, scheme: scheme, size: size, view: CompanionFrame(ui: ui) { content })
      } else {
        let content = try RenderExamples.chatContent(ui.store.mode)
        try await capture(
          name, scheme: scheme, size: size, view: CompanionFrame(ui: ui) { content },
          settle: name == "file" ? .milliseconds(480) : .milliseconds(100),
          jump: name == "jump" ? ui : nil, preview: name == "file" ? ui : nil)
      }
      let header = try XCTUnwrap(ui.anchors["sheetHeader"])
      XCTAssertEqual(header.height, 44)
      XCTAssertEqual(header.midY, 22)
      XCTAssertEqual(header.width, ui.companion.center)
    }
  }

  @MainActor
  private func capture(
    _ name: String, scheme: ColorScheme, size: CGSize, view: some View,
    settle: Duration = .milliseconds(100), jump: CompanionUI? = nil, preview: CompanionUI? = nil
  ) async throws {
    _ = NSApplication.shared
    let bounds = CGRect(origin: .zero, size: size)
    let host = NSHostingView(
      rootView: view.frame(width: size.width, height: size.height)
        .environment(\.colorScheme, scheme).environment(\.allowsRuntimeRequests, false)
        .environment(\.locale, Locale(identifier: "en_US")))
    host.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: settle)
    host.layoutSubtreeIfNeeded()
    XCTAssertFalse(window.isVisible)
    let image = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    image.size = size
    host.cacheDisplay(in: bounds, to: image)
    let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
    XCTAssertGreaterThan(data.count, 1024)
    try OffscreenTests.export(data, name: "header-" + name, scheme: scheme, scale: 2)
    if let preview {
      let actions = try XCTUnwrap(preview.anchors["headerActions"])
      let wrap = CGPoint(x: actions.minX + 16, y: actions.midY)
      XCTAssertFalse(preview.wrapLines)
      try clickCompanion(host, at: wrap)
      XCTAssertTrue(preview.wrapLines)
      try await Task.sleep(for: .milliseconds(160))
      host.layoutSubtreeIfNeeded()
      host.cacheDisplay(in: bounds, to: image)
      let wrapped = try XCTUnwrap(image.representation(using: .png, properties: [:]))
      try OffscreenTests.export(wrapped, name: "header-file-wrap", scheme: scheme, scale: 2)
      try clickCompanion(host, at: wrap)
      XCTAssertFalse(preview.wrapLines)
      XCTAssertTrue(preview.store.showingFiles)
    }
    if let jump {
      // Sample the empty area between the result text and its host chip.
      let x = Int(jump.overlayFrame.midX + 80) * 2
      let y = Int(jump.overlayFrame.minY + 96) * 2
      let before = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
      XCTAssertFalse(jump.routeKey(125, composing: true))
      XCTAssertTrue(jump.routeKey(125, composing: false))
      try await Task.sleep(for: .milliseconds(220))
      host.layoutSubtreeIfNeeded()
      host.cacheDisplay(in: bounds, to: image)
      let after = try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
      XCTAssertGreaterThan(abs(before.greenComponent - after.greenComponent), 0.02)
      XCTAssertTrue(jump.routeKey(126, composing: false))
    }
  }
}
