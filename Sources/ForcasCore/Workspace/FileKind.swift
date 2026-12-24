import Foundation

/// What a file is, as far as its name says. It decides the icon and the tint of a row.
public enum FileKind: String, CaseIterable, Sendable {
  case swift, typescript, react, javascript, json, markdown, elyx, shell, code, config
  case image, pdf, video, audio, archive, text, unknown

  private static let names: [String: Self] = ["makefile": .shell, "license": .text]

  private static let extensions: [String: Self] = {
    let groups: [(Self, String)] = [
      (.swift, "swift"), (.typescript, "ts mts cts"), (.react, "tsx jsx"), (.javascript, "js mjs cjs"),
      (.json, "json jsonc json5"), (.markdown, "md mdx markdown"), (.elyx, "elyx"),
      (.shell, "sh bash zsh fish"), (.code, "py go rs rb java kt c cpp h css html vue sql"),
      (.config, "yml yaml toml plist ini conf env lock"),
      (.image, "png jpg jpeg gif webp heic heif avif svg icns tif tiff bmp"), (.pdf, "pdf"),
      (.video, "mp4 mov m4v webm mpg"), (.audio, "mp3 m4a wav flac aac aiff caf"),
      (.archive, "zip gz tar 7z dmg"), (.text, "txt log csv")
    ]
    var table: [String: Self] = [:]
    for (kind, list) in groups {
      for name in list.split(separator: " ") { table[String(name)] = kind }
    }
    return table
  }()

  /// The whole name counts first, then its longest extension.
  public init(name: String) {
    let name = name.lowercased()
    var rest = name[...]
    var found = Self.names[name]
    while found == nil, let dot = rest.firstIndex(of: ".") {
      rest = rest[rest.index(after: dot)...]
      found = Self.extensions[String(rest)]
    }
    self = found ?? .unknown
  }

  public var icon: String { "file-type-" + rawValue }

  /// The host sends its bytes only for a preview, which this Mac then keeps.
  public var isMedia: Bool { [.image, .pdf, .video, .audio].contains(self) }
}
