import ForcasChatUI
import WebKit
import XCTest

@MainActor
final class WebHostTests: XCTestCase {
  func testConfigurationDisablesPopupsAndUsesEphemeralStore() {
    let config = WebHost.makeConfiguration(requiresUserActionForMedia: true)
    XCTAssertFalse(config.websiteDataStore.isPersistent)
    XCTAssertFalse(config.preferences.javaScriptCanOpenWindowsAutomatically)
    XCTAssertEqual(config.mediaTypesRequiringUserActionForPlayback, .all)
  }

  func testConfigureAppliesDebugInspectorPolicy() {
    let interactive = WKWebView(frame: .zero, configuration: WebHost.makeConfiguration())
    WebHost.configure(interactive)
    XCTAssertEqual(interactive.focusRingType, .none)
    XCTAssertFalse(interactive.allowsLinkPreview)
    XCTAssertFalse(interactive.allowsMagnification)
    #if DEBUG
      XCTAssertTrue(interactive.isInspectable)
    #else
      XCTAssertFalse(interactive.isInspectable)
    #endif

    let offscreen = WKWebView(frame: .zero, configuration: WebHost.makeConfiguration())
    WebHost.configure(offscreen, clearFocusRing: false, inspectableInDebug: false)
    XCTAssertFalse(offscreen.isInspectable)
  }
}
