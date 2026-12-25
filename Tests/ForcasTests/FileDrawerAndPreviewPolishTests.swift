import AVKit
import AppKit
import ForcasChatUI
import OrcaProtocol
import PDFKit
import SwiftUI
import WebKit
import XCTest

@testable import Forcas
@testable import ForcasCore

private actor DrawerTransport: WorkspaceFileTransport, OrcaUnaryRpcTransport {
  static let terminal: JSONValue = [
    "handle": "a", "worktreeId": "main", "executionHostId": "lab-1", "ptyId": "demo",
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
            animateSpring(from: rect, to: .companion, duration: 0.26, bounce: 0.14, label: "Expand panel")
        }
    }
    """
  static let typeScript = """
    export type Change = "A" | "M"

    export interface FileEntry {
      path: string
      isDirectory: boolean
      change?: Change
    }

    // Keep folders first and sort numbered files naturally.
    const names = new Intl.Collator("en", { numeric: true })

    function compare(a: FileEntry, b: FileEntry): number {
      if (a.isDirectory !== b.isDirectory) {
        return a.isDirectory ? -1 : 1
      }
      return names.compare(a.path, b.path)
    }

    export function searchFiles(files: FileEntry[], query: string, limit = 100): FileEntry[] {
      const needle = query.trim().toLowerCase()
      const results = files.filter(entry => entry.path.toLowerCase().includes(needle))
      return results.sort(compare).slice(0, limit)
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
      case ["Sources", "Companion"]:
        ["NotchIsland.swift", "FilePreview.swift", "CompanionWin.swift", "FileSearch.ts"]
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
    case "FileSearch.ts": Data(Self.typeScript.utf8)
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
    if path.last == "FileSearch.ts" {
      return Self.typeScript.replacingOccurrences(of: "limit = 100", with: "limit = 50")
    }
    var lines = Self.source.components(separatedBy: "\n")
    lines.replaceSubrange(5...8, with: ["    var bot: Bot?", "    var project: Project?"])
    return lines.joined(separator: "\n")
  }

  func status() -> [String: String] {
    [
      "Sources/Companion/NotchIsland.swift": "M", "Sources/Transport/RemoteCache.swift": "A",
      "Sources/Companion/FilePreview.swift": "A", "Sources/Companion/FileSearch.ts": "M",
      "Package.swift": "M"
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
      (CGFloat(44), "lab-1 (SSH)", "Git status"),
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
  func testFilePreviewFrameworkLinks() throws {
    // Inspect the app's link paths, since macOS can load unrelated frameworks in the XCTest process.
    let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let binary = try Data(contentsOf: products.appending(path: "Forcas"), options: .mappedIfSafe)
    func links(_ framework: String) -> Bool {
      binary.range(of: Data("/\(framework).framework/".utf8)) != nil
    }
    XCTAssertTrue(links("WebKit"))
    XCTAssertTrue(links("PDFKit"))
    XCTAssertFalse(links("QuickLook"))
    XCTAssertFalse(links("QuickLookUI"))
  }

  @MainActor
  private func waitForDocument(_ id: UUID, in bridge: EditorBridge) async throws {
    for _ in 0..<160 where bridge.presented != id { try await Task.sleep(for: .milliseconds(25)) }
    XCTAssertEqual(bridge.presented, id)
  }

  @MainActor
  private func hostWindow(_ view: NSView, size: CGSize) -> NSWindow {
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    view.layoutSubtreeIfNeeded()
    return window
  }

  @MainActor
  func testOfflineSyntaxColorsInBothAppearances() async throws {
    _ = NSApplication.shared
    let explorer = WorkspaceExplorer()
    let bridge = EditorBridge(explorer: explorer)
    let web = bridge.makeView()
    defer { CodeEditor.dismantleNSView(web, coordinator: bridge) }
    web.frame = CGRect(x: 0, y: 0, width: 540, height: 280)
    let samples = [
      ("App.swift", "struct App { func label() -> String { return \"test\" } }\n// count\nlet count = 4"),
      ("api.ts", "export const title: string = 'Local'\nconst count = 42"),
      ("config.json", #"{"name":"Local","count":42,"enabled":true}"#),
      ("main.py", "def label(count: int):\n    return 'Local' + str(count + 3)"),
      ("README.md", "# Local editor\n*Text* and `code`\n```ts\nconst count = 42\n```"),
      ("module.js", "export function label() { return 'Local' }"),
      ("module.mjs", "export const count = 2"),
      ("view.jsx", "const title = <h1 id='title'>Local</h1>"),
      ("view.tsx", "const title: JSX.Element = <h1 id='title'>Local</h1>"),
      ("lib.rs", "pub fn answer() -> i32 { 42 }"),
      ("main.go", "package main\nfunc main() { println(42) }"),
      ("index.html", #"<div id="main">Local</div>"#),
      ("layout.css", ".box { width: 40px; color: red }"),
      ("config.yml", "author: 'Local'\nversion: 1"),
      ("Cargo.toml", "[app]\nname = 'Local'"),
      ("run.bash", #"if true; then echo "Hello"; fi"#),
      (".zshrc", #"export NAME="Local""#),
      ("get.sql", "SELECT name FROM users WHERE id = 5"),
      ("main.c", "int main(void) { return 0; }"),
      ("file.cpp", "constexpr int value = 42;"),
      ("data.xml", #"<data id="one"/>"#),
      ("Info.plist", #"<plist version="1.0"><true/></plist>"#),
      ("edit.diff", "@@ -1 +1 @@\n-old\n+new")
    ]
    // GitHub gives the names and the numbers of JSON the same blue.
    let minimumColors = ["swift": 6, "ts": 4, "json": 2, "py": 4, "md": 4]
    let probe = #"""
      (() => {
        const content = document.querySelector(".cm-content")
        const base = getComputedStyle(content).color
        const colors = [...content.querySelectorAll("span[class]")].map(s => getComputedStyle(s).color)
        return JSON.stringify([...new Set(colors.filter(color => color !== base))].sort())
      })()
      """#
    for (file, source) in samples {
      let doc = WorkspaceDocument(
        path: [file], content: .text(source, markers: [:]), url: nil,
        cached: false, bytes: source.utf8.count)
      var light: [JSONValue] = []
      for dark in [false, true] {
        bridge.update(doc, dark: dark, saveRequest: 0)
        try await waitForDocument(doc.id, in: bridge)
        let result = try await OffscreenTests.inspect(web, probe)
        let colors = try XCTUnwrap(JSONValue.decode(from: result).arrayValue)
        XCTAssertGreaterThanOrEqual(
          colors.count, minimumColors[doc.suffix] ?? 2, "\(file), dark=\(dark): \(result)")
        if dark {
          XCTAssertNotEqual(colors, light, file)
        } else {
          light = colors
        }
      }
    }
    XCTAssertTrue(web.url?.isFileURL == true)
    let local = try await OffscreenTests.inspect(
      web,
      "String([...document.scripts, ...performance.getEntriesByType('resource')].every(x => (x.src || x.name).startsWith('file:')))"
    )
    XCTAssertEqual(local, "true")
  }

  /// The editor bundles Elyx's generated `tokens.css` directly instead of hand-copying hex values.
  @MainActor
  func testEditorPageRepeatsTheSyntaxTokens() throws {
    let htmlURL = try XCTUnwrap(AppResources.url("index", extension: "html", folder: "Editor"))
    let html = try String(contentsOf: htmlURL, encoding: .utf8)
    XCTAssertTrue(html.contains(#"href="./editor.css""#))
    XCTAssertFalse(
      html.contains("#ffffff"),
      "Editor index.html should consume Elyx tokens instead of hand-copied hex colors")

    let cssURL = try XCTUnwrap(AppResources.url("editor", extension: "css", folder: "Editor"))
    let css = try String(contentsOf: cssURL, encoding: .utf8)

    func block(_ selector: String) throws -> [String: String] {
      let range = try XCTUnwrap(css.range(of: selector + "{") ?? css.range(of: selector + " {"))
      let body = try XCTUnwrap(css[range.upperBound...].split(separator: "}").first)
      let entry = /--elyx-syntax-([\w-]+):\s*([^;}]+)/
      return Dictionary(uniqueKeysWithValues: body.matches(of: entry).map { (String($0.1), String($0.2)) })
    }
    let lightBlock = try block("[data-theme=light]")
    let darkBlock = try block("[data-theme=dark]")
    func parseColor(_ raw: String) -> [Double] {
      let trimmed = raw.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("#") {
        let hex = Array(trimmed.dropFirst())
        func byte(_ a: Character, _ b: Character) -> Double? {
          Int(String([a, b]), radix: 16).map(Double.init)
        }
        switch hex.count {
        case 3:
          if let r = byte(hex[0], hex[0]), let g = byte(hex[1], hex[1]), let b = byte(hex[2], hex[2]) {
            return [r, g, b, 1]
          }
        case 4:
          if let r = byte(hex[0], hex[0]), let g = byte(hex[1], hex[1]),
            let b = byte(hex[2], hex[2]), let a = byte(hex[3], hex[3])
          {
            return [r, g, b, a / 255]
          }
        case 6:
          if let r = byte(hex[0], hex[1]), let g = byte(hex[2], hex[3]), let b = byte(hex[4], hex[5]) {
            return [r, g, b, 1]
          }
        case 8:
          if let r = byte(hex[0], hex[1]), let g = byte(hex[2], hex[3]),
            let b = byte(hex[4], hex[5]), let a = byte(hex[6], hex[7])
          {
            return [r, g, b, a / 255]
          }
        default: break
        }
      }
      let numbers = trimmed.matches(of: /[\d.]+/).compactMap { Double($0.0) }
      if numbers.count >= 4, trimmed.contains("%") {
        return [numbers[0], numbers[1], numbers[2], numbers[3] / 100]
      }
      return numbers
    }
    func resolveColor(_ name: String, in table: [String: String]) throws -> [Double] {
      let raw = try XCTUnwrap(table[name], name).trimmingCharacters(in: .whitespaces)
      if let alias = raw.wholeMatch(of: /var\(--elyx-syntax-([\w-]+)\)/) {
        return try resolveColor(String(alias.1), in: table)
      }
      return parseColor(raw)
    }

    for (table, scheme) in [(lightBlock, ColorScheme.light), (darkBlock, ColorScheme.dark)] {
      let glass = ForcasChatUI.Glass(scheme)
      let tokens: [(String, Color)] = [
        ("bg", glass.syntaxBg), ("active", glass.syntaxActive), ("ink", glass.syntaxInk),
        ("gutter", glass.syntaxGutter), ("comment", glass.syntaxComment), ("keyword", glass.syntaxKeyword),
        ("string", glass.syntaxString), ("number", glass.syntaxNumber), ("function", glass.syntaxFunction),
        ("type-name", glass.syntaxTypeName), ("definition", glass.syntaxDefinition),
        ("property", glass.syntaxProperty), ("tag", glass.syntaxTag), ("added", glass.syntaxAdded),
        ("modified", glass.syntaxModified), ("selection", glass.syntaxSelection)
      ]
      for (name, color) in tokens {
        let channels = try resolveColor(name, in: table)
        XCTAssertGreaterThanOrEqual(channels.count, 3, "\(name) in \(scheme)")
        let srgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
        let expected = [srgb.redComponent * 255, srgb.greenComponent * 255, srgb.blueComponent * 255]
        for index in 0..<3 {
          XCTAssertEqual(
            channels[index], expected[index], accuracy: 1.0, "\(name) channel \(index) in \(scheme)")
        }
        if channels.count >= 4 {
          XCTAssertEqual(
            channels[3], Double(srgb.alphaComponent), accuracy: 0.01, "\(name) alpha in \(scheme)")
        }
      }
    }
  }

  @MainActor
  func testLineWrapPreservesEditsSelectionAndScrollPosition() async throws {
    _ = NSApplication.shared
    let explorer = WorkspaceExplorer()
    let bridge = EditorBridge(explorer: explorer)
    let web = bridge.makeView()
    defer { CodeEditor.dismantleNSView(web, coordinator: bridge) }
    let container = NSScrollView(frame: CGRect(x: 0, y: 0, width: 340, height: 190))
    container.hasHorizontalScroller = true
    container.hasVerticalScroller = true
    web.frame = container.bounds
    container.documentView = web
    let window = hostWindow(container, size: container.frame.size)
    defer { window.close() }
    let text = (1...18).map { line in
      let value = line == 2 || line == 8 ? String(repeating: "word ", count: 20) : "short"
      return "let row\(line) = \"\(value)\""
    }.joined(separator: "\n")
    let doc = WorkspaceDocument(
      path: ["View.swift"], content: .text(text, markers: [8: "M"]), url: nil, cached: false,
      bytes: text.utf8.count)
    bridge.update(doc, dark: false, saveRequest: 0)
    try await waitForDocument(doc.id, in: bridge)
    XCTAssertFalse(container.hasVerticalScroller)
    XCTAssertFalse(container.hasHorizontalScroller)

    let edit = #"""
      (() => {
        const content = document.querySelector(".cm-content")
        const scroller = document.querySelector(".cm-scroller")
        content.querySelector(".cm-line").append(" // edited")
        content.dispatchEvent(new InputEvent("input", {bubbles:true}))
        return String(!content.classList.contains("cm-lineWrapping") &&
          scroller.scrollWidth > scroller.clientWidth && scroller.scrollHeight > scroller.clientHeight)
      })()
      """#
    let overflowing = try await OffscreenTests.inspect(web, edit)
    XCTAssertEqual(overflowing, "true")
    let select = #"""
      (() => {
        const content = document.querySelector(".cm-content")
        document.hasFocus = () => true
        content.focus()
        const token = content.querySelectorAll(".cm-line")[7].querySelector("span")
        document.getSelection().collapse(token.firstChild, 2)
        document.dispatchEvent(new Event("selectionchange"))
        delete document.hasFocus
        return String(document.getSelection().anchorOffset)
      })()
      """#
    let offset = try await OffscreenTests.inspect(web, select)
    XCTAssertEqual(offset, "2")
    // WebKit may reveal the caret after selectionchange. Establish the initial scroll position
    // across separate event-loop turns before testing wrap. Never scroll again during the test.
    let position = #"""
      (() => {
        const lines = document.querySelectorAll(".cm-content .cm-line")
        const scroller = document.querySelector(".cm-scroller")
        if (!lines[7].classList.contains("cm-activeLine")) return "pending"
        const delta = lines[4].getBoundingClientRect().top - scroller.getBoundingClientRect().top
        if (delta === 0 && scroller.scrollLeft === 40) return "ready"
        scroller.scrollTo(40, scroller.scrollTop + delta)
        return "positioning"
      })()
      """#
    var stable = 0
    for _ in 0..<80 {
      let result = try await OffscreenTests.inspect(web, position)
      stable = result == "ready" ? stable + 1 : 0
      if stable == 3 { break }
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertEqual(stable, 3, "The selected line and scroll position must settle before wrapping")
    let inspect = #"""
      (() => {
        const content = document.querySelector(".cm-content")
        const scroller = document.querySelector(".cm-scroller")
        const lines = [...content.querySelectorAll(".cm-line")]
        const active = content.querySelector(".cm-activeLine")
        const selection = document.getSelection()
        const bar = document.querySelector(".cm-stripes .modified")
        const rect = e => e.getBoundingClientRect()
        return JSON.stringify({
          wrapped: content.classList.contains("cm-lineWrapping"),
          code: lines.map(el => el.textContent).join("\n"),
          cursor: active === lines[7] && active.contains(selection.anchorNode) && selection.anchorOffset === 2,
          stripe: rect(bar).top === rect(active).top && rect(bar).height === rect(active).height,
          tall: rect(active).height > 24,
          anchor: rect(lines[4]).top - rect(scroller).top,
          left: scroller.scrollLeft,
          fits: scroller.scrollWidth === scroller.clientWidth,
          hidden: scroller.offsetWidth === scroller.clientWidth && scroller.offsetHeight === scroller.clientHeight &&
            [...document.querySelectorAll("html,body,.cm-editor,.cm-scroller")].every(el =>
              getComputedStyle(el).scrollbarWidth === "none" ||
              getComputedStyle(el, "::-webkit-scrollbar").display === "none")
        })
      })()
      """#
    let edited = text.replacingOccurrences(of: "row1 = \"short\"", with: "row1 = \"short\" // edited")
    for wrap in [false, true, false] {
      bridge.update(doc, dark: wrap, saveRequest: 0, wrapLines: wrap)
      let result = try await OffscreenTests.inspect(web, inspect)
      let state = try JSONValue.decode(from: result)
      XCTAssertEqual(state["wrapped"]?.boolValue, wrap)
      XCTAssertEqual(state["tall"]?.boolValue, wrap)
      XCTAssertEqual(state["fits"]?.boolValue, wrap)
      XCTAssertEqual(state["code"]?.stringValue, edited)
      XCTAssertEqual(state["cursor"], true)
      XCTAssertEqual(state["stripe"], true)
      XCTAssertEqual(state["hidden"], true)
      XCTAssertEqual(state["anchor"]?.intValue, 0)
      XCTAssertEqual(state["left"]?.intValue, wrap ? 0 : 40)
    }
  }

  @MainActor
  func testDocumentSurfaceKeepsWrappingAcrossFiles() async throws {
    _ = NSApplication.shared
    let explorer = WorkspaceExplorer()
    func document(_ name: String) -> WorkspaceDocument {
      let text = String(repeating: "word ", count: 20)
      return WorkspaceDocument(
        path: [name], content: .text(text, markers: [:]), url: nil, cached: false, bytes: text.utf8.count)
    }
    func surface(_ doc: WorkspaceDocument, wrap: Bool) -> some View {
      DocumentSurface(document: doc, explorer: explorer, wrapLines: wrap)
        .environment(\.allowsRuntimeRequests, false)
    }
    let first = document("App.swift")
    let second = document("notes.txt")
    let host = NSHostingView(rootView: surface(first, wrap: false))
    host.sizingOptions = []
    let window = hostWindow(host, size: CGSize(width: 340, height: 190))
    defer { window.close() }
    let web = try XCTUnwrap(find(WKWebView.self, in: host))
    let bridge = try XCTUnwrap(web.navigationDelegate as? EditorBridge)
    for (doc, wrap) in [(first, false), (first, true), (second, true), (second, false)] {
      host.rootView = surface(doc, wrap: wrap)
      host.layoutSubtreeIfNeeded()
      try await waitForDocument(doc.id, in: bridge)
      XCTAssertTrue(find(WKWebView.self, in: host) === web)
      let wrapped = try await OffscreenTests.inspect(
        web, "String(!!document.querySelector('.cm-lineWrapping'))")
      XCTAssertEqual(wrapped, String(wrap))
    }
  }

  @MainActor
  func testFileTreeScrollsWithoutNativeScrollers() async throws {
    let ui = try await RenderExamples.window(.projects)
    let files = ui.store.files
    await files.bind(.init(transport: DrawerTransport(pdf: Data()), host: "sample", root: "/work"))
    let tree = FileTree(ui: ui, store: ui.store, explorer: files)
      .environment(\.allowsRuntimeRequests, false)
    let host = NSHostingView(rootView: tree)
    host.sizingOptions = []
    let window = hostWindow(host, size: CGSize(width: 208, height: 100))
    defer { window.close() }
    let scroll = try XCTUnwrap(find(NSScrollView.self, in: host))
    XCTAssertFalse(scroll.hasVerticalScroller)
    XCTAssertFalse(scroll.hasHorizontalScroller)
    let clip = scroll.contentView
    let before = clip.bounds.minY
    clip.scroll(to: CGPoint(x: 0, y: before + 30))
    XCTAssertNotEqual(clip.bounds.minY, before)
  }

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
    let scroll = try XCTUnwrap(reader.view.documentView?.enclosingScrollView)
    let before = scroll.contentView.bounds.minY
    scroll.contentView.scroll(to: CGPoint(x: 0, y: before + 30))
    scroll.reflectScrolledClipView(scroll.contentView)
    XCTAssertNotEqual(scroll.contentView.bounds.minY, before)
    XCTAssertFalse(scroll.hasVerticalScroller)
    XCTAssertFalse(scroll.hasHorizontalScroller)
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
    XCTAssertFalse(scroll.hasVerticalScroller)
    XCTAssertFalse(scroll.hasHorizontalScroller)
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
      ("editor", "NotchIsland.swift"), ("typescript", "FileSearch.ts"),
      ("media", "architecture.pdf"), ("binary", "build.zip")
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
        .init(transport: transport, host: "lab-1", root: "/work/Forcas", cache: .init(directory: folder)))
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
    XCTAssertFalse(ui.wrapLines)
    defer { ui.wrapLines = false }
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
    XCTAssertEqual(ui.anchors["drawer"], CGRect(x: 872, y: 0, width: 208, height: 632))
    OffscreenTests.checkScrollers(in: host, scene: scene)
    if let doc = ui.store.files.document, doc.text != nil {
      let web = try XCTUnwrap(find(WKWebView.self, in: host))
      let bridge = try XCTUnwrap(web.navigationDelegate as? EditorBridge)
      try await waitForDocument(doc.id, in: bridge)
      if scene == "editor" {
        try await OffscreenTests.checkEditor(web, scheme: scheme)
        try await verifyEditor(web, files: ui.store.files)
      }
      // Allow the hidden web process to commit its painted cursor layer to the host.
      try await Task.sleep(for: .milliseconds(120))
      try export(host, scene: scene, scheme: scheme)
      // Exercise the live header, CompanionFrame and editor together, including the reverse toggle.
      let actions = try XCTUnwrap(ui.anchors["headerActions"])
      let wrap = CGPoint(x: actions.minX + 16, y: actions.midY)
      let isWrapped = "String(!!document.querySelector('.cm-lineWrapping'))"
      let initial = try await OffscreenTests.inspect(web, isWrapped)
      XCTAssertEqual(initial, "false")
      for enabled in [true, false] {
        try clickCompanion(host, at: wrap)
        XCTAssertEqual(ui.wrapLines, enabled)
        host.layoutSubtreeIfNeeded()
        for _ in 0..<40 {
          if try await OffscreenTests.inspect(web, isWrapped) == String(enabled) { break }
          try await Task.sleep(for: .milliseconds(25))
        }
        let actual = try await OffscreenTests.inspect(web, isWrapped)
        XCTAssertEqual(actual, String(enabled))
        XCTAssertTrue(find(WKWebView.self, in: host) === web)
        XCTAssertEqual(bridge.presented, doc.id)
        if enabled {
          let tall = try await OffscreenTests.inspect(
            web, "String([...document.querySelectorAll('.cm-line')].some(row => row.offsetHeight > 24))")
          XCTAssertEqual(tall, "true")
          try await Task.sleep(for: .milliseconds(120))
          try export(host, scene: scene + "-wrapped", scheme: scheme)
        }
      }
      return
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
    try export(host, scene: scene, scheme: scheme)
  }

  @MainActor
  private func export(_ host: NSView, scene: String, scheme: ColorScheme) throws {
    guard let path = ProcessInfo.processInfo.environment["FORCAS_FILE_DRAWER_RENDER_DIR"] else { return }
    let bounds = host.bounds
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
          gutter.getBoundingClientRect().left === 0 &&
          gutter.getBoundingClientRect().width <= 28 &&
          getComputedStyle(gutter.lastElementChild).paddingLeft === "6px" &&
          getComputedStyle(gutter.lastElementChild).fontVariantNumeric === "tabular-nums" &&
          getComputedStyle(gutter.lastElementChild).textAlign === "right" &&
          gutter.getBoundingClientRect().right === stripe.getBoundingClientRect().left &&
          stripe.getBoundingClientRect().width === 2 &&
          stripe.getBoundingClientRect().right === first.getBoundingClientRect().left
        )
      })()
      """#
    let valid = try await OffscreenTests.inspect(web, command)
    XCTAssertEqual(valid, "true")
    for _ in 0..<40 where files.location != "Ln 12, Col 24" {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(files.location, "Ln 12, Col 24")
    let active = try await OffscreenTests.inspect(
      web, "String(document.querySelector('.cm-activeLine').getBoundingClientRect().top)")
    XCTAssertEqual(active, "276")
  }
}
