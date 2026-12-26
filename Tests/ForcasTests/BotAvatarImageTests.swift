import AppKit
import OrcaProtocol
import SwiftUI
import XCTest

@testable import Forcas

@MainActor
final class BotAvatarImageTests: XCTestCase {
  private func image(withHeight height: CGFloat) throws -> Data {
    let renderer = ImageRenderer(
      content: HStack(spacing: 0) {
        Color.red.frame(width: height)
        Color.blue.frame(width: height)
        Color.green.frame(width: height)
      }.frame(height: height))
    let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
    return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
  }

  func testPictureCenterCropsResizesAndEncodesAPNGForThePairedHost() throws {
    let input = try image(withHeight: 128)
    let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".png")
    try input.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let picture = try BotAvatarImage.load(file)
    XCTAssertEqual(picture, try BotAvatarImage.prepare(input))
    let bitmap = try XCTUnwrap(NSBitmapImageRep(data: picture.png))
    XCTAssertEqual(bitmap.pixelsWide, 512)
    XCTAssertEqual(bitmap.pixelsHigh, 512)
    for x in [0, 256, 511] {
      let color = try XCTUnwrap(bitmap.colorAt(x: x, y: 256)?.usingColorSpace(.sRGB))
      XCTAssertGreaterThan(color.blueComponent, color.redComponent)
      XCTAssertGreaterThan(color.blueComponent, color.greenComponent)
    }
  }

  func testRejectsUnsupportedSmallOrOversizedFiles() throws {
    XCTAssertThrowsError(try BotAvatarImage.prepare(Data("<svg/>".utf8))) { error in
      XCTAssertEqual(error as? BotAvatarImage.Problem, .invalid)
    }
    XCTAssertThrowsError(try BotAvatarImage.prepare(image(withHeight: 64))) { error in
      XCTAssertEqual(error as? BotAvatarImage.Problem, .tooSmall)
    }
    XCTAssertThrowsError(try BotAvatarImage.prepare(Data(count: OrcaBotPicture.maxSourceBytes + 1))) {
      error in
      XCTAssertEqual(error as? BotAvatarImage.Problem, .tooLarge)
    }
  }
}
