import AppKit
import SwiftUI

/// One glyph of the design, in the ink of what is around it.
struct DesignIcon: View {
  @MainActor private static var images: [String: NSImage] = [:]
  private let name: String
  private let size: CGFloat

  init(_ name: String, size: CGFloat = 12) {
    self.name = name
    self.size = size
  }

  var body: some View {
    Group {
      if let image = Self.image(name) {
        Image(nsImage: image).resizable().renderingMode(.template).interpolation(.high)
      } else {
        Color.clear
      }
    }.frame(width: size, height: size).accessibilityHidden(true)
  }

  @MainActor static func image(_ name: String) -> NSImage? {
    if let known = images[name] { return known }
    guard let shapes = DesignGlyph.shapes[name],
      let image = NSImage(data: Data(DesignGlyph.frame(shapes).utf8))
    else { return nil }
    image.isTemplate = true
    images[name] = image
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
        let next = await load?(agent, size)
        guard !Task.isCancelled else { return }
        image = next
        isMissing = next == nil
      }
  }
}
