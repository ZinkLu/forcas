import CoreGraphics
import Foundation
import ImageIO
import OrcaProtocol
import UniformTypeIdentifiers

/// Both a selected file and a generated picture take the same orientation-aware center crop.
enum BotAvatarImage {
  static let types: [UTType] =
    [.png, .jpeg, .webP, .gif] + [UTType(filenameExtension: "avif")].compactMap { $0 }

  enum Problem: LocalizedError {
    case invalid, tooSmall, tooLarge
    var errorDescription: String? {
      switch self {
      case .invalid: "Choose a PNG, JPEG, WebP, GIF or AVIF image"
      case .tooSmall: "Choose an image at least 128 × 128 pixels"
      case .tooLarge: "Choose an image up to 10 MB"
      }
    }
  }

  static func load(_ url: URL) throws -> OrcaBotPicture {
    guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
      throw Problem.invalid
    }
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    return try prepare(file.read(upToCount: OrcaBotPicture.maxSourceBytes + 1) ?? Data())
  }

  static func prepare(_ bytes: Data) throws -> OrcaBotPicture {
    guard bytes.count <= OrcaBotPicture.maxSourceBytes else { throw Problem.tooLarge }
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      let type = CGImageSourceGetType(source), types.contains(where: { $0.identifier == type as String }),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = info[kCGImagePropertyPixelWidth] as? Int,
      let height = info[kCGImagePropertyPixelHeight] as? Int
    else { throw Problem.invalid }
    guard min(width, height) >= 128 else { throw Problem.tooSmall }
    let side = OrcaBotPicture.side
    let scale = min(1, Double(side) / Double(min(width, height)))
    let longest = min(4096, Int(ceil(Double(max(width, height)) * scale)))
    guard
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: longest
        ] as CFDictionary)
    else { throw Problem.invalid }
    let shorter = min(image.width, image.height)
    let crop = CGRect(
      x: (image.width - shorter) / 2, y: (image.height - shorter) / 2, width: shorter, height: shorter)
    guard let square = image.cropping(to: crop) else { throw Problem.invalid }

    // Orca keeps the canvas at 512 px even when a detailed photo exceeds the paired frame
    // budget. Repeating whole pixels after downsampling makes the PNG compress better.
    for detail in [side, 384, 256, 192] {
      let small = try draw(square, side: detail, quality: .high)
      let result = detail == side ? small : try draw(small, side: side, quality: .none)
      let png = NSMutableData()
      guard let output = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
      else { throw Problem.invalid }
      CGImageDestinationAddImage(output, result, nil)
      guard CGImageDestinationFinalize(output) else { throw Problem.invalid }
      if let picture = OrcaBotPicture(png: png as Data) { return picture }
    }
    throw Problem.invalid
  }

  private static func draw(_ image: CGImage, side: Int, quality: CGInterpolationQuality) throws -> CGImage {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Problem.invalid }
    context.interpolationQuality = quality
    context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    guard let result = context.makeImage() else { throw Problem.invalid }
    return result
  }
}
