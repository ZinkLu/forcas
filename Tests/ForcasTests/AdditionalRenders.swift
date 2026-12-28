import ForcasChatUI
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

extension OffscreenTests {
  @MainActor
  func testPortOwnershipAndFrostedBackdrop() async throws {
    let rows = [
      PortMapping(id: "owned", host: "lab-1", local: 4187, remote: 4187, managed: true),
      PortMapping(id: "external", host: "lab-1", local: 8080, remote: 8000, managed: false)
    ]
    let controls = VStack(spacing: 4) {
      ForEach(rows) { item in
        PortForwardRow(item: item) { XCTFail("Rendering must never close a port") }
      }
    }.padding(12).frame(width: 344).panelSurface(radius: 16)
      .background {
        // A sharp luminance boundary must not show through either appearance.
        HStack(spacing: 0) {
          Color.black
          Color.white
        }.padding(16)
      }
    for scheme in [ColorScheme.light, .dark] {
      let bitmap = try await render(
        "port-actions", scheme: scheme, size: .init(width: 344, height: 100), controls)
      let left = try XCTUnwrap(bitmap.colorAt(x: 80, y: 50)?.usingColorSpace(.deviceRGB))
      let right = try XCTUnwrap(bitmap.colorAt(x: 260, y: 50)?.usingColorSpace(.deviceRGB))
      XCTAssertEqual(left.greenComponent, right.greenComponent, accuracy: 0.005)
      func redPixels(in yRange: Range<Int>) -> Int {
        var count = 0
        for y in yRange {
          for x in 300..<324 {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            if color.redComponent - color.greenComponent > 0.20 { count += 1 }
          }
        }
        return count
      }
      XCTAssertGreaterThan(redPixels(in: 18..<42), 8)
      XCTAssertEqual(redPixels(in: 58..<82), 0)
    }
  }

  @MainActor
  func testRetainedGroupsShowOnlyContextAndGroupControls() async throws {
    for mode in [CompanionMode.projects, .term] {
      let ui = try await RenderExamples.window(mode, empty: true)
      let target: CompanionTarget
      let store = ui.store
      if mode == .projects {
        target = try XCTUnwrap(store.snapshot.projects.first?.branches.last?.id)
      } else {
        let last = try XCTUnwrap(store.snapshot.terminals.last)
        target = last.id
        let terminals = Array(store.snapshot.terminals.dropLast()) + [CompanionGroup(header: last.header)]
        store.snapshot = .init(terminals: terminals, hosts: RenderExamples.hosts)
      }
      let key = try XCTUnwrap(target.groupKey)
      let ticket = store.retention.sidebarAction()
      store.retention.didClose(key, remaining: 0, action: ticket)
      store.selection = target
      XCTAssertEqual(store.retainedContext, target)
      for scheme in [ColorScheme.light, .dark] {
        try await render(
          mode == .projects ? "retained-worktree" : "retained-host", scheme: scheme,
          size: ui.companion.size, CompanionScene(ui: ui))
        XCTAssertEqual(ui.anchors["sheetHeader"], CGRect(x: 240, y: 0, width: 624, height: 44))
      }
      store.sidebarAction()
      XCTAssertNil(store.retainedContext)
      XCTAssertNil(store.selection)
    }
  }

  @MainActor
  func testNativeChatRichMarkdownAndStreamingControls() async throws {
    let ui = try await RenderExamples.window(.bots)
    for streaming in [false, true] {
      let markdown =
        streaming
        ? "Rendering the **updated timeline**. The status stays visible while the assistant streams."
        : """
        ### Run results

        | Suite | Passed | Skipped |
        | :--- | ---: | ---: |
        | Protocol | 48 | 0 |
        | Core | 104 | 2 |

        ```swift
        let selection = model.next(after: last)
        ```
        """
      let item = OrcaChatItem(
        itemId: "main", sequence: 2, kind: .assistantMessage(text: markdown, isStreaming: streaming))
      let thought = OrcaChatItem(
        itemId: "reason", sequence: 1,
        kind: .reasoning(
          text:
            "Checking the layout after the file drawer expands. The header controls share a center line with the traffic lights.",
          isStreaming: streaming))
      let rows = [ChatRow(item: thought), ChatRow(item: item)]
      var composer = ChatComposerState()
      composer.catalog = OrcaModelCatalog([
        "current": ["permissionMode": "full-access", "interactionMode": "plan", "fastMode": true],
        "fastModeSupport": ["supported": true]
      ])
      composer.contextUsage = .init(percent: 100)
      composer.modelLabel = "Extended reasoning model with a long identifier"
      composer.effortLabel = "High"
      composer.canAttach = true
      composer.changeOptions = true
      composer.canSend = !streaming
      composer.working = streaming
      composer.canStop = streaming
      composer.canSteer = streaming
      composer.offersSteer = streaming
      composer.canQueue = streaming
      composer.offersQueue = streaming
      let turn = ChatTurnIndicator(
        working: streaming, activity: "Reading", start: Date(), streamingItem: streaming ? item.id : nil)
      let body = TestConversation(
        rows: rows, turn: turn,
        text: .constant("@\"Sources/Forcas/Files/Latest File.swift\" $review Check the layout."),
        composer: composer
      )
      for scheme in [ColorScheme.light, .dark] {
        try await render(
          streaming ? "streaming" : "markdown", scheme: scheme, size: ui.companion.size,
          CompanionFrame(ui: ui) { body })
      }
    }
  }
}
