import AppKit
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
          rows: group.rows, branches: group.branches, pinned: group.pinned, count: group.count)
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
  func testRailFitsTheExpandedArtworkAndCropsWideImagesToCenter() throws {
    let strip = HStack(spacing: 0) {
      Color.red.frame(width: 32)
      Color.blue.frame(width: 64)
      Color.red.frame(width: 32)
    }.frame(height: 64)
    let source = try XCTUnwrap(ImageRenderer(content: strip).cgImage)
    let png = try XCTUnwrap(NSBitmapImageRep(cgImage: source).representation(using: .png, properties: [:]))
    let photo = "data:image/png;base64," + png.base64EncodedString()
    let rows = [
      CompanionRow(
        RenderExamples.bots()[0].id, title: "Bot",
        icon: .bot(data: png, avatar: "upload:image", color: "#64748B")),
      CompanionRow(
        RenderExamples.project, title: "Project", icon: .project(icon: .image(photo), color: nil))
    ]
    for row in rows {
      let full = SidebarAvatar(row: row)
      let rail = SidebarAvatar(row: row, rail: true)
      XCTAssertLessThanOrEqual(rail.artworkSize, full.artworkSize)
      XCTAssertEqual(full.artworkSize, 24)
      XCTAssertEqual(rail.artworkSize, 22)
      XCTAssertEqual(rail.tileSize, 34)
      for avatar in [full, rail] {
        let renderer = ImageRenderer(content: avatar)
        renderer.scale = 2
        let image = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        let center = Int(avatar.tileSize)
        let inset = center - Int(avatar.artworkSize)
        XCTAssertEqual(image.pixelsWide, center * 2)
        XCTAssertEqual(image.pixelsHigh, center * 2)
        XCTAssertLessThan(try XCTUnwrap(image.colorAt(x: inset, y: inset)).alphaComponent, 0.1)
        // With fit, the top would be empty. A stretched image would retain the red side bands.
        for point in [(inset + 4, center), (center, inset + 4), (center * 2 - inset - 5, center)] {
          let color = try XCTUnwrap(image.colorAt(x: point.0, y: point.1)?.usingColorSpace(.sRGB))
          XCTAssertGreaterThan(color.alphaComponent, 0.95)
          XCTAssertGreaterThan(color.blueComponent, 0.95)
          XCTAssertLessThan(color.redComponent, 0.05)
        }
      }
    }
  }
}
