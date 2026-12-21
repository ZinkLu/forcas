import AppKit
import Foundation

// Render the same upstream Lucide terminal used for the idle PTY glyph.
// The script never creates an application or an on-screen drawing surface.
enum IconError: Error {
  case invalidArguments, missingGlyph, bitmap, conversion
}

@MainActor
func raster(_ glyph: NSImage, pixels: Int) throws -> Data {
  guard
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
    let context = NSGraphicsContext(bitmapImageRep: bitmap)
  else { throw IconError.bitmap }
  NSGraphicsContext.saveGraphicsState()
  defer { NSGraphicsContext.restoreGraphicsState() }
  NSGraphicsContext.current = context
  context.imageInterpolation = .high
  let canvas = context.cgContext
  let scale = CGFloat(pixels) / 1024
  canvas.scaleBy(x: scale, y: scale)
  let face = NSBezierPath(
    roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824),
    xRadius: 188, yRadius: 188)
  NSGraphicsContext.saveGraphicsState()
  let shadow = NSShadow()
  shadow.shadowColor = NSColor.black.withAlphaComponent(0.24)
  shadow.shadowBlurRadius = 28 * scale
  shadow.shadowOffset = NSSize(width: 0, height: -12 * scale)
  shadow.set()
  NSColor(calibratedWhite: 0.18, alpha: 1).setFill()
  face.fill()
  NSGraphicsContext.restoreGraphicsState()
  let top = NSColor(srgbRed: 0.24, green: 0.27, blue: 0.33, alpha: 1)
  let bottom = NSColor(srgbRed: 0.065, green: 0.071, blue: 0.095, alpha: 1)
  NSGradient(starting: top, ending: bottom)?.draw(in: face, angle: -90)
  NSColor.white.withAlphaComponent(0.28).setStroke()
  face.lineWidth = 6
  face.stroke()
  let mark = NSRect(x: 168, y: 170, width: 688, height: 688)
  canvas.beginTransparencyLayer(auxiliaryInfo: nil)
  glyph.draw(in: mark, from: .zero, operation: .sourceOver, fraction: 1)
  NSColor(srgbRed: 0.96, green: 0.97, blue: 0.99, alpha: 1).setFill()
  mark.fill(using: .sourceAtop)
  canvas.endTransparencyLayer()
  context.flushGraphics()
  guard let data = bitmap.representation(using: .png, properties: [:]) else { throw IconError.bitmap }
  return data
}

@MainActor
func buildIcon() throws {
  guard CommandLine.arguments.count == 2 else { throw IconError.invalidArguments }
  let output = URL(fileURLWithPath: CommandLine.arguments[1])
  let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/Forcas/Resources/Assets/terminal.svg")
  guard let glyph = NSImage(contentsOf: source) else { throw IconError.missingGlyph }
  glyph.cacheMode = .never
  let fm = FileManager.default
  let temp = fm.temporaryDirectory.appendingPathComponent(
    "forcas-icon-\(UUID().uuidString)", isDirectory: true)
  let iconset = temp.appendingPathComponent("Forcas.iconset", isDirectory: true)
  try fm.createDirectory(at: iconset, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: temp) }
  for size in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
      let suffix = density == 2 ? "@2x" : ""
      let path = iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
      try raster(glyph, pixels: size * density).write(to: path)
    }
  }
  let process = Process()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
  process.arguments = ["-c", "icns", iconset.path, "-o", output.path]
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { throw IconError.conversion }
}

try buildIcon()
