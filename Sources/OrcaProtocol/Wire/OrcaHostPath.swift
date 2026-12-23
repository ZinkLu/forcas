import Foundation

/// Paths on another computer. The path's own syntax decides how it compares, never this Mac.
public enum OrcaHostPath {
  /// `C:\Users`, `\\server\share` or `//server/share`.
  public static func isWindows(_ path: String) -> Bool {
    let head = Array(path.utf8.prefix(3))
    guard head.count >= 2 else { return false }
    if isSlash(head[0]) { return head[1] == head[0] }
    return head.count == 3 && head[1] == UInt8(ascii: ":") && isSlash(head[2])
      && (65...90).contains(head[0] & ~0x20)
  }

  public static func isAbsolute(_ path: String) -> Bool { path.hasPrefix("/") || isWindows(path) }

  /// The last part of a path, also when it ends with a slash.
  public static func name(_ path: String) -> String { parts(path).last ?? "" }

  public static func join(_ folder: String, _ name: String) -> String {
    let separator = isWindows(folder) && !folder.contains("/") ? "\\" : "/"
    return folder.hasSuffix("/") || folder.hasSuffix("\\") ? folder + name : folder + separator + name
  }

  /// The folder a path is in, and what follows its last slash. A path that is still being typed has no more yet.
  public static func split(_ path: String) -> (folder: String, name: String) {
    let windows = isWindows(path)
    guard let cut = path.lastIndex(where: { $0 == "/" || (windows && $0 == "\\") }) else { return ("", path) }
    let folder = path[..<cut]
    // The first slash of `/a` and `C:\a` is the folder itself.
    let isRoot = folder.isEmpty || (windows && folder.count == 2)
    return (String(isRoot ? path[...cut] : folder), String(path[path.index(after: cut)...]))
  }

  /// Whether both spell one folder. macOS writes accents in two ways, and Windows ignores case.
  public static func isSame(_ left: String, _ right: String) -> Bool { key(left) == key(right) }

  /// Whether `path` is `folder` or lies inside it.
  public static func contains(_ folder: String, _ path: String) -> Bool {
    let (root, candidate) = (key(folder), key(path))
    return isAbsolute(folder) && isWindows(folder) == isWindows(path) && candidate.starts(with: root)
  }

  /// `path` as seen from `folder`, in its own spelling. Empty for the folder itself, nil outside it.
  /// A path that climbs with `..` is never inside.
  public static func relative(_ path: String, to folder: String) -> String? {
    guard contains(folder, path), !parts(path).contains("..") else { return nil }
    return parts(path).dropFirst(parts(folder).count).joined(separator: "/")
  }

  static func parts(_ path: String) -> [String] {
    let windows = isWindows(path)
    return path.unicodeScalars.split { $0 == "/" || (windows && $0 == "\\") }.map(String.init)
      .filter { $0 != "." }
  }

  private static func key(_ path: String) -> [String] {
    let windows = isWindows(path)
    return parts(path.precomposedStringWithCanonicalMapping).map { windows ? $0.lowercased() : $0 }
  }

  private static func isSlash(_ byte: UInt8) -> Bool {
    byte == UInt8(ascii: "/") || byte == UInt8(ascii: "\\")
  }
}
