import XCTest

@testable import ForcasCore

final class HostPickerTests: XCTestCase {
  private let mac = CompanionHost(
    id: "primary", source: "primary", title: "Local", connected: true, local: true)
  private let paired = CompanionHost(
    id: "paired:box", source: "paired:box", title: "rzbox", connected: true)
  private let target = CompanionHost(
    id: "primary|ssh:box", source: "primary", title: "rzbox", connected: true, executionHost: "ssh:box")
  private let alias = CompanionHost(
    id: "alias:rzbox", source: "primary", title: "rzbox", connected: false, sshAlias: "rzbox",
    hostname: "build.internal")

  private func results(_ hosts: [CompanionHost], _ query: String = "") -> [QuickDestination] {
    QuickDestination.search(query, in: .init(hosts: hosts), ports: [], hostsOnly: true)
  }

  func testBrowsingAndSearchingPreferTheLivePairingRegardlessOfSourceOrder() {
    for hosts in [[target, paired, alias], [alias, target, paired], [paired, alias, target]] {
      XCTAssertEqual(results([mac] + hosts).map(\.id), [.start(mac.id), .start(paired.id)])
      let search = QuickDestination.hostPicker("rzbox", hosts: [mac] + hosts)
      XCTAssertEqual(search.total, 2)
      XCTAssertEqual(search.rows.map(\.id), [.start(paired.id)])
      XCTAssertEqual(search.rows.first?.hostChoices, [paired])
      XCTAssertEqual(results(hosts, "RZB").map(\.id), [.start(paired.id)])
    }
  }

  func testAnIdleAliasCanStartSSHEvenWhenTheRegisteredTargetIsConnected() {
    XCTAssertFalse(alias.isOffline)
    XCTAssertEqual(results([target, alias]).map(\.id), [.start(alias.id)])
    XCTAssertEqual(results([paired, target, alias], "build.internal").map(\.id), [.start(alias.id)])
    XCTAssertEqual(results([paired, target, alias], "rzbox ssh").first?.hostChoices, [alias, target])
  }

  func testOfflineIsOnlyAFallbackAndNamesIgnoreCaseAndSurroundingWhitespace() {
    let offline = CompanionHost(
      id: "primary|ssh:old", source: "primary", title: " RZBOX ", connected: false,
      executionHost: "ssh:old")
    XCTAssertTrue(offline.isOffline)
    XCTAssertEqual(results([offline]).map(\.id), [.start(offline.id)])
    for other in [target, paired, alias] {
      XCTAssertEqual(results([offline, other]).map(\.hostChoices), [[other]])
    }
    XCTAssertTrue(results([offline, paired], "ssh").isEmpty)
  }

  func testOfflinePairingDoesNotHideSSHChoices() {
    let offline = CompanionHost(id: paired.id, source: paired.source, title: paired.title, connected: false)
    XCTAssertEqual(results([offline]).map(\.hostChoices), [[offline]])
    XCTAssertEqual(results([offline, target, alias]).map(\.hostChoices), [[alias, target]])
  }

  func testSameNamePairingsOpenTheFirstLiveSourceAndSSHOnlyRoutesStayDistinct() {
    let another = CompanionHost(
      id: "paired:other", source: "paired:other", title: "rzbox", connected: true)
    let remote = CompanionHost(
      id: "paired:other|ssh:box", source: another.id, title: "rzbox", connected: true,
      executionHost: target.executionHost)
    let rows = results([target, paired, paired, another, alias, remote])
    XCTAssertEqual(rows.map(\.id), [.start(paired.id)])
    XCTAssertEqual(rows.map(\.hostChoices), [[paired]])
    XCTAssertEqual(results([target, target, alias, remote]).map(\.hostChoices), [[alias, target, remote]])
  }

  func testKnownSSHDestinationsKeepTheirUsersAndDoNotGetAnotherDirectRow() {
    let users = ["dev", "ops"].map { user in
      let name = user + "@rzbox"
      return CompanionHost(
        id: "alias:" + name, source: mac.id, title: name, connected: false, sshAlias: name)
    }
    XCTAssertEqual(results(users, "rzbox").map(\.id), users.map { .start($0.id) })
    XCTAssertEqual(results(users, "dev@rzbox").map(\.id), [.start(users[0].id)])
  }

  func testLocalAndDifferentAliasesRemainSeparateEvenWithACommonAddress() {
    let localAlias = CompanionHost(
      id: "alias:local", source: "primary", title: "local", connected: false, sshAlias: "local",
      hostname: alias.hostname)
    let hosts = [mac, localAlias, alias]
    XCTAssertEqual(results(hosts).map(\.id), hosts.map { .start($0.id) })
    XCTAssertEqual(results(hosts, "dev@rzbox").map(\.id), [.ssh("dev@rzbox")])
    XCTAssertTrue(results(hosts, "-oBad@rzbox").isEmpty)
  }

  func testGlobalQuickJumpKeepsAllTerminalRoutes() {
    let hosts = [target, paired, alias]
    let jump = QuickDestination.search("rzbox", in: .init(hosts: hosts), ports: [])
    XCTAssertEqual(Set(jump.map(\.id)), Set(hosts.map { .start($0.id) }))
  }
}
