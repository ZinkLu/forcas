import XCTest

@testable import OrcaProtocol

final class TerminalPaletteTests: XCTestCase {
  func testColoursAreReadInEveryFormAHostSends() {
    XCTAssertEqual(TerminalTint(css: "#2E3434")?.hex, "#2e3434")
    XCTAssertEqual(TerminalTint(css: "#fff")?.hex, "#ffffff")
    XCTAssertEqual(
      TerminalTint(css: "rgba(7, 8, 11, 0.5)"), TerminalTint(red: 7, green: 8, blue: 11, alpha: 128))
    XCTAssertEqual(TerminalTint(css: "rgb(7 8 11)")?.hex, "#07080b")
    XCTAssertEqual(TerminalTint(css: "rgb(7 8 11 / 50%)")?.alpha, 128)
    XCTAssertEqual(TerminalTint(css: "#11223380")?.alpha, 128)
    for text in ["", "#12", "#12345", "#gggggg", "#+1+1+1", "red", "rgba(1,2)", "rgb(a,b,c)", "rgb(1,2,3"] {
      XCTAssertNil(TerminalTint(css: text), text)
    }
    XCTAssertNil(TerminalTint(css: nil))
  }

  func testTextIsCorrectedOnlyBelowTheFloorAndBlocksNever() {
    let light = TerminalPalette.light
    XCTAssertEqual(light.minimumContrast, 4.5)
    let corrected = [2: "#3f7c04", 3: "#7f6b00", 9: "#d72424", 13: "#8b6687"]
    for (index, color) in light.ansi.enumerated() {
      XCTAssertEqual(light.text(color).hex, corrected[index] ?? color.hex, "colour \(index)")
      XCTAssertGreaterThanOrEqual(light.text(color).contrast(with: light.background), 4.5, "colour \(index)")
    }
    let dark = TerminalPalette.dark
    XCTAssertEqual(dark.minimumContrast, 3)
    for (index, color) in dark.ansi.enumerated() {
      XCTAssertEqual(dark.text(color).hex, index == 0 ? "#66686d" : color.hex, "colour \(index)")
    }
  }

  func testTextOnAColouredBlockIsReadAgainstThatBlock() {
    let light = TerminalPalette.light
    let white = TerminalTint(0xFFFFFF)
    XCTAssertEqual(light.text(white, on: light.ansi[1]), white)
    XCTAssertGreaterThanOrEqual(light.text(white).contrast(with: light.background), 4.5)
    // Neither direction reaches 21, so the better one is taken and the loop ends.
    let grey = TerminalTint(0x777777)
    XCTAssertNotEqual(grey.readable(on: grey, floor: 21), grey)
  }

  func testAHostPaletteIsUsedOnlyInItsOwnMode() throws {
    let host = try XCTUnwrap(
      TerminalPalette([
        "mode": "dark", "minimumContrastRatio": 1,
        "theme": [
          "background": "rgba(40, 44, 52, 1)", "foreground": "#ffffff", "red": "#cc6666", "blue": 7,
          "extendedAnsi": ["#000000"]
        ]
      ]))
    XCTAssertEqual(host.background.hex, "#282c34")
    XCTAssertEqual(host.cursor.hex, "#ffffff", "a missing cursor follows the text")
    XCTAssertEqual(host.ansi[1].hex, "#cc6666")
    XCTAssertEqual(
      host.ansi[4], TerminalPalette.dark.ansi[4], "an unreadable colour comes from the built-in set")
    XCTAssertEqual(host.minimumContrast, 1)
    XCTAssertEqual(TerminalPalette.current(host, mode: .dark), host)
    XCTAssertEqual(TerminalPalette.current(host, mode: .light), .light)
    XCTAssertEqual(TerminalPalette.current(nil, mode: .dark), .dark)
  }

  func testADarkThemeInTheLightSlotGetsTheDarkFloor() {
    let odd = TerminalPalette(["mode": "light", "theme": ["background": "#101010"]])
    XCTAssertEqual(odd?.minimumContrast, 3)
    XCTAssertNil(TerminalPalette(["mode": "light", "theme": [:]]))
    XCTAssertNil(TerminalPalette(["theme": ["background": "#101010"]]))
    XCTAssertNil(TerminalPalette(nil))
  }

  /// The scheme of everything drawn over a terminal comes from this.
  func testABackgroundIsDarkWhenWhiteReadsBetterOnIt() {
    for dark in [0x07080B, 0x282C34, 0x002B36, 0x5A7898] as [UInt32] {
      XCTAssertTrue(TerminalTint(dark).isDark, String(dark, radix: 16))
    }
    for light in [0xFFFFFF, 0xFAFAFA, 0xFDF6E3, 0x8A8A8A] as [UInt32] {
      XCTAssertFalse(TerminalTint(light).isDark, String(light, radix: 16))
    }
  }

  func testAThemesOwnColourForSelectedTextIsRead() {
    let host = TerminalPalette([
      "mode": "dark", "theme": ["selectionBackground": "#5a7898", "selectionForeground": "#ffffff"]
    ])
    XCTAssertEqual(host?.selection.hex, "#5a7898")
    XCTAssertEqual(host?.selectionText?.hex, "#ffffff")
    XCTAssertNil(TerminalPalette(["mode": "dark", "theme": ["background": "#101010"]])?.selectionText)
    XCTAssertNil(TerminalPalette.light.selectionText, "the built-in palettes write it in the text colour")
  }

  func testATerminalRowCarriesItsColours() throws {
    let tree = try XCTUnwrap(OrcaWorkspace(["worktreeId": "w", "hostId": "local"]))
    let tabs = tree.tabs(
      snapshot: [
        "worktree": "w", "hostId": "local",
        "tabs": [
          [
            "type": "terminal", "id": "t:l", "parentTabId": "t", "leafId": "l", "title": "zsh",
            "terminalTheme": ["mode": "light", "theme": ["background": "#fafafa"]]
          ]
        ]
      ], agents: nil, terminals: [])
    XCTAssertEqual(tabs.first?.palette?.background.hex, "#fafafa")
  }

  func testANewTerminalIsToldTheColoursItIsDrawnWith() async throws {
    let row: JSONValue = [
      "handle": "h", "worktreeId": "global-floating-terminal", "executionHostId": "local", "ptyId": "p",
      "connected": true, "writable": true
    ]
    let transport = CompanionRPCFixture([
      "terminal.create": [["terminal": row]], "terminal.list": [["terminals": [row]]]
    ])
    _ = try await CompanionRPC(transport).createTerminal(palette: .light)
    let call = await transport.calls[0]
    XCTAssertEqual(
      call.params["terminalColorQueryReplies"], ["foreground": "#2e3434", "background": "#ffffff"])
  }
}
