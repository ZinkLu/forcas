import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasChatUI
@testable import ForcasCore

/// What the app itself adds to the composer.
@MainActor
final class ComposerShellTests: XCTestCase {
  func testEveryHostOfTheAppOffersOtherAgentsAndPastChats() {
    let primary = ApplicationDelegate.primary()
    XCTAssertTrue(primary.drawsAgentMenu)
    XCTAssertTrue(primary.drawsPastChats)
    let other = primary.makeAdditionalStore(nil)
    XCTAssertTrue(other.drawsAgentMenu)
    XCTAssertTrue(other.drawsPastChats)
  }

  func testThePanelSaysWhatTheScanSays() {
    let panel = ChatResume(agent: "codex", session: "s", query: "")
    let loading = SessionComposerDock.pastChats(panel)
    XCTAssertEqual(loading.note, "Loading…")
    XCTAssertTrue(loading.isLoading)
    XCTAssertFalse(loading.canRetry)
    panel.fail()
    let failed = SessionComposerDock.pastChats(panel)
    XCTAssertEqual(failed.note, "Couldn’t load past chats")
    XCTAssertTrue(failed.canRetry)
    XCTAssertFalse(failed.isLoading)
  }
}
