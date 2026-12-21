import AppKit
import CoreText
import ForcasCore
import OrcaProtocol
import PDFKit
import SwiftUI
import WebKit
import XCTest

@testable import Forcas

private actor LibraryTransport: WorkspaceFileTransport {
  static let path = ["Sources", "Companion", "NotchIsland.swift"]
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
  private var source = LibraryTransport.source
  private var revision: Int64 = 1
  let pdf: Data
  let includesArchive: Bool
  init(pdf: Data, includesArchive: Bool = false) {
    self.pdf = pdf
    self.includesArchive = includesArchive
  }

  func list(_ path: [String]) -> [OrcaFileEntry] {
    let names: [String] =
      switch path {
      case []: ["Sources/", "Docs/", "Package.swift", "README.md"] + (includesArchive ? ["Build.zip"] : [])
      case ["Sources"]: ["Companion/", "Transport/"]
      case ["Sources", "Companion"]: ["NotchIsland.swift", "FilePreview.swift", "CompanionWin.swift"]
      case ["Sources", "Transport"]: ["RemoteCache.swift"]
      case ["Docs"]: ["architecture.pdf", "morph-demo.mp4"]
      default: []
      }
    return names.compactMap { name in
      OrcaFileEntry([
        "name": .string(name.trimmingCharacters(in: .init(charactersIn: "/"))),
        "isDirectory": .bool(name.hasSuffix("/"))
      ])
    }
  }
  func stat(_ path: [String]) throws -> OrcaFileInfo {
    try OrcaFileInfo([
      "isDirectory": false, "mtime": .int(revision), "size": .int(Int64(data(path, size: 0).count))
    ])
  }
  func data(_ path: [String], size: Int) -> Data {
    switch path.last {
    case "architecture.pdf": pdf
    case "Build.zip": Data([0x50, 0x4B, 0x05, 0x06] + Array(repeating: UInt8(0), count: 18))
    default: Data(source.utf8)
    }
  }
  func status() -> [String: String] {
    [
      "Sources/Companion/NotchIsland.swift": "M", "Sources/Transport/RemoteCache.swift": "A",
      "Sources/Companion/FilePreview.swift": "A", "Package.swift": "M"
    ]
  }
  func original(_ path: [String]) -> String? {
    var lines = Self.source.components(separatedBy: "\n")
    lines.replaceSubrange(5...8, with: ["    var bot: Bot?", "    var project: Project?"])
    return lines.joined(separator: "\n")
  }
  func save(_ path: [String], baseline: String, content: String) throws {
    guard source == baseline else { throw OrcaFileProblem.changed }
    revision += 1
    source = content
  }
}

extension OffscreenTests {
  @MainActor private static func pdfDocument() throws -> Data {
    let data = NSMutableData()
    var size = CGRect(x: 0, y: 0, width: 400, height: 456)
    let consumer = try XCTUnwrap(CGDataConsumer(data: data))
    let drawing = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &size, nil))
    for page in 1...4 {
      drawing.beginPDFPage(nil)
      drawing.setFillColor(CGColor(gray: 0.98, alpha: 1))
      drawing.fill(size)
      drawing.textMatrix = .identity
      drawing.setFillColor(CGColor(gray: 0.14, alpha: 1))
      drawing.fill(CGRect(x: 28, y: 406, width: 344, height: 1))
      for (index, label) in [
        "Forcas", "Remote File Cache & Native Viewer", "Workspace", "Sources / Companion", "Files",
        "NotchIsland.swift", "FilePreview.swift", "Page \(page)"
      ].enumerated() {
        let font = CTFontCreateWithName(
          (index == 1 ? "Helvetica-Bold" : "Helvetica") as CFString,
          index == 1 ? 16 : 12, nil)
        let line = CTLineCreateWithAttributedString(
          NSAttributedString(
            string: label,
            attributes: [
              NSAttributedString.Key(kCTFontAttributeName as String): font,
              NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
                gray: 0.14, alpha: 1)
            ]))
        drawing.textPosition = CGPoint(x: 28, y: 424 - index * 40)
        CTLineDraw(line, drawing)
      }
      drawing.endPDFPage()
    }
    drawing.closePDF()
    return data as Data
  }

  @MainActor
  private static func makeLibrary(cache: URL, media: Bool) async throws -> CompanionUI {
    let ui = try await RenderExamples.window(media ? .term : .projects)
    await ui.store.toggleFiles()
    ui.store.error = nil
    let files = ui.store.files
    let source = LibraryTransport(pdf: try pdfDocument())
    await files.bind(
      .init(transport: source, host: "fixture", root: "/Forcas", cache: .init(directory: cache)))
    for item in ["Sources", "Companion", "Transport", "Docs"] {
      await files.select(try XCTUnwrap(files.visibleFiles.first { $0.name == item }))
    }
    let name = media ? "architecture.pdf" : "NotchIsland.swift"
    let choice = try XCTUnwrap(files.visibleFiles.first { $0.name == name })
    await files.select(choice)
    if media { await files.select(choice) }
    XCTAssertEqual(files.document?.name, name)
    XCTAssertEqual(files.document?.cached, media)
    XCTAssertEqual(ui.companion.size, CGSize(width: 1080, height: 632))
    return ui
  }

  @MainActor
  func testBinaryFileShowsDefaultAppCardInPlaceOfAnEditor() async throws {
    let folder = URL.temporaryDirectory.appending(path: "Forcas-binary-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let ui = try await RenderExamples.window(.projects)
    await ui.store.toggleFiles()
    ui.store.error = nil
    let files = ui.store.files
    let transport = LibraryTransport(pdf: Data(), includesArchive: true)
    await files.bind(
      .init(transport: transport, host: "test", root: "/test", cache: .init(directory: folder)))
    let entry = try XCTUnwrap(files.visibleFiles.first(where: { $0.name == "Build.zip" }))
    await files.select(entry)
    let document = try XCTUnwrap(files.document)
    XCTAssertEqual(document.content, .binary)
    XCTAssertEqual(document.url?.pathExtension, "zip")
    XCTAssertNil(document.text)
    for scheme in [ColorScheme.light, .dark] {
      let content = CompanionFrame(ui: ui) { EmptyView() }
      let bitmap = try await render("binary", scheme: scheme, size: ui.companion.size, content)
      // The action is centered in the sheet. A blank surface or icon alone cannot pass.
      var ink = 0
      for y in 320..<360 {
        for x in 476..<628 {
          guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
          if scheme == .dark ? pixel.greenComponent > 0.42 : pixel.greenComponent < 0.64 { ink += 1 }
        }
      }
      XCTAssertGreaterThan(ink, 120)
    }
  }

  @MainActor
  func testFileAndMediaDrawer() async throws {
    let folder = URL.temporaryDirectory.appending(
      path: "Forcas-editor-" + UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    for media in [false, true] {
      let ui = try await Self.makeLibrary(cache: folder, media: media)
      let content = CompanionFrame(ui: ui) { EmptyView() }
      for scheme in [ColorScheme.light, .dark] {
        try await render(
          media ? "media" : "editor", scheme: scheme, size: ui.companion.size, content,
          settle: .milliseconds(480))
        XCTAssertEqual(ui.anchors["drawer"], CGRect(x: 864, y: 8, width: 208, height: 616))
      }
    }
  }

  @MainActor
  func testCodeMirrorSaveUsesTheSameDocumentAndOriginalBaseline() async throws {
    _ = NSApplication.shared
    let folder = URL.temporaryDirectory.appending(
      path: "Forcas-editor-save-" + UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let ui = try await Self.makeLibrary(cache: folder, media: false)
    let model = ui.store.files
    let document = try XCTUnwrap(model.document)
    let bridge = EditorBridge(explorer: model)
    let web = bridge.makeView()
    defer { CodeEditor.dismantleNSView(web, coordinator: bridge) }
    web.frame = CGRect(x: 0, y: 0, width: 624, height: 544)
    bridge.update(document, dark: false, saveRequest: 0)
    for _ in 0..<100 where bridge.presented != document.id { try await Task.sleep(for: .milliseconds(40)) }
    XCTAssertEqual(bridge.presented, document.id)
    _ = try await Self.inspect(
      web,
      #"""
      (() => {
        const first = document.querySelector(".cm-content .cm-line")
        first.textContent = "import Darwin"
        first.parentElement.dispatchEvent(new InputEvent("input", {bubbles:true}))
        return "edited"
      })()
      """#)
    for _ in 0..<80 where !model.dirty { try await Task.sleep(for: .milliseconds(25)) }
    XCTAssertTrue(model.dirty)
    bridge.update(document, dark: true, saveRequest: 1)
    for _ in 0..<100 where model.dirty || model.saving { try await Task.sleep(for: .milliseconds(25)) }
    XCTAssertEqual(model.document?.id, document.id)
    XCTAssertFalse(model.dirty)
    XCTAssertTrue(model.document?.text?.hasPrefix("import Darwin\n") == true)
    let scheme = try await Self.inspect(web, "document.documentElement.dataset.theme")
    XCTAssertEqual(scheme, "dark")
    let marks = try await Self.inspect(
      web, "String(document.querySelectorAll('.cm-stripes .modified').length)")
    XCTAssertEqual(marks, "3")
    XCTAssertNil(model.issue)
  }

  @MainActor
  func testDirtyFileCannotBeReplacedByLaunchSheet() async throws {
    let folder = URL.temporaryDirectory.appending(
      path: "Forcas-dirty-" + UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let ui = try await Self.makeLibrary(cache: folder, media: false)
    let doc = try XCTUnwrap(ui.store.files.document)
    ui.store.files.changed(true, in: doc.id)
    ui.create(RenderExamples.project)
    XCTAssertNil(ui.overlay)
    XCTAssertEqual(ui.store.files.document, doc)
    XCTAssertTrue(ui.store.files.dirty)
    ui.dismissFile()
    XCTAssertEqual(ui.overlay, .discard)
  }
}
