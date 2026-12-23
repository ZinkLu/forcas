import ForcasCore
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasChatUI

extension OffscreenTests {
  // The fixture has a blank transcript, a 44 pt header and a tall draft beginning at y=424.
  // Assert actual contrast on the rendered bitmap so clipping or a lost alignment guide fails.
  @MainActor
  static func checkComposerMenu(in bitmap: NSBitmapImageRep, name: String, scheme: ColorScheme) {
    let start: (Int, Int)
    switch name {
    case "composer-permissions": start = (264, 256)
    // These two stand on their controls, in the middle of the toolbar.
    case "composer-harness": start = (452, 140)
    default: start = (584, 324)
    }
    func ink(_ y: Range<Int>) -> Int {
      var count = 0
      for row in y {
        for column in start.0..<(start.0 + 176) {
          guard let pixel = bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB) else { continue }
          if scheme == .dark ? pixel.greenComponent > 0.55 : pixel.greenComponent < 0.55 { count += 1 }
        }
      }
      return count
    }
    XCTAssertGreaterThan(ink(start.1..<(start.1 + 24)), 20, "The first line must be above the draft")
    XCTAssertGreaterThan(ink(348..<408), 20, "Menu choices must be above the draft")
    XCTAssertEqual(ink(417..<423), 0, "Leave a gap between the menu and draft")
  }

  @MainActor
  func testComposerMenusWithTallDraftAndAttachments() async throws {
    let ui = try await RenderExamples.window(.bots)
    var composer = ChatComposerState()
    let models: [JSONValue] = (1...17).map { index in
      [
        "id": .string("model-\(index)"), "label": .string("Model \(index)"),
        "supportsFastMode": true, "serviceTiers": [["value": "standard"], ["value": "priority"]],
        "efforts": [["value": "low"], ["value": "medium"], ["value": "high"], ["value": "max"]]
      ]
    }
    composer.catalog = .init([
      "models": .array(models), "fastModeSupport": ["supported": true],
      "current": [
        "model": "model-15", "permissionMode": "ask", "interactionMode": "plan",
        "effort": "high", "fastMode": true, "serviceTier": "priority"
      ]
    ])
    composer.contextUsage = .init(percent: 84, tokens: 84000)
    composer.agent = "codex"
    composer.canSend = true
    composer.canAttach = true
    composer.changeOptions = true
    composer.changeModel = true
    composer.effort = "high"
    composer.customSelection = true
    composer.supportsCompact = true
    composer.images = [.init(id: UUID(), title: "Light.png"), .init(id: UUID(), title: "Dark.png")]
    let draft = "Review these changes.\n1. Window sizes\n2. Typography\n3. Toolbar\n4. Dialogs\n5. Files"
    for (label, menu) in [
      ("harness", ComposerMenu.harness), ("permissions", .permission), ("context", .context)
    ] {
      for scheme in [ColorScheme.light, .dark] {
        let view = CompanionFrame(ui: ui) {
          VStack(spacing: 0) {
            Spacer(minLength: 0)
            ChatComposer(text: .constant(draft), state: composer, initialMenu: menu)
          }.padding(.horizontal, 16).padding(.bottom, 12)
        }
        try await render("composer-" + label, scheme: scheme, size: ui.companion.size, view)
      }
    }
  }
}
