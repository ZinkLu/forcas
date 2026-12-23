import Foundation
import XCTest

@testable import OrcaProtocol

/// The pictures that a page names by path. Without their bytes the page has holes, or is blank.
final class VisualImagesTests: XCTestCase {
  private typealias Images = OrcaVisualImages
  private let pixel = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

  private func sources(_ html: String, climbs: Bool = false) -> [String] {
    Images.find(in: html, climbs: climbs).filter { !$0.isWeb }.map(\.source)
  }

  func testEveryPlaceThatDrawsAPictureIsFound() {
    let html = """
      <!-- <img src="comment.png"> --><p>src="text.png"</p>
      <img alt="a > b" src="a.png"><IMG SRC=b.JPG><img src='c d.webp?v=2'>
      <img srcset="e.png 1x, e2.png 2x"><video poster="f.jpg"></video>
      <svg><image href="g.svg#part"/><image xlink:href="h.gif"/></svg>
      <div style="background: url(i.png)"></div>
      <style>p { background: url("j.png") } /* url(no.png) */</style>
      <script>const a = "caption.png", b = "file:///srv/k.png";</script>
      <a href="link.png">a</a><textarea><img src="typed.png"></textarea>
      """
    XCTAssertEqual(
      sources(html),
      [
        "a.png", "b.JPG", "c d.webp?v=2", "e.png", "e2.png", "f.jpg", "g.svg#part", "h.gif", "i.png",
        "j.png", "file:///srv/k.png"
      ])
  }

  func testWhatIsNoPictureOfTheFolderStaysAsItIs() {
    for source in ["data:image/png;base64,AA==", "blob:x.png", "#a", "page.html", ".git/a.png", "a:b.png"] {
      XCTAssertEqual(sources("<img src=\"\(source)\">"), [], source)
    }
    XCTAssertEqual(sources("<img src=\"../a.png\">"), [])
    XCTAssertEqual(sources("<img src=\"../a.png\">", climbs: true), ["../a.png"])
    XCTAssertEqual(sources("<img src=\"never-closed.png"), [])
    XCTAssertEqual(sources("<"), [])
  }

  func testThePageGetsTheBytesInPlaceOfThePath() async {
    let pixel = pixel
    let html = "<p>好</p><img src=\"a.png\"><b>👍</b><img src='a.png'>"
    let filled = await Images.fill(html) { source, _ in
      XCTAssertEqual(source, "a.png")
      return .init(type: "image/png", data: pixel)
    }
    let address = "data:image/png;base64," + pixel.base64EncodedString()
    XCTAssertEqual(filled, "<p>好</p><img src=\"\(address)\"><b>👍</b><img src='\(address)'>")
    let plain = await Images.fill("<p>No picture</p>") { _, _ in throw Images.Failure.missing }
    XCTAssertEqual(plain, "<p>No picture</p>")
  }

  func testAMissingPictureLeavesAVisibleNoteAndTheOthersStay() async {
    let pixel = pixel
    let html = "<img src=\"gone.png\"><img src=\"a.png\"><img src=\"https://example.com/b.png\">"
    let filled = await Images.fill(html) { source, _ in
      XCTAssertFalse(source.hasPrefix("https"), "a web server is never asked")
      guard source == "a.png" else { throw Images.Failure.missing }
      return .init(type: "image/png", data: pixel)
    }
    XCTAssertTrue(filled.contains(pixel.base64EncodedString()))
    let words = filled.removingPercentEncoding ?? ""
    XCTAssertTrue(words.contains("Image not found"))
    XCTAssertTrue(words.contains("gone.png"))
    XCTAssertTrue(words.contains("Images from the web are not loaded"))
    XCTAssertFalse(filled.contains("https://example.com"))
  }

  func testTheNameInANoteCannotBecomePartOfThePage() {
    let note = Images.note(for: "a/\"><script>x</script>'.png", .missing)
    XCTAssertTrue(note.hasPrefix("data:image/svg+xml,"))
    XCTAssertFalse(note.contains { "\"'<> ()".contains($0) })
  }

  func testTooMuchOrTheWrongTypeIsNotPutIn() async {
    let large = await Images.fill("<img src=\"a.png\">") { _, limit in
      XCTAssertEqual(limit, Images.largest)
      return .init(type: "image/png", data: Data(count: limit + 1))
    }
    XCTAssertTrue(large.contains("Image%20too%20large"))
    let html = await Images.fill("<img src=\"a.png\">") { _, _ in
      .init(type: "text/html", data: Data("<p>".utf8))
    }
    XCTAssertTrue(html.contains("Not%20an%20image%20file"))
  }

  // MARK: - From the host

  private func part(_ data: Data, at offset: Int, of size: Int, revision: String = "r1") -> JSONValue {
    [
      "ok": true, "revision": .string(revision), "mimeType": "image/png", "sizeBytes": .int(Int64(size)),
      "offset": .int(Int64(offset)), "base64": .string(data.base64EncodedString())
    ]
  }

  func testAPictureComesInPartsOfOneRevision() async throws {
    let client = CompanionRPCFixture([
      "agentSession.readVisualImage": [
        part(pixel.prefix(4), at: 0, of: 7), part(pixel.dropFirst(4), at: 4, of: 7)
      ]
    ])
    let picture = try await Images.read("a.png", session: "s", limit: 100, from: client)
    XCTAssertEqual(picture, .init(type: "image/png", data: pixel, revision: "r1"))
    let calls = await client.calls
    XCTAssertEqual(calls.map(\.method), Array(repeating: "agentSession.readVisualImage", count: 2))
    XCTAssertEqual(calls.first?.params, ["sessionId": "s", "src": "a.png", "maxBytes": 100])
    XCTAssertEqual(calls.last?.params["offset"], 4)

    let changed = CompanionRPCFixture([
      "agentSession.readVisualImage": [
        part(pixel.prefix(4), at: 0, of: 7), part(pixel.dropFirst(4), at: 4, of: 7, revision: "r2")
      ]
    ])
    await assertFailure(.unavailable, from: changed)
  }

  func testAKnownPictureIsNotSentAgain() async throws {
    let client = CompanionRPCFixture(["agentSession.readVisualImage": [["ok": true, "unchanged": true]]])
    let known = Images.Picture(type: "image/png", data: pixel, revision: "r1")
    let picture = try await Images.read("a.png", session: "s", limit: 100, known: known, from: client)
    XCTAssertEqual(picture, known)
    let calls = await client.calls
    XCTAssertEqual(calls.first?.params["knownRevision"], "r1")
  }

  func testEveryAnswerOfTheHostHasItsReason() async {
    let reasons: [(String, Images.Failure)] = [
      ("not_found", .missing), ("not_an_image", .notAnImage), ("too_large", .tooLarge),
      ("denied", .unavailable)
    ]
    for (word, reason) in reasons {
      let answer: JSONValue = ["ok": false, "error": .string(word)]
      await assertFailure(reason, from: CompanionRPCFixture(["agentSession.readVisualImage": [answer]]))
    }
    let old = CompanionRPCFixture([:])
    await old.refuse("agentSession.readVisualImage", code: "method_not_found")
    await assertFailure(.unsupported, from: old)
  }

  private func assertFailure(
    _ expected: Images.Failure, from client: CompanionRPCFixture, line: UInt = #line
  ) async {
    do {
      _ = try await Images.read("a.png", session: "s", limit: 100, from: client)
      XCTFail("The picture was accepted", line: line)
    } catch {
      XCTAssertEqual(error as? Images.Failure, expected, line: line)
    }
  }
}
