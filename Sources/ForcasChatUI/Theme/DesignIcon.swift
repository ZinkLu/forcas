import AppKit
import SwiftUI

/// One glyph of the design, in the ink of what is around it.
struct DesignIcon: View {
  @MainActor private static var images: [String: NSImage] = [:]
  private let name: String
  private let size: CGFloat
  private let parts: [Int]?

  /// - Parameter parts: Which shapes to draw, by their order in the icon. Nil draws all of them.
  init(_ name: String, size: CGFloat = 12, parts: [Int]? = nil) {
    self.name = name
    self.size = size
    self.parts = parts
  }

  var body: some View {
    Group {
      if let image = Self.image(name, parts: parts) {
        Image(nsImage: image).resizable().renderingMode(.template).interpolation(.high)
      } else {
        Color.clear
      }
    }.frame(width: size, height: size).accessibilityHidden(true)
  }

  @MainActor static func image(_ name: String, parts: [Int]? = nil) -> NSImage? {
    let key = parts.map { name + $0.map { "." + String($0) }.joined() } ?? name
    if let known = images[key] { return known }
    guard let shapes = DesignGlyph.shapes[name] else { return nil }
    let drawn = parts.map { chosen in chosen.compactMap { shapes.indices.contains($0) ? shapes[$0] : nil } }
    guard let image = NSImage(data: Data(DesignGlyph.frame(drawn ?? shapes).utf8)) else { return nil }
    image.isTemplate = true
    images[key] = image
    return image
  }
}

/// An Agent's own artwork, which the host loads.
struct AgentIcon: View {
  let agent: String
  let load: ((String, CGFloat) async -> Image?)?
  var size: CGFloat = 12
  @State private var image: Image?
  @State private var isMissing = false
  @Environment(\.glassPalette) private var glass

  var body: some View {
    Group {
      if let image {
        image.resizable().renderingMode(.template).interpolation(.high).scaledToFit()
      } else if isMissing {
        DesignIcon("bot", size: size)
      } else {
        Color.clear
      }
    }.frame(width: size, height: size).foregroundStyle(glass.agent).accessibilityHidden(true)
      .task(id: agent) {
        image = nil
        isMissing = false
        let next = await load?(agent, size)
        guard !Task.isCancelled else { return }
        image = next
        isMissing = next == nil
      }
  }
}
