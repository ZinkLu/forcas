import Foundation

enum IconError: Error {
  case invalidArguments
  case toolFailed(String, Int32)
}

func run(_ tool: String, _ arguments: [String]) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: tool)
  process.arguments = arguments
  process.standardOutput = FileHandle.nullDevice
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    throw IconError.toolFailed(tool, process.terminationStatus)
  }
}

func buildIcon() throws {
  guard CommandLine.arguments.count == 2 else { throw IconError.invalidArguments }
  let output = CommandLine.arguments[1]
  // The export of ForcasAppIcon-macos-icns.svg already includes the macOS padding and shadow.
  let master = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("AppIcon/ForcasAppIcon-1024.png")
  let fm = FileManager.default
  let iconset = fm.temporaryDirectory.appendingPathComponent("Forcas-\(UUID().uuidString).iconset")
  try fm.createDirectory(at: iconset, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: iconset) }

  for size in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
      let pixels = String(size * density)
      let suffix = density == 2 ? "@2x" : ""
      let path = iconset.appendingPathComponent("icon_\(size)x\(size)\(suffix).png")
      try run("/usr/bin/sips", ["-z", pixels, pixels, master.path, "--out", path.path])
    }
  }
  try run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", output])
}

try buildIcon()
