import AppKit
import ForcasChatUI
import ForcasCore
import OrcaProtocol
import SwiftUI

extension EnvironmentValues {
  @Entry var allowsRuntimeRequests = true
  @Entry var agentChoices: [String] = []
}

extension CompanionRow {
  /// PTY activity still drives command labels. It never participates in chat status artwork.
  func visibleActivity(selected: Bool = false) -> CompanionActivity {
    if id.mode == .term || id.isTerminal || (selected && activity == .unread) { return .idle }
    return activity
  }
}

extension CompanionActivity {
  var emphasized: Bool { self == .unread || self == .needsYou }
  var mark: ActivityMark {
    switch self {
    case .idle: .idle
    case .unread: .unread
    case .working: .working
    case .needsYou: .needsYou
    }
  }
}

extension CompanionMode {
  var glyph: String {
    switch self {
    case .bots: "bot"
    case .projects: "repo"
    case .term: "terminal"
    }
  }
  var creationLabel: String {
    switch self {
    case .bots: "Bot"
    case .projects: "Project"
    case .term: "Host"
    }
  }
}

extension Color {
  init?(avatarHex: String?) {
    guard let avatarHex else { return nil }
    let hex = avatarHex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    guard hex.count == 6, let value = Int(hex, radix: 16) else { return nil }
    self.init(
      .sRGB, red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255,
      blue: Double(value & 255) / 255)
  }
}

/// Render the vector representation directly, before AppKit can cache an intrinsic-size bitmap.
/// The design's icons, ACP and bundled artwork retain the same four samples per point at every size.
@MainActor
enum GlyphCache {
  static let scale: CGFloat = 4
  private static let images: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.countLimit = 256
    cache.totalCostLimit = 8 * 1024 * 1024
    return cache
  }()

  static func image(named name: String, size: CGFloat = 12) -> NSImage? {
    let key = "asset.\(name).\(size)" as NSString
    if let existing = images.object(forKey: key) { return existing }
    guard !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
    let vector =
      DesignGlyph.shapes[name].flatMap { NSImage(data: Data(DesignGlyph.frame($0).utf8)) }
      ?? AppResources.url(name, extension: "svg").flatMap { NSImage(contentsOf: $0) }
    return vector.flatMap { rasterize($0, size: size, key: key) }
  }

  static func official(_ name: String, size: CGFloat, registry: AgentIconRegistry = .shared) async -> NSImage?
  {
    let key = "registry.\(name).\(size)" as NSString
    if let cached = images.object(forKey: key) { return cached }
    guard let data = await registry.icon(for: name), !Task.isCancelled, let vector = NSImage(data: data)
    else { return nil }
    if let cached = images.object(forKey: key) { return cached }
    return rasterize(vector, size: size, key: key)
  }

  private static func rasterize(_ vector: NSImage, size: CGFloat, key: NSString) -> NSImage? {
    guard size.isFinite, (1...128).contains(size), let source = vector.representations.first,
      source.size.width > 0, source.size.height > 0
    else { return nil }
    let pixels = Int((size * scale).rounded(.up))
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return nil }
    let side = CGFloat(pixels)
    let factor = side / max(source.size.width, source.size.height)
    let width = source.size.width * factor
    let height = source.size.height * factor
    let target = CGRect(
      x: ((side - width) / 2).rounded(), y: ((side - height) / 2).rounded(),
      width: max(1, width.rounded()), height: max(1, height.rounded()))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    context.cgContext.clear(.init(x: 0, y: 0, width: side, height: side))
    context.shouldAntialias = true
    context.imageInterpolation = .high
    guard source.draw(in: target) else { return nil }
    bitmap.size = NSSize(width: size, height: size)
    let image = NSImage(size: bitmap.size)
    image.cacheMode = .never
    image.addRepresentation(bitmap)
    image.isTemplate = true
    images.setObject(image, forKey: key, cost: bitmap.bytesPerRow * pixels)
    return image
  }

  static func avatar(_ data: Data) -> NSImage? {
    guard data.count <= 1_048_576 else { return nil }
    let key = "avatar.\(data.hashValue).\(data.count)" as NSString
    if let existing = images.object(forKey: key) { return existing }
    guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0,
      image.size.width <= 4096, image.size.height <= 4096
    else { return nil }
    images.setObject(image, forKey: key)
    return image
  }
}

struct Glyph: View {
  private let name: String
  private let size: CGFloat
  private let fallback: String
  @Environment(\.allowsRuntimeRequests) private var runtime
  @Environment(\.displayScale) private var displayScale
  private struct Request: Equatable {
    let name: String
    let size: CGFloat
  }
  @State private var upstream: (Request, NSImage)?

  init(_ name: String, size: CGFloat = 12, fallback: String = "square.dashed") {
    self.name = name
    self.size = size
    self.fallback = fallback
  }
  var body: some View {
    let side = (size * displayScale).rounded(.up) / displayScale
    let request = Request(name: name, size: side)
    Group {
      if let artwork = (upstream?.0 == request ? upstream?.1 : nil)
        ?? GlyphCache.image(named: name, size: side),
        let bitmap = artwork.representations.first as? NSBitmapImageRep, let pixels = bitmap.cgImage
      {
        // Avoid the AppKit template cache and a second resampling pass at the intrinsic SVG size.
        Image(decorative: pixels, scale: CGFloat(pixels.width) / side)
          .renderingMode(.template).interpolation(.high)
      } else {
        Image(systemName: fallback).font(.system(size: size))
      }
    }.frame(width: size, height: size).accessibilityHidden(true)
      .task(id: request) {
        guard runtime, CommandIcons.agents[name] != nil,
          let image = await GlyphCache.official(name, size: side), !Task.isCancelled
        else { return }
        upstream = (request, image)
      }
  }
}

private extension ForcasChatUI.Glass {
  var border: Color { ink(0x0F172A, 0xFFFFFF, 0.14, 0.16) }
}

struct IdentityGlyph: View {
  let icon: CompanionIcon
  var size: CGFloat = 12
  @Environment(\.glassPalette) private var glass
  @Environment(\.allowsRuntimeRequests) private var runtime

  var body: some View {
    Group {
      switch icon {
      case .asset(let name):
        if CommandIcons.agents[name] != nil {
          Glyph(name, size: size, fallback: "bubble.left").foregroundStyle(glass.agent)
        } else {
          Glyph(name, size: size, fallback: "terminal")
        }
      case .symbol(let name):
        Image(systemName: name).font(.system(size: max(8, size - 2)))
      case .host(let local): Glyph(local ? "laptop" : "server", size: size)
      case .bot(let data, let avatar, _):
        if let data, let photo = GlyphCache.avatar(data) {
          picture(Image(nsImage: photo))
        } else if let avatar, avatar.count <= 2, !avatar.isEmpty,
          avatar.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation })
        {
          Text(verbatim: avatar).font(.system(size: size / CGFloat(avatar.count))).fixedSize()
        } else {
          Glyph("bot", size: min(14, size))
        }
      case .project(let mark, _):
        switch mark {
        case .emoji(let value): Text(verbatim: value).font(.system(size: size)).fixedSize()
        case .letters(let value):
          Text(verbatim: value).font(.system(size: size, weight: .medium)).minimumScaleFactor(0.7)
        case .lucide(let name):
          let resource =
            ["Code2": "code-2", "Building2": "building-2", "SquareTerminal": "square-terminal"][name]
            ?? name.lowercased()
          Glyph(resource, size: size, fallback: "folder")
        case .image(let source): projectPhoto(source)
        case nil: Glyph("repo", size: size)
        }
      }
    }.frame(width: size, height: size).lineLimit(1).truncationMode(.tail).accessibilityHidden(true)
  }

  private func picture(_ image: Image) -> some View {
    let mask = RoundedRectangle(cornerRadius: 6, style: .continuous)
    return image.resizable().interpolation(.high).aspectRatio(contentMode: .fill)
      .frame(width: size, height: size).clipped().clipShape(mask)
      .overlay { mask.strokeBorder(glass.border, lineWidth: 0.5).allowsHitTesting(false) }
  }

  @ViewBuilder private func projectPhoto(_ source: String) -> some View {
    if source.hasPrefix("data:image/"), let payload = source.split(separator: ",", maxSplits: 1).last,
      let data = Data(base64Encoded: String(payload)), let image = GlyphCache.avatar(data)
    {
      picture(Image(nsImage: image))
    } else if runtime, let url = URL(string: source), url.scheme == "https",
      let host = url.host, ["github.com", "avatars.githubusercontent.com", "www.google.com"].contains(host)
    {
      AsyncImage(url: url) { phase in
        if let image = phase.image { picture(image) } else { Glyph("repo", size: min(14, size)) }
      }
    } else {
      Glyph("repo", size: min(14, size))
    }
  }
}

struct Avatar: View {
  let row: CompanionRow
  var size: CGFloat = 24
  var highlighted = false
  var pip = true
  @Environment(\.glassPalette) private var glass
  private var color: Color? {
    switch row.icon {
    case .bot(let data, let avatar, let color):
      data != nil || (avatar != nil && avatar != "bot") ? Color(avatarHex: color) : nil
    case .project(_, let color): Color(avatarHex: color)
    default: nil
    }
  }
  private var photo: Bool {
    switch row.icon {
    case .bot(.some, _, _), .project(.image, _): true
    default: false
    }
  }
  var body: some View {
    let fill = color?.opacity(glass.dark ? 0.23 : 0.2) ?? glass.hover
    let foreground = color ?? (highlighted ? glass.primary : glass.secondary)
    IdentityGlyph(icon: row.icon, size: photo ? size : min(14, size - 6))
      .foregroundStyle(foreground)
      .frame(width: size, height: size)
      .glassBox(fill, radius: 6, stroke: photo ? .clear : color?.opacity(0.24) ?? glass.strong)
      .overlay(alignment: .bottomTrailing) {
        if pip, row.visibleActivity() != .idle {
          ActivityDot(row.visibleActivity().mark).background(glass.shell, in: Circle()).offset(x: 2, y: 2)
        }
      }
  }
}
