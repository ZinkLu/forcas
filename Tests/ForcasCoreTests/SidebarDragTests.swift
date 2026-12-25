import CoreGraphics
import OrcaProtocol
import XCTest

@testable import ForcasCore

final class SidebarDragTests: XCTestCase {
  private func rows(_ count: Int, in owner: String) -> [CompanionRow] {
    (0..<count).map {
      .init(.bot(source: "mac", bot: owner, chat: "\($0)"), title: "\($0)", icon: .asset("chat-bubble"))
    }
  }

  private func bot(_ name: String, chats: Int = 0) -> CompanionGroup {
    .init(
      header: .init(.bot(source: "mac", bot: name, chat: nil), title: name, icon: .asset("bot")),
      rows: rows(chats, in: name))
  }

  private func project(_ name: String, trees: [Int]) -> CompanionGroup {
    let branches = trees.enumerated().map { index, count in
      let key = OrcaWorkspace.Key(host: "local", worktree: "\(name)-\(index)")
      return CompanionBranch(
        .worktree(source: "mac", key: key, tab: nil), title: "\(index)", host: "Local", rail: index,
        rows: rows(count, in: name))
    }
    return .init(
      header: .init(.project(source: "mac", id: name), title: name, icon: .asset("repo")),
      branches: branches)
  }

  /// The numbers are those of `sidebarBots` and `sidebarProjects` in `design/elyx/blocks/sidebar.elyx`.
  func testGroupsAreAsTallAsInTheDesign() {
    // Collapsible Bots pin their non-closable Main Chat row above side chats; single-row Bots stay 32 pt.
    XCTAssertEqual(SidebarMetrics.height(of: bot("forcass", chats: 2), folded: false), 132)
    XCTAssertEqual(SidebarMetrics.height(of: bot("firebuddy", chats: 1), folded: false), 100)
    XCTAssertEqual(SidebarMetrics.height(of: bot("puzle-bot"), folded: false), 32)
    let forcas = project("Forcas", trees: [3, 2])
    XCTAssertEqual(SidebarMetrics.height(of: forcas, folded: false), 256)
    XCTAssertEqual(SidebarMetrics.height(of: forcas, folded: true), 32)
    XCTAssertEqual(SidebarMetrics.height(of: project("Fireside", trees: [2]), folded: false), 128)
  }

  func testAHeldBotFoldsAndLandsInTheNearestPlace() throws {
    let bots = [bot("forcass", chats: 2), bot("firebuddy", chats: 1), bot("puzle-bot"), bot("ops")]
    let drag = try XCTUnwrap(SidebarDrag(bots[0].id, in: bots, folded: []))
    XCTAssertEqual(drag.home, 0)
    // Its own chats (Main Chat + 2 side chats) fold while held; firebuddy takes 100 pt + 4 pt gap below it.
    XCTAssertEqual((0..<4).map(drag.top(of:)), [0, 104, 140, 176])
    XCTAssertEqual([-50, 51, 53, 121, 123, 500].map { drag.place(at: $0) }, [0, 0, 1, 1, 2, 3])
    XCTAssertEqual(drag.sibling(at: 2), bots[2].id)
    XCTAssertEqual(
      drag.arranged(bots, at: 2).map(\.header.title), ["firebuddy", "puzle-bot", "forcass", "ops"])
    XCTAssertEqual(drag.arranged(bots, at: 0), bots)

    let folded = try XCTUnwrap(SidebarDrag(bots[3].id, in: bots, folded: [bots[0].id]))
    XCTAssertEqual(folded.home, 3)
    XCTAssertEqual((0..<4).map(folded.top(of:)), [0, 36, 140, 176])
    XCTAssertEqual(
      folded.arranged(bots, at: 0).map(\.header.title), ["ops", "forcass", "firebuddy", "puzle-bot"])
    XCTAssertNil(SidebarDrag(bot("gone").id, in: bots, folded: []))
  }

  func testAWorktreeMovesInsideItsProject() throws {
    let projects = [project("Fireside", trees: [2]), project("Forcas", trees: [3, 2, 0])]
    let trees = projects[1].branches
    let drag = try XCTUnwrap(SidebarDrag(trees[1].id, in: projects, folded: []))
    XCTAssertEqual(drag.home, 1)
    // 128 pt of Fireside, a gap, then the row of Forcas and another gap.
    XCTAssertEqual((0..<3).map(drag.top(of:)), [168, 296, 328])
    XCTAssertEqual(drag.place(at: 0), 0)
    XCTAssertEqual(drag.place(at: 900), 2)
    XCTAssertEqual(drag.arranged(trees, at: 0).map(\.title), ["1", "0", "2"])
    let folded = try XCTUnwrap(SidebarDrag(trees[1].id, in: projects, folded: [projects[0].id]))
    XCTAssertEqual(folded.top(of: 0), 72)
    // Only the rows of the same level change places.
    XCTAssertEqual(drag.arranged(projects, at: 0), projects)
  }

  func testTheEdgeOfTheListShowsOneMoreSiblingAtATime() throws {
    let bots = (0..<20).map { bot("\($0)") }
    let drag = try XCTUnwrap(SidebarDrag(bots[5].id, in: bots, folded: []))
    func next(_ shown: ClosedRange<CGFloat>, above: Bool, at place: Int) -> CompanionTarget? {
      drag.sibling(beyond: shown, above: above, at: place)
    }
    // Every row takes 36 pt with its gap. The held one is taken out and stands at its place.
    XCTAssertEqual(next(180...392, above: true, at: 5), bots[4].id)
    XCTAssertEqual(next(180...392, above: false, at: 5), bots[11].id)
    XCTAssertEqual(next(180...392, above: false, at: 19), bots[12].id)
    XCTAssertNil(next(0...392, above: true, at: 0))
    XCTAssertNil(next(300...716, above: false, at: 3))
    XCTAssertEqual(next(300...700, above: false, at: 3), bots[19].id)
  }

  @MainActor
  func testSingleClickConsistentlyFoldsCollapsibleBotsProjectsAndHosts() throws {
    let main = CompanionRow(
      .bot(source: "mac", bot: "forcass", chat: "home"), title: "Main Chat", icon: .asset("chat-bubble"))
    let aloneMain = CompanionRow(
      .bot(source: "mac", bot: "quiet", chat: "quiet-home"), title: "Main Chat",
      icon: .asset("chat-bubble"))
    let full = bot("forcass", chats: 2)
    let forcass = CompanionGroup(header: full.header, main: main, rows: full.rows)
    let alone = CompanionGroup(header: bot("quiet").header, main: aloneMain)
    let forcas = project("Forcas", trees: [1])
    let store = CompanionStore(
      preferences: TestPreferences(), preview: .init(bots: [forcass, alone], projects: [forcas]))
    // Single-clicking any collapsible Bot row always folds, regardless of current selection or Worker view.
    XCTAssertEqual(store.click(on: forcass), .fold)
    store.selection = main.id
    XCTAssertEqual(store.click(on: forcass), .fold)
    store.selection = full.rows[0].id
    XCTAssertEqual(store.click(on: forcass), .fold)
    store.selection = main.id
    store.workerView = WorkerView(
      link: try XCTUnwrap(WorkerLink(dispatch: "w")), content: .chat(session: "w"), worker: nil,
      source: "mac",
      host: "Local", workspace: nil)
    XCTAssertEqual(store.click(on: forcass), .fold)
    store.workerView = nil
    // A Bot without side chats has nothing to collapse, so clicking opens its Main Chat directly.
    XCTAssertEqual(store.click(on: alone), .open(aloneMain.id))
    XCTAssertTrue(alone.carries(aloneMain.id))
    XCTAssertFalse(forcass.carries(main.id), "collapsible Bots highlight their pinned Main Chat subrow")
    XCTAssertTrue(forcass.isMain(main.id))
    XCTAssertEqual(forcass.sidebarRows.map(\.id), [main.id] + full.rows.map(\.id))
    XCTAssertFalse(store.canClose(main.id))
    XCTAssertTrue(store.canClose(full.rows[0].id))
    XCTAssertEqual(store.click(on: forcas), .fold)
    XCTAssertEqual(store.click(on: project("Empty", trees: [])), .open(project("Empty", trees: []).id))
  }
}
