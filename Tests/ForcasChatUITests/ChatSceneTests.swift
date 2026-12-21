import AppKit
import OrcaProtocol
import SwiftUI
import WebKit
import XCTest

@testable import ForcasChatUI

/// Opt in to PNG output with FORCAS_CHAT_SCENE_RENDER_DIR pointing outside the source tree.
final class ChatSceneTests: XCTestCase {
  @MainActor private final class Trigger {
    var frame = CGRect.zero
    var id: UUID?
  }

  @MainActor
  func testShortHistoryKeepsAConstantTriggerAboveComposer() async throws {
    _ = NSApplication.shared
    try await render(.short, scheme: .light, tier: .solid, directory: nil)
  }

  @MainActor
  func testTranscriptWithoutAnEditorLeavesSixteenPoints() async throws {
    _ = NSApplication.shared
    let trigger = Trigger()
    let row = ChatRow(
      item: .init(
        itemId: "visual", sequence: 1,
        kind: .assistantMessage(text: #"::orca-visual{file="plot.html"}"#, isStreaming: false)))
    let bounds = CGRect(x: 0, y: 0, width: 624, height: 360)
    let root = ChatTranscript(rows: [row]).frame(width: bounds.width, height: bounds.height)
      .overlayPreferenceValue(VisualAnchors.self) { anchors in
        GeometryReader { proxy in
          if let anchor = anchors.first {
            Color.clear.onChange(of: proxy[anchor.value], initial: true) { _, rect in trigger.frame = rect }
          }
        }
      }
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer {
      window.contentView = nil
      window.close()
    }
    host.frame = bounds
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(bounds.maxY - trigger.frame.maxY, 16, accuracy: 0.5)
  }

  @MainActor
  func testChatScenes() async throws {
    guard let path = ProcessInfo.processInfo.environment["FORCAS_CHAT_SCENE_RENDER_DIR"],
      path.hasPrefix("/")
    else { return }
    _ = NSApplication.shared
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    // An unshown NSWindow cannot sample the WindowServer blur behind overlapping text.
    // Exercise the calibrated within-window material for those two panels.
    for scheme in [ColorScheme.light, .dark] {
      for scene in Scene.allCases {
        let tier: GlassTier = scene == .hover || scene == .popup ? .frost : .supported
        try await render(scene, scheme: scheme, tier: tier, directory: directory)
      }
    }
  }

  private enum Scene: String, CaseIterable {
    case main, running, roster, approvals, short, hover, popup
  }

  @MainActor private func render(
    _ scene: Scene, scheme: ColorScheme, tier: GlassTier, directory: URL?
  ) async throws {
    let trigger = Trigger()
    let visuals = VisualPresenter()
    let size = CGSize(width: 624, height: 588)
    let bounds = CGRect(origin: .zero, size: size)
    var callbacks = WorkerFixtures.callbacks()
    callbacks.disclosures = .constant(["workerDock": scene == .roster])
    callbacks.readVisual = { _ in Self.chart }
    let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/Forcas/Resources/Assets")
    callbacks.workerIcon = { agent, _ in
      guard ["claude", "codex"].contains(agent),
        let image = NSImage(contentsOf: resources.appendingPathComponent(agent + ".svg"))
      else { return nil }
      return Image(nsImage: image)
    }
    let root = try conversation(scene, callbacks: callbacks)
      .frame(width: size.width, height: size.height)
      .background(Glass(scheme).sheet).background(Glass(scheme).shell)
      .environment(\.colorScheme, scheme).environment(\.locale, Locale(identifier: "en_US"))
      .environment(\.glassTier, tier).environment(\.pauseActivityAnimation, true)
      .environment(\.visualPresenter, visuals)
      .overlayPreferenceValue(VisualAnchors.self) { anchors in
        GeometryReader { proxy in
          if let anchor = anchors.first {
            Color.clear.onChange(of: proxy[anchor.value], initial: true) { _, frame in
              trigger.id = anchor.key
              trigger.frame = frame
            }
          }
        }.allowsHitTesting(false)
      }
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    host.wantsLayer = true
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
    try await Task.sleep(for: .milliseconds(220))
    host.layoutSubtreeIfNeeded()
    if scene == .short || scene == .hover || scene == .popup {
      let original = trigger.frame
      XCTAssertEqual(original.height, VisualGeometry.trigger, accuracy: 0.5)
      XCTAssertEqual(original.width, 592, accuracy: 0.5)
      XCTAssertGreaterThan(original.maxY, 460)
      XCTAssertLessThanOrEqual(original.maxY, 504)
      XCTAssertNil(webView(in: host))
      let target = VisualTarget(
        id: try XCTUnwrap(trigger.id), file: "timings.html",
        title: "Transcript timings", callbacks: callbacks)
      if scene == .hover { visuals.preview(target) }
      if scene == .popup { visuals.open(target) }
      if scene != .short {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(240))
        host.layoutSubtreeIfNeeded()
        let web = try XCTUnwrap(webView(in: host))
        XCTAssertEqual(web.frame.width, scene == .popup ? 528 : 296, accuracy: 0.5)
        XCTAssertEqual(web.frame.height, scene == .popup ? 308 : 148, accuracy: 0.5)
        XCTAssertEqual(original, trigger.frame)
        for _ in 0..<100 where web.isLoading { try await Task.sleep(for: .milliseconds(30)) }
      }
    }
    let bitmap = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0))
    bitmap.size = size
    host.cacheDisplay(in: bounds, to: bitmap)
    // AppKit clears a liquid container's backdrop in an unshown window. Composite the
    // actual scroll layer underneath, in the same coordinates and at the same scale.
    if tier == .liquid, let document = history(in: host)?.documentView {
      let visible = document.visibleRect
      var rect = host.convert(visible, from: document)
      let rep = try XCTUnwrap(
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: Int(rect.width * 2), pixelsHigh: Int(rect.height * 2),
          bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
          bytesPerRow: 0, bitsPerPixel: 0))
      rep.size = rect.size
      document.cacheDisplay(in: visible, to: rep)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
      if host.isFlipped { rect.origin.y = bounds.height - rect.maxY }
      let context = try XCTUnwrap(NSGraphicsContext.current?.cgContext)
      context.setBlendMode(.destinationOver)
      context.draw(try XCTUnwrap(rep.cgImage), in: rect)
      NSColor(Glass(scheme).sheet).setFill()
      bounds.fill(using: .destinationOver)
      NSColor(Glass(scheme).shell).setFill()
      bounds.fill(using: .destinationOver)
      NSGraphicsContext.restoreGraphicsState()
    }
    // NSView's bitmap cache omits WebKit's remote layer. Capture the same live document separately.
    if let web = webView(in: host) {
      let config = WKSnapshotConfiguration()
      config.snapshotWidth = NSNumber(value: web.bounds.width * 2)
      let image = try await web.takeSnapshot(configuration: config)
      var rect = host.convert(web.bounds, from: web)
      if host.isFlipped { rect.origin.y = bounds.height - rect.maxY }
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
      NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).addClip()
      image.draw(in: rect)
      NSGraphicsContext.restoreGraphicsState()
    }
    if scene == .short {
      // Geometry can be correct while the first frame is still hidden awaiting an impossible snap.
      let rect = trigger.frame
      let ink = (Int(rect.minY * 2)..<Int(rect.maxY * 2)).contains { y in
        (56..<320).contains { x in
          guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.9 else { return false }
          return scheme == .light ? color.redComponent < 0.35 : color.redComponent > 0.75
        }
      }
      XCTAssertTrue(ink, "The anchored visual title must actually be visible")
    }
    guard let directory else { return }
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    XCTAssertGreaterThan(data.count, 2048)
    let name = scene.rawValue + (scheme == .light ? "-light" : "-dark") + "@2x.png"
    try data.write(to: directory.appendingPathComponent(name), options: .atomic)
  }

  @MainActor private func history(in node: NSView) -> NSScrollView? {
    if let scroll = node as? NSScrollView, scroll.bounds.width == 624 { return scroll }
    for child in node.subviews {
      if let found = history(in: child) { return found }
    }
    return nil
  }

  @MainActor private func webView(in node: NSView) -> WKWebView? {
    if let web = node as? WKWebView { return web }
    for child in node.subviews {
      if let found = webView(in: child) { return found }
    }
    return nil
  }

  @MainActor private func conversation(_ scene: Scene, callbacks: ChatCallbacks) throws -> some View {
    var state = ChatComposerState()
    state.agent = "codex"
    state.modelLabel = "GPT-5"
    state.effortLabel = "High"
    state.effort = "high"
    state.canAttach = true
    state.changeModel = true
    state.changeOptions = true
    state.supportsCompact = true
    state.canSend = true
    state.catalog = .init([
      "models": [["id": "gpt-5", "label": "GPT-5", "efforts": [["value": "high", "label": "High"]]]],
      "current": ["model": "gpt-5", "effort": "high", "permissionMode": "ask"],
      "contextUsage": ["current": ["used": ["percentage": 68, "usedTokens": 136000]]]
    ])
    state.contextWindow = 200_000
    var actions = ChatComposerActions()
    actions.dictate = {}
    var turn = ChatTurnIndicator()
    var queue: [OrcaQueueCard] = []
    var queueActions = QueueActions()
    queueActions.editable = { _ in true }
    queueActions.removable = { _ in true }
    queueActions.sendable = { _ in true }
    queueActions.pause = {}
    let request = ChatRow(
      item: .init(
        itemId: "request", sequence: 1,
        kind: .userMessage(text: "Compare transcript loading with the previous build.")))
    let visual = ChatRow(
      item: .init(
        itemId: "visual", sequence: 7,
        kind: .assistantMessage(
          text: #"::orca-visual{file="timings.html" title="Transcript timings"}"#, isStreaming: false)))
    let summary = ChatRow(
      item: .init(
        itemId: "summary", sequence: 6,
        kind: .assistantMessage(
          text: "History loading fell from 84 ms to 36 ms. Search stayed under 20 ms.", isStreaming: false)))
    var rows = [request, summary, visual]
    if scene == .main || scene == .running {
      let thinking = ChatRow(
        item: .init(
          itemId: "think", sequence: 2, kind: .reasoning(text: "Compare the results.", isStreaming: false)))
      let tool = try AgentFixtures.row(
        [
          "kind": "tool-call", "name": "Read", "state": "completed",
          "input": ["path": "timings.json"], "durationMs": 320
        ], "read")
      let approval = try AgentFixtures.row(
        [
          "kind": "approval", "title": "Run shell command",
          "detail": "swift test --filter ScrollRestorationTests",
          "options": [
            ["id": "once", "label": "Once", "intent": "allow_once"],
            ["id": "always", "label": "Always", "intent": "allow_always"],
            ["id": "deny", "label": "No", "intent": "reject_once"]
          ], "resolution": ["state": "pending"]
        ], "approval")
      rows = [
        request, thinking, tool, try AgentFixtures.start(), try AgentFixtures.link(),
        try AgentFixtures.row(AgentFixtures.mail(), "mail"), summary, visual
      ]
      if scene == .running {
        turn.working = true
        turn.activity = "Checking shortcuts"
        turn.start = Date().addingTimeInterval(-42)
        turn.workerState.dockAvailable = true
        turn.workerState.dock = try ["Mira", "Atlas", "Reed"].map {
          try WorkerFixtures.entry($0, state: "running", name: $0, task: "Check history")
        }
        state.working = true
        state.canQueue = true
        state.offersQueue = true
        state.canSteer = true
        state.offersSteer = true
        state.canStop = true
        rows.insert(
          ChatRow(
            item: .init(
              itemId: "diff", sequence: 4,
              kind: .toolCall(
                name: "Diff", state: "completed",
                inputSummary: "Sources/ForcasChatUI/Transcript/ChatTranscript.swift",
                outputPreview: "@@ -8,1 +8,2 @@\n-old\n+line\n+another"))), at: 3)
      } else {
        rows.append(ChatRow(item: approval.item, actionable: true))
      }
    } else if scene == .roster || scene == .approvals {
      turn = try WorkerFixtures.turn()
      turn.workerState.dock += [
        try WorkerFixtures.entry("d", state: "waiting", name: "Iris", task: "Review trace"),
        try WorkerFixtures.entry("e", state: "running", name: "Sage", task: "Check scroll anchors")
      ]
      rows = [
        request,
        ChatRow(
          item: .init(
            itemId: "answer", sequence: 3,
            kind: .assistantMessage(
              text: "The test plan is ready. Mira needs permission to proceed.", isStreaming: false)))
      ]
      if scene == .roster {
        turn.workerState.approvals = []
        turn.workerState.dock = try Self.dock()
      }
      if scene == .approvals {
        turn.workerState.approvals = [
          try WorkerFixtures.approval(
            "a", agent: "claude", task: "Test scroll restoration",
            summary: [
              "title": "Run the UI tests on this Mac to verify the restored scroll position.",
              "tool": "Shell", "detail": "swift test --filter ScrollRestorationTests"
            ]),
          try WorkerFixtures.approval(
            "b", name: "Atlas", task: "Compare history loading",
            summary: ["title": "Write file", "detail": "Reports/history.trace"])
        ]
        rows.append(
          try AgentFixtures.row(
            [
              "kind": "tool-call", "state": "completed", "name": "TodoWrite",
              "input": [
                "todos": [
                  ["content": "Collect traces", "status": "completed"],
                  ["content": "Verify scroll restoration", "status": "in_progress"],
                  ["content": "Review results"]
                ]
              ]
            ], "tasks"))
      }
    }
    if scene == .approvals || scene == .running {
      for (offset, text) in ["Attach the report to the pull request.", "Check the build log."].enumerated() {
        queue.append(
          try XCTUnwrap(
            OrcaQueueCard([
              "messageId": .string("queued-\(offset)"), "position": .int(Int64(offset + 1)),
              "state": "waiting",
              "body": [
                "kind": "message", "role": "user", "blocks": [["type": "text", "text": .string(text)]]
              ]
            ])))
      }
    }
    return Conversation(
      rows: rows, turn: turn, callbacks: callbacks,
      text: .constant(
        scene == .approvals
          ? "Compare the slowest run with main."
          : scene == .running ? "Include the keyboard test results." : ""),
      composer: state, actions: actions, queue: queue, queueActions: queueActions
    ) { EmptyView() }
  }

  private static func dock() throws -> [WorkerDockEntry] {
    let now = Date().timeIntervalSince1970 * 1_000
    let examples: [(String, String, String, String, String, Double)] = [
      ("Mira", "claude", "needs-you", "Test scroll restoration", "Can I run the UI tests on this Mac?", 68),
      ("Atlas", "codex", "needs-you", "Profile history loading", "Can I save the trace to Reports/?", 116),
      ("Reed", "claude", "running", "Test navigation", "Checking keyboard focus", 102),
      ("Leo", "codex", "waiting", "Check remote builds", "Waiting on the build host", 132),
      ("Finn", "codex", "failed", "Check the release build", "Build exited with code 1", 54)
    ]
    return try examples.enumerated().map { index, row in
      let (name, agent, state, task, note, duration) = row
      var value: [String: JSONValue] = [
        "id": .string("dock-\(index)"), "dispatchId": .string("run-\(index)"), "source": "source",
        "state": .string(state), "title": .string(task), "name": .string(name), "agent": .string(agent),
        "startedAt": .double(now - duration * 1_000), "stoppable": .bool(state == "running"),
        state == "needs-you" || state == "failed" ? "reason" : "progressNote": .string(note)
      ]
      if state == "failed" {
        value["settlement"] = "settled"
        value["changedAt"] = .double(now)
        value["resultId"] = "report"
      }
      return try XCTUnwrap(WorkerDockEntry(.object(value)))
    }
  }

  private static let chart = """
    <!doctype html><style>
    :root { color-scheme: light dark; font: 11px -apple-system; font-variant-numeric: tabular-nums }
    body { margin:0; height:100vh; display:grid; grid-template-rows:20px repeat(4,1fr);
           color:light-dark(#525866,#bac0ce); background:light-dark(#f5f7fb,#1c1f26) }
    div {display:grid; grid-template-columns: 56px auto 52px; gap: 8px; align-items:center; padding: 0 8px}
    b,i {display:block; height:6px; border-radius:4px; background:#98a3b8; margin:3px 0}
    i {background:light-dark(#454e67,#e4e7f0)}
    span {text-align:right} header {padding: 4px 8px}
    @media(min-width:400px){ body{ box-sizing:border-box; padding:12px; font-size:12px } b,i{height:10px} }
    </style><header>Baseline / Current · milliseconds</header>
    <div>History<section><b style="width:100%"></b><i style="width:43%"></i></section><span>84 / 36</span></div>
    <div>Diff<section><b style="width:67%"></b><i style="width:38%"></i></section><span>56 / 32</span></div>
    <div>Search<section><b style="width:35%"></b><i style="width:19%"></i></section><span>29 / 16</span></div>
    <div>Paint<section><b style="width:26%"></b><i style="width:15%"></i></section><span>22 / 13</span></div>
    """
}
