import AVKit
import AppKit
import OrcaProtocol
import PDFKit
import SwiftUI
import WebKit
import XCTest

@testable import Forcas
@testable import ForcasCore

private actor DrawerTransport: WorkspaceFileTransport, OrcaUnaryRpcTransport {
  static let terminal: JSONValue = [
    "handle": "a", "worktreeId": "main", "executionHostId": "rzbox", "ptyId": "demo",
    "cwd": "/work/Forcas", "connected": true
  ]
  static let source = """
    import AppKit
    import SwiftUI

    // Minimal Indicator: Bot + Agent + Priority Badge
    struct NotchIndicatorState: Equatable {
        var latestBot: BotActivitySummary?
        var latestAgent: AgentActivitySummary?
        var needsYouCount: Int = 0
        var completedCount: Int = 0
    }

    final class NotchMorphController: ObservableObject {
        func expandToCompanion(from rect: NSRect) {
            animateSpring(duration: 0.26, bounce: 0.14)
        }
    }
    """
  let pdf: Data
  private(set) var reads = 0
  init(pdf: Data) { self.pdf = pdf }

  func call(method: String, params: [String: JSONValue]?, timeoutSeconds: TimeInterval) -> JSONValue {
    ["terminals": [Self.terminal]]
  }

  func list(_ path: [String]) -> [OrcaFileEntry] {
    let entries: [String] =
      switch path {
      case []: ["README.md", "Sources/", "Package.swift", "Docs/", "build.zip"]
      case ["Sources"]: ["Transport/", "Companion/"]
      case ["Sources", "Companion"]: ["NotchIsland.swift", "FilePreview.swift", "CompanionWin.swift"]
      case ["Sources", "Transport"]: ["RemoteCache.swift"]
      case ["Docs"]: ["morph-demo.mp4", "architecture.pdf"]
      default: []
      }
    return entries.compactMap {
      OrcaFileEntry([
        "name": .string($0.trimmingCharacters(in: .init(charactersIn: "/"))),
        "isDirectory": .bool($0.hasSuffix("/"))
      ])
    }
  }

  private func bytes(for path: [String]) -> Data {
    switch path.last {
    case "architecture.pdf": pdf
    case "build.zip": Data(repeating: 0, count: 1536)
    default: Data(Self.source.utf8)
    }
  }

  func stat(_ path: [String]) throws -> OrcaFileInfo {
    try .init(["isDirectory": false, "mtime": 1, "size": .int(Int64(bytes(for: path).count))])
  }

  func data(_ path: [String], size: Int) -> Data {
    reads += 1
    return bytes(for: path)
  }

  func original(_ path: [String]) -> String? {
    var lines = Self.source.components(separatedBy: "\n")
    lines.replaceSubrange(5...8, with: ["    var bot: Bot?", "    var project: Project?"])
    return lines.joined(separator: "\n")
  }

  func status() -> [String: String] {
    [
      "Sources/Companion/NotchIsland.swift": "M", "Sources/Transport/RemoteCache.swift": "A",
      "Sources/Companion/FilePreview.swift": "A", "Package.swift": "M"
    ]
  }

  func save(_ path: [String], baseline: String, content: String) throws {
    throw OrcaFileProblem.unsupported
  }
}

/// The fixture is a real four-page PDF. Its paper and content stay the same in both appearances.
private final class ArchitecturePage: NSView {
  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.white.setFill()
    bounds.fill()
    let ink = NSColor(white: 0.12, alpha: 1)
    let slate = NSColor(srgbRed: 0.32, green: 0.36, blue: 0.43, alpha: 1)
    let label = NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)
    func write(_ text: String, x: CGFloat = 28, _ y: CGFloat, _ font: NSFont, _ color: NSColor) {
      text.draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
    }
    write("FORCAS V2 · SYSTEM ARCHITECTURE", 24, label, ink)
    write("Remote File Cache & Native Viewer", 49, .systemFont(ofSize: 16, weight: .medium), ink)
    write("Text opens in the offline editor. Media is cached on the Mac", 84, .systemFont(ofSize: 11), slate)
    write("and displayed with native controls.", 100, .systemFont(ofSize: 11), slate)
    NSColor(srgbRed: 0.96, green: 0.97, blue: 0.98, alpha: 1).setFill()
    NSBezierPath(roundedRect: .init(x: 28, y: 138, width: 344, height: 144), xRadius: 8, yRadius: 8).fill()
    for (x, name, detail) in [
      (CGFloat(44), "rzbox (SSH)", "Git status"),
      (CGFloat(218), "Local cache", "PDFKit / AVKit")
    ] {
      let panel = NSBezierPath(
        roundedRect: .init(x: x, y: 150, width: 138, height: 120), xRadius: 8, yRadius: 8)
      NSColor.white.setFill()
      panel.fill()
      slate.withAlphaComponent(0.15).setStroke()
      panel.stroke()
      if x < 100 {
        NSColor(srgbRed: 0.37, green: 0.65, blue: 0.72, alpha: 1).setStroke()
        for top in [CGFloat(181), 189] {
          NSBezierPath(roundedRect: .init(x: x + 62, y: top, width: 14, height: 5), xRadius: 1, yRadius: 1)
            .stroke()
          NSBezierPath.strokeLine(from: .init(x: x + 64, y: top + 2.5), to: .init(x: x + 65.5, y: top + 2.5))
        }
      } else {
        ink.setStroke()
        NSBezierPath(roundedRect: .init(x: x + 63, y: 182, width: 12, height: 9), xRadius: 1, yRadius: 1)
          .stroke()
        NSBezierPath.strokeLine(from: .init(x: x + 61, y: 193), to: .init(x: x + 77, y: 193))
      }
      write(name, x: x + 35, 205, label, ink)
      write(detail, x: x + (x < 100 ? 38 : 26), 225, label, slate)
    }
    write("⇄", x: 194, 202, .systemFont(ofSize: 13), slate)
    for (i, text) in [
      "File status is shown in the project tree.",
      "Cached files are keyed by host, path and revision.",
      "The viewer reads the local copy after transfer."
    ].enumerated() {
      write("•  " + text, 298 + CGFloat(i) * 25, .systemFont(ofSize: 10), slate)
    }
  }

  static func sample() throws -> Data {
    let page = ArchitecturePage(frame: .init(x: 0, y: 0, width: 400, height: 456))
    page.appearance = NSAppearance(named: .aqua)
    let data = page.dataWithPDF(inside: page.bounds)
    let result = PDFDocument()
    for index in 0..<4 {
      let source = try XCTUnwrap(PDFDocument(data: data))
      result.insert(try XCTUnwrap(source.page(at: 0)), at: index)
    }
    return try XCTUnwrap(result.dataRepresentation())
  }
}

final class FileDrawerAndPreviewPolishTests: XCTestCase {
  @MainActor
  func testLocalPlaybackUsesNativeControls() async throws {
    _ = NSApplication.shared
    let folder = URL.temporaryDirectory.appending(path: "Forcas-player-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let wave = folder.appending(path: "silence.wav")
    try autoreleasepool {
      let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
      let sound = try AVAudioFile(forWriting: wave, settings: format.settings)
      let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8000))
      buffer.frameLength = 8000
      buffer.floatChannelData?[0].update(repeating: 0, count: 8000)
      try sound.write(from: buffer)
    }
    var samples: [(URL, WorkspaceDocument.Content)] = [(wave, .audio)]
    if let clip = ProcessInfo.processInfo.environment["FORCAS_FILE_DRAWER_TEST_VIDEO"] {
      samples.append((URL(fileURLWithPath: clip), .video))
    }
    for (url, type) in samples {
      let document = WorkspaceDocument(
        path: [url.lastPathComponent], content: type, url: url, cached: true,
        bytes: try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
      let view = NSHostingView(rootView: MediaSurface(document: document) { nil })
      let window = NSWindow(
        contentRect: .init(x: 0, y: 0, width: 624, height: 572), styleMask: .borderless,
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = view
      defer {
        window.contentView = nil
        window.close()
      }
      view.layoutSubtreeIfNeeded()
      for _ in 0..<80 where find(AVPlayerView.self, in: view)?.player?.currentItem?.status != .readyToPlay {
        try await Task.sleep(for: .milliseconds(25))
      }
      let native = try XCTUnwrap(find(AVPlayerView.self, in: view))
      let player = try XCTUnwrap(native.player)
      XCTAssertEqual(native.controlsStyle, type == .audio ? .inline : .floating)
      XCTAssertEqual((player.currentItem?.asset as? AVURLAsset)?.url, url)
      XCTAssertEqual(player.currentItem?.status, .readyToPlay)
      XCTAssertFalse(native.showsFullScreenToggleButton)
      XCTAssertEqual(player.rate, 0)
    }
  }

  @MainActor
  func testRealPDFNavigationZoomAndViewportResize() throws {
    _ = NSApplication.shared
    let pdf = try XCTUnwrap(PDFDocument(data: ArchitecturePage.sample()))
    let reader = try XCTUnwrap(PDFReader(pdf))
    let viewport = CGSize(width: 560, height: 492)
    reader.view.frame = CGRect(origin: .zero, size: reader.displaySize(in: viewport))
    reader.resize(to: viewport)
    reader.view.layoutSubtreeIfNeeded()
    XCTAssertEqual(reader.view.bounds.size, CGSize(width: 400, height: 456))
    XCTAssertEqual(reader.count, 4)
    reader.go(1)
    XCTAssertEqual(reader.index, 1)
    reader.go(-1)
    reader.go(-1)
    XCTAssertEqual(reader.index, 0)
    reader.setZoom(0.5)
    reader.view.frame.size = reader.displaySize(in: viewport)
    reader.go(1)
    reader.setZoom(1)
    reader.view.frame.size = reader.displaySize(in: viewport)
    reader.view.layoutSubtreeIfNeeded()
    let page = try XCTUnwrap(reader.view.currentPage)
    let displayed = reader.view.convert(page.bounds(for: .cropBox), from: page)
    XCTAssertEqual(reader.index, 1)
    XCTAssertEqual(displayed.midX, reader.view.bounds.midX, accuracy: 0.5)
    reader.setZoom(1.5)
    XCTAssertEqual(reader.view.scaleFactor, 1.5, accuracy: 0.001)
    reader.view.scaleFactor = 1.75
    XCTAssertEqual(reader.zoom, 1.75, accuracy: 0.001)
    reader.resize(to: .init(width: 200, height: 300))
    XCTAssertEqual(reader.view.scaleFactor, 0.875, accuracy: 0.001)
    reader.setZoom(1)
    XCTAssertEqual(reader.zoom, 1, accuracy: 0.001)
    XCTAssertFalse(reader.view.acceptsDraggedFiles)
  }

  @MainActor
  func testImageCenteringAndMagnification() throws {
    _ = NSApplication.shared
    let scroll = ImageScrollView(frame: CGRect(x: 0, y: 0, width: 480, height: 300))
    scroll.configure(image: NSImage(size: CGSize(width: 1200, height: 600)))
    scroll.layoutSubtreeIfNeeded()
    let frame = try XCTUnwrap(scroll.documentView?.frame)
    XCTAssertEqual(frame.size, CGSize(width: 480, height: 240))
    XCTAssertEqual(scroll.contentView.bounds.midY, frame.midY, accuracy: 0.5)
    scroll.magnification = 2
    XCTAssertGreaterThan(frame.width, scroll.contentView.bounds.width)
    scroll.contentView.scroll(to: CGPoint(x: 48, y: 10))
    XCTAssertEqual(scroll.contentView.bounds.minX, 48, accuracy: 0.5)
    scroll.magnification = 1
    XCTAssertEqual(scroll.contentView.bounds.midX, frame.midX, accuracy: 0.5)
    XCTAssertEqual(PreviewMetrics.size(1536), "2 KB")
    XCTAssertEqual(PreviewMetrics.size(1_572_864), "1.5 MB")
  }

  @MainActor
  func testFileDrawerRetina() async throws {
    _ = NSApplication.shared
    let pdf = try ArchitecturePage.sample()
    for (scene, name) in [
      ("editor", "NotchIsland.swift"), ("media", "architecture.pdf"), ("binary", "build.zip")
    ] {
      let folder = URL.temporaryDirectory.appending(path: "Forcas-drawer-" + UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: folder) }
      let remote = scene == "media"
      let ui = try await RenderExamples.window(remote ? .term : .projects)
      XCTAssertEqual(ui.companion.size.width, 864)
      await ui.store.toggleFiles()
      ui.store.error = nil
      let transport = DrawerTransport(pdf: pdf)
      let files = ui.store.files
      await files.bind(
        .init(transport: transport, host: "rzbox", root: "/work/Forcas", cache: .init(directory: folder)))
      XCTAssertEqual(
        files.visibleFiles.map(\.name), ["Docs", "Sources", "build.zip", "Package.swift", "README.md"])
      for entry in ["Docs", "Sources", "Companion", "Transport"] {
        await files.select(try XCTUnwrap(files.visibleFiles.first { $0.name == entry }))
      }
      let matches = await files.search("notch")
      XCTAssertEqual(matches.first?.name, "NotchIsland.swift")
      let file = try XCTUnwrap(files.visibleFiles.first { $0.name == name })
      await files.select(file)
      var binding: Task<Void, Never>?
      defer { binding?.cancel() }
      if remote {
        await files.select(file)
        XCTAssertEqual(files.document?.cached, true)
        let reads = await transport.reads
        XCTAssertEqual(reads, 1)
        let tty = try XCTUnwrap(OrcaTerminal(DrawerTransport.terminal))
        binding = Task {
          await ui.store.session.terminal.bind(
            workspace: tty.workspace, runtime: "fixture", client: transport, target: tty)
        }
      }
      XCTAssertEqual(files.document?.name, name)
      XCTAssertEqual(ui.companion.size.width, 1080)
      for scheme in [ColorScheme.light, .dark] {
        try await capture(scene: scene, ui: ui, scheme: scheme)
      }
      await ui.store.toggleFiles()
      XCTAssertEqual(ui.companion.size.width, 864)
      XCTAssertEqual(files.document?.name, name)
    }
  }

  @MainActor
  private func find<T: NSView>(_ type: T.Type, in root: NSView) -> T? {
    if let result = root as? T { return result }
    for view in root.subviews {
      if let result = find(type, in: view) { return result }
    }
    return nil
  }

  @MainActor
  private func capture(scene: String, ui: CompanionUI, scheme: ColorScheme) async throws {
    let bounds = CGRect(origin: .zero, size: ui.companion.size)
    let frame = CompanionFrame(ui: ui) { EmptyView() }
      .environment(\.colorScheme, scheme).environment(\.allowsRuntimeRequests, false)
      .environment(\.locale, Locale(identifier: "en_US"))
    let host = NSHostingView(rootView: frame)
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
    try await Task.sleep(for: .milliseconds(240))
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(ui.anchors["drawer"], CGRect(x: 864, y: 8, width: 208, height: 616))
    if scene == "editor" {
      let web = try XCTUnwrap(find(WKWebView.self, in: host))
      try await OffscreenTests.checkEditor(web, scheme: scheme)
      try await verifyEditor(web, files: ui.store.files)
      // Allow the hidden web process to commit its painted cursor layer to the host.
      try await Task.sleep(for: .milliseconds(120))
    } else if scene == "media" {
      let viewer = try XCTUnwrap(find(PDFView.self, in: host))
      XCTAssertEqual(viewer.document?.pageCount, 4)
      let page = try XCTUnwrap(viewer.currentPage)
      let rect = viewer.convert(page.bounds(for: viewer.displayBox), from: page)
      XCTAssertEqual(rect.size.width, 400, accuracy: 0.5)
      XCTAssertEqual(rect.size.height, 456, accuracy: 0.5)
      // A hidden window never paints PDFKit's tiled layer. Draw the current PDF page at 2×,
      // using the live viewer's bounds, crop box and scale, for the offscreen capture only.
      let snapshot = NSImageView(frame: rect)
      snapshot.image = page.thumbnail(
        of: CGSize(width: rect.width * 2, height: rect.height * 2), for: viewer.displayBox)
      snapshot.imageScaling = .scaleAxesIndependently
      viewer.addSubview(snapshot)
    } else {
      XCTAssertNil(find(WKWebView.self, in: host))
      XCTAssertNil(find(PDFView.self, in: host))
    }
    guard let path = ProcessInfo.processInfo.environment["FORCAS_FILE_DRAWER_RENDER_DIR"] else { return }
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 2160, pixelsHigh: 1264, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = bounds.size
    host.cacheDisplay(in: bounds, to: bitmap)
    let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    let dir = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try png.write(
      to: dir.appending(path: scene + (scheme == .dark ? "-dark.png" : "-light.png")), options: .atomic)
  }

  @MainActor
  private func verifyEditor(_ web: WKWebView, files: WorkspaceExplorer) async throws {
    let command = #"""
      (() => {
        const content = document.querySelector(".cm-content")
        const gutter = document.querySelector(".cm-lineNumbers")
        const stripe = document.querySelector(".cm-stripes .modified")
        const first = content.querySelector(".cm-line")
        const row = content.querySelectorAll(".cm-line")[11]
        const walker = document.createTreeWalker(row, NodeFilter.SHOW_TEXT)
        let column = 23
        // A hidden WKWebView can't become the key window. Let CodeMirror consume one
        // actual DOM selection change without moving keyboard focus away from the user.
        document.hasFocus = () => true
        content.focus()
        while (walker.nextNode()) {
          const n = walker.currentNode
          if (column <= n.length) { document.getSelection().collapse(n, column); break }
          column -= n.length
        }
        document.dispatchEvent(new Event("selectionchange"))
        delete document.hasFocus
        return String(
          getComputedStyle(content).fontSize === "12px" &&
          getComputedStyle(content).backgroundImage !== "none" &&
          getComputedStyle(gutter.lastElementChild).textAlign === "right" &&
          gutter.getBoundingClientRect().right === stripe.getBoundingClientRect().left &&
          stripe.getBoundingClientRect().width === 2 &&
          stripe.getBoundingClientRect().right === first.getBoundingClientRect().left
        )
      })()
      """#
    let valid = try await OffscreenTests.inspect(web, command)
    XCTAssertEqual(valid, "true")
    var active = ""
    for _ in 0..<40 {
      try await Task.sleep(for: .milliseconds(20))
      active = try await OffscreenTests.inspect(
        web, "getComputedStyle(document.querySelector('.cm-content')).backgroundPositionY")
      if active == "276px" { break }
    }
    XCTAssertEqual(files.location, "Ln 12, Col 24")
    XCTAssertEqual(active, "276px")
  }
}
