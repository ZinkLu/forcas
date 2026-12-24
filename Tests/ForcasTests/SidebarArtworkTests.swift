import AppKit
import ForcasChatUI
import SwiftUI
import XCTest

@testable import Forcas
@testable import ForcasCore

extension RenderExamples {
  static func sidebarArtwork() throws -> CompanionSnapshot {
    func decorate(_ groups: [CompanionGroup], icons: [CompanionIcon]) -> [CompanionGroup] {
      zip(groups, icons).map { group, icon in
        let row = group.header
        return CompanionGroup(
          header: .init(
            row.id, title: row.title, icon: icon, activity: row.activity,
            updated: row.updated, agent: row.agent),
          main: group.main, rows: group.rows, branches: group.branches, count: group.count)
      }
    }
    var mascots = try ["A1", "D1", "F1", "M1"].map { name in
      let url = try XCTUnwrap(AppResources.url(name, extension: "webp", folder: "Assets/BotMascots"))
      let bytes = try Data(contentsOf: url)
      XCTAssertNotNil(GlyphCache.avatar(bytes))
      return CompanionIcon.bot(data: bytes, avatar: "mascot:" + name, color: "#6E72A8")
    }
    mascots.append(.bot(data: nil, avatar: "bot", color: "#6E72A8"))

    let mark = Glyph("orca-mark", size: 48).foregroundStyle(.white)
      .frame(width: 64, height: 64).background(Color(avatarHex: "#273445"))
    let image = try XCTUnwrap(ImageRenderer(content: mark).cgImage)
    let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    let icons: [CompanionIcon] = [
      .project(icon: .lucide("Code2"), color: "#6E72A8"),
      .project(icon: .emoji("🔥"), color: "#D3780F"),
      .project(icon: .image("data:image/png;base64," + png.base64EncodedString()), color: nil),
      .project(icon: .lucide("Layers"), color: "#3C8494")
    ]
    return CompanionSnapshot(
      bots: decorate(bots(), icons: mascots), projects: decorate(projects(), icons: icons),
      terminals: terminals(), hosts: hosts)
  }
}

final class SidebarArtworkTests: XCTestCase {
  @MainActor
  private func pixels(_ view: some View, scale: Int = 2) throws -> NSBitmapImageRep {
    let renderer = ImageRenderer(content: view.environment(\.pauseActivityAnimation, true))
    renderer.scale = CGFloat(scale)
    return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
  }

  private func color(_ image: NSBitmapImageRep, _ x: Int, _ y: Int) throws -> NSColor {
    try XCTUnwrap(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
  }

  /// A row whose picture is wide: blue in the middle, red on both sides.
  @MainActor
  private func photo() throws -> Data {
    let strip = HStack(spacing: 0) {
      Color.red.frame(width: 32)
      Color.blue.frame(width: 64)
      Color.red.frame(width: 32)
    }.frame(height: 64)
    let source = try XCTUnwrap(ImageRenderer(content: strip).cgImage)
    return try XCTUnwrap(NSBitmapImageRep(cgImage: source).representation(using: .png, properties: [:]))
  }

  @MainActor
  func testPicturesFillTheAvatarAndWideOnesAreCroppedToTheCenter() throws {
    let png = try photo()
    let rows = [
      CompanionRow(
        RenderExamples.bots()[0].id, title: "Bot",
        icon: .bot(data: png, avatar: "upload:image", color: "#64748B")),
      CompanionRow(
        RenderExamples.project, title: "Project",
        icon: .project(icon: .image("data:image/png;base64," + png.base64EncodedString()), color: nil))
    ]
    // The sidebar shows 20 pt, the rail 18 pt.
    for row in rows {
      for side in [20, 18] {
        let image = try pixels(SidebarAvatar(row: row, size: CGFloat(side), mark: .idle))
        let end = side * 2
        XCTAssertEqual(image.pixelsWide, end)
        XCTAssertEqual(image.pixelsHigh, end)
        XCTAssertLessThan(try color(image, 0, 0).alphaComponent, 0.1)
        // With fit, the top would be empty. A stretched image would retain the red side bands.
        for point in [(4, side), (side, 4), (end - 5, side)] {
          let color = try color(image, point.0, point.1)
          XCTAssertGreaterThan(color.alphaComponent, 0.95)
          XCTAssertGreaterThan(color.blueComponent, 0.95)
          XCTAssertLessThan(color.redComponent, 0.05)
        }
      }
    }
  }

  @MainActor
  func testAMarkStandsInAHoleOfTheAvatar() throws {
    let row = CompanionRow(
      RenderExamples.bots()[0].id, title: "Bot",
      icon: .bot(data: try photo(), avatar: "upload:image", color: "#64748B"))
    let scale = 8
    for side in [20, 18] {
      // The middle of a mark is 2 pt inside both edges.
      let center = (side - 2) * scale
      func alpha(_ mark: ActivityMark, left: Double) throws -> CGFloat {
        let image = try pixels(SidebarAvatar(row: row, size: CGFloat(side), mark: mark), scale: scale)
        return try color(image, center - Int(left * Double(scale)), center).alphaComponent
      }
      // Needs You: a solid 6 pt dot in a 10 pt hole.
      XCTAssertGreaterThan(try alpha(.needsYou, left: 0), 0.95)
      XCTAssertLessThan(try alpha(.needsYou, left: 4), 0.05)
      XCTAssertGreaterThan(try alpha(.needsYou, left: 5.5), 0.95)
      // Working: an 8 pt ring, hollow in the middle, in a 12 pt hole.
      XCTAssertLessThan(try alpha(.working, left: 0), 0.05)
      XCTAssertGreaterThan(try alpha(.working, left: 3), 0.95)
      XCTAssertLessThan(try alpha(.working, left: 5), 0.05)
      XCTAssertGreaterThan(try alpha(.working, left: 6.5), 0.95)
      // Unread: a 4.5 pt dot in an 8 pt hole.
      XCTAssertGreaterThan(try alpha(.unread, left: 0), 0.5)
      XCTAssertLessThan(try alpha(.unread, left: 3.2), 0.05)
      XCTAssertGreaterThan(try alpha(.unread, left: 4.5), 0.95)
      // Without a mark the picture is whole.
      for left in [1, 4, 5.5] { XCTAssertGreaterThan(try alpha(.idle, left: left), 0.95) }
    }
  }
}
