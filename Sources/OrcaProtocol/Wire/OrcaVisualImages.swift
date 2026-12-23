import Foundation

/// The pictures that a page names by path. An Agent writes `<img src="shot.png">` and relies on the app to
/// fill in the bytes, because the sandbox of a page reads neither files nor the network.
public enum OrcaVisualImages {
  /// The limits of Orca: for one picture, for all of a page, and for how many different ones it reads.
  public static let largest = 8 * 1_048_576
  public static let most = 16 * 1_048_576
  public static let count = 32
  private static let uses = 256
  /// A page of the largest size with all of its pictures and notes.
  public static let longestPage = OrcaVisualPage.limit + (most / 3 + 1) * 4 + uses * 4096

  /// One place that names a picture. The range counts UTF-8 bytes of the page.
  public struct Use: Equatable, Sendable {
    public let range: Range<Int>
    public let source: String
    /// It lies on a web server. Those are never asked, because the page could tell them what it knows.
    public let isWeb: Bool
  }

  public enum Failure: Error, Equatable, Sendable {
    case missing, notAnImage, tooLarge, web, unsupported, unavailable

    var words: String {
      switch self {
      case .missing: "Image not found"
      case .notAnImage: "Not an image file"
      case .tooLarge: "Image too large"
      case .web: "Images from the web are not loaded"
      case .unsupported: "Update Orca to see this image"
      case .unavailable: "Image unavailable"
      }
    }
  }

  public struct Picture: Equatable, Sendable {
    public let type: String
    public let data: Data
    public let revision: String

    public init(type: String, data: Data, revision: String = "") {
      self.type = type
      self.data = data
      self.revision = revision
    }

    var address: String { "data:\(type);base64," + data.base64EncodedString() }
  }

  // MARK: - The page with its pictures

  /// Reads each picture once and puts it, or a note that says why it is missing, where the page names it.
  /// - Parameters:
  ///   - climbs: Whether `../` can lead to a picture. The folder of a chat has nothing above it.
  ///   - read: Gets the source as the page wrote it, and how many bytes are left for it.
  public static func fill(
    _ html: String, climbs: Bool = false,
    read: @Sendable (_ source: String, _ limit: Int) async throws -> Picture
  ) async -> String {
    let bytes = Array(html.utf8)
    var finder = VisualImageFinder(bytes: bytes, climbs: climbs, limit: uses)
    let found = finder.run()
    guard !found.isEmpty else { return html }
    var order: [String] = []
    var copies: [String: Int] = [:]
    for use in found where !use.isWeb {
      if copies[use.source] == nil { order.append(use.source) }
      copies[use.source, default: 0] += 1
    }
    var addresses: [String: String] = [:]
    var budget = most
    var gone: Failure?
    for source in order.prefix(count) {
      let times = copies[source] ?? 1
      let room = min(largest, budget / times)
      var failure: Failure? = gone
      if failure == nil, room == 0 { failure = .tooLarge }
      if failure == nil {
        do {
          let picture = try await read(source, room)
          guard picture.data.count <= room else { throw Failure.tooLarge }
          guard isType(picture.type), !picture.data.isEmpty else { throw Failure.notAnImage }
          budget -= picture.data.count * times
          addresses[source] = picture.address
        } catch {
          let reason = error as? Failure ?? .unavailable
          // A host that lacks the method, or is gone, says the same about every other picture.
          if reason == .unsupported || !(error is Failure) { gone = reason }
          failure = reason
        }
      }
      if let failure { addresses[source] = note(for: source, failure) }
    }
    var output: [UInt8] = []
    var position = 0
    for use in found {
      output.append(contentsOf: bytes[position..<use.range.lowerBound])
      let address = use.isWeb ? note(for: use.source, .web) : addresses[use.source]
      output.append(contentsOf: (address ?? note(for: use.source, .unavailable)).utf8)
      position = use.range.upperBound
    }
    output.append(contentsOf: bytes[position...])
    return String(decoding: output, as: UTF8.self)
  }

  /// Without `?v=2` and `#part`.
  public static func plain(_ source: String) -> String { VisualImageFinder.plain(source) }

  static func find(in html: String, climbs: Bool = false) -> [Use] {
    var finder = VisualImageFinder(bytes: Array(html.utf8), climbs: climbs, limit: uses)
    return finder.run()
  }

  private static func isType(_ type: String) -> Bool {
    type.hasPrefix("image/")
      && type.utf8.dropFirst(6).allSatisfy {
        (48...57).contains($0) || (97...122).contains($0) || [43, 45, 46].contains($0)
      }
  }

  /// A picture in the place of the missing one. It names the file, and its text is safe in any quotes.
  static func note(for source: String, _ failure: Failure) -> String {
    let path = plain(source)
    let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    let name = last.count > 40 ? "\(last.prefix(18))…\(last.suffix(18))" : last
    func text(_ value: String) -> String {
      value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
    }
    let svg = """
      <svg xmlns="http://www.w3.org/2000/svg" width="320" height="96" viewBox="0 0 320 96" \
      font-family="system-ui,sans-serif" font-size="13" text-anchor="middle" fill="gray">\
      <rect x=".5" y=".5" width="319" height="95" rx="8" fill="gray" fill-opacity=".08" stroke="gray" \
      stroke-opacity=".5" stroke-dasharray="4 3"/>\
      <text x="160" y="44" font-weight="600">\(text(failure.words))</text>\
      <text x="160" y="64">\(text(name))</text></svg>
      """
    return "data:image/svg+xml," + (svg.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
  }

  // MARK: - From the host of a chat

  /// One picture that a page in the folder of a chat names. Orca decides which files a chat may show.
  public static func read(
    _ source: String, session: String, limit: Int, known: Picture? = nil,
    from client: any OrcaUnaryRpcTransport
  ) async throws -> Picture {
    var params: [String: JSONValue] = [
      "sessionId": .string(session), "src": .string(source), "maxBytes": .int(Int64(limit))
    ]
    if let known, known.data.count <= limit { params["knownRevision"] = .string(known.revision) }
    var picture: (type: String, revision: String, size: Int)?
    var data = Data()
    repeat {
      try Task.checkCancellation()
      let reply = try await call(params, on: client)
      if reply["unchanged"] == true, let known, picture == nil { return known }
      guard let revision = reply["revision"]?.stringValue, let type = reply["mimeType"]?.stringValue,
        let size = reply["sizeBytes"]?.intValue, reply["offset"]?.intValue == data.count,
        let part = reply["base64"]?.stringValue.flatMap({ Data(base64Encoded: $0) }), !part.isEmpty
      else { throw Failure.unavailable }
      guard size <= limit else { throw Failure.tooLarge }
      // It was written again in the meantime.
      if let picture, picture.revision != revision || picture.size != size { throw Failure.unavailable }
      picture = (type.lowercased(), revision, size)
      data.append(part)
      params["knownRevision"] = nil
      params["offset"] = .int(Int64(data.count))
    } while data.count < (picture?.size ?? 0)
    guard let picture, data.count == picture.size else { throw Failure.unavailable }
    return Picture(type: picture.type, data: data, revision: picture.revision)
  }

  private static func call(
    _ params: [String: JSONValue], on client: any OrcaUnaryRpcTransport
  ) async throws -> JSONValue {
    let reply: JSONValue
    do {
      reply = try await client.call(
        method: "agentSession.readVisualImage", params: params, timeoutSeconds: 15)
    } catch OrcaRpcError.rpcError(let code, _, _) where code == "method_not_found" {
      throw Failure.unsupported
    } catch OrcaRpcError.rpcError(_, _, _) {
      throw Failure.unavailable
    }
    guard reply["ok"] != true else { return reply }
    switch reply["error"]?.stringValue {
    case "not_found": throw Failure.missing
    case "not_an_image": throw Failure.notAnImage
    case "too_large": throw Failure.tooLarge
    default: throw Failure.unavailable
    }
  }
}

/// Goes through a page once. Comments, text and scripts that only mention a file are left alone.
struct VisualImageFinder {
  let bytes: [UInt8]
  let climbs: Bool
  let limit: Int
  private var found: [OrcaVisualImages.Use] = []

  init(bytes: [UInt8], climbs: Bool, limit: Int) {
    self.bytes = bytes
    self.climbs = climbs
    self.limit = limit
  }

  private static let attributes: Set = ["src", "href", "xlink:href", "poster", "background", "data-src"]
  /// Their `href` leads somewhere and draws nothing.
  private static let links: Set = ["a", "area", "link", "base"]
  private static let drawn: Set = ["img", "image"]
  private static let raw: Set = ["script", "style", "textarea", "title", "xmp", "noembed", "noframes"]
  private static let suffixes: Set = ["png", "jpg", "jpeg", "gif", "webp", "avif", "bmp", "svg"]

  mutating func run() -> [OrcaVisualImages.Use] {
    var at = 0
    while found.count < limit, let open = index(of: "<", from: at) {
      if starts("<!--", at: open) {
        guard let close = index(of: "-->", from: open + 4) else { break }
        at = close + 3
        continue
      }
      guard open + 1 < bytes.count, Self.isLetter(bytes[open + 1]) else {
        at = open + 1
        continue
      }
      var end = open + 1
      while end < bytes.count, !Self.isSpace(bytes[end]), bytes[end] != 0x2F, bytes[end] != 0x3E { end += 1 }
      let tag = text(open + 1..<end).lowercased()
      guard let next = attributes(of: tag, from: end) else { break }
      at = next
      guard Self.raw.contains(tag) else { continue }
      let close = index(of: "</" + tag, from: at) ?? bytes.count
      if tag == "style" { styles(at..<close) }
      if tag == "script" { script(at..<close) }
      at = close
    }
    return Array(found.prefix(limit))
  }

  /// - Returns: The place behind the tag. Nil when it never ends.
  private mutating func attributes(of tag: String, from start: Int) -> Int? {
    var at = start
    while at < bytes.count {
      if bytes[at] == 0x3E { return at + 1 }
      if Self.isSpace(bytes[at]) || bytes[at] == 0x2F {
        at += 1
        continue
      }
      let first = at
      at += 1
      while at < bytes.count, !Self.isSpace(bytes[at]), ![0x3D, 0x3E, 0x2F].contains(bytes[at]) { at += 1 }
      let name = text(first..<at).lowercased()
      var next = at
      while next < bytes.count, Self.isSpace(bytes[next]) { next += 1 }
      guard next < bytes.count, bytes[next] == 0x3D else { continue }
      at = next + 1
      while at < bytes.count, Self.isSpace(bytes[at]) { at += 1 }
      guard at < bytes.count else { return nil }
      let value: Range<Int>
      if bytes[at] == 0x22 || bytes[at] == 0x27 {
        guard let close = bytes[(at + 1)...].firstIndex(of: bytes[at]) else { return nil }
        value = at + 1..<close
        at = close + 1
      } else {
        let begin = at
        while at < bytes.count, !Self.isSpace(bytes[at]), bytes[at] != 0x3E { at += 1 }
        value = begin..<at
      }
      take(name, value, of: tag)
    }
    return nil
  }

  private mutating func take(_ name: String, _ value: Range<Int>, of tag: String) {
    if name == "style" {
      styles(value)
    } else if name == "srcset" {
      // `a.png 1x, b.png 2x`
      var at = value.lowerBound
      while at < value.upperBound {
        while at < value.upperBound, Self.isSpace(bytes[at]) || bytes[at] == 0x2C { at += 1 }
        let begin = at
        while at < value.upperBound, !Self.isSpace(bytes[at]) { at += 1 }
        var end = at
        while end > begin, bytes[end - 1] == 0x2C { end -= 1 }
        add(begin..<end, isDrawn: true)
        guard end == at else { continue }
        while at < value.upperBound, bytes[at] != 0x2C { at += 1 }
      }
    } else if Self.attributes.contains(name), !(name.hasSuffix("href") && Self.links.contains(tag)) {
      add(value, isDrawn: Self.drawn.contains(tag))
    }
  }

  private mutating func styles(_ range: Range<Int>) {
    var at = range.lowerBound
    while at < range.upperBound {
      if starts("/*", at: at) {
        at = index(of: "*/", from: at + 2).map { $0 + 2 } ?? range.upperBound
        continue
      }
      guard starts("url(", at: at) else {
        at += 1
        continue
      }
      at += 4
      while at < range.upperBound, Self.isSpace(bytes[at]) { at += 1 }
      guard at < range.upperBound else { return }
      let quote: UInt8? = bytes[at] == 0x22 || bytes[at] == 0x27 ? bytes[at] : nil
      let begin = quote == nil ? at : at + 1
      at = begin
      while at < range.upperBound, bytes[at] != quote ?? 0x29 { at += 1 }
      add(begin..<at, isDrawn: false)
    }
  }

  /// A path in a script can just as well be a caption. Only a whole `file:` address stands for the picture.
  private mutating func script(_ range: Range<Int>) {
    var at = range.lowerBound
    while let start = index(of: "file://", from: at, to: range.upperBound) {
      at = start + 7
      guard start > range.lowerBound, [0x22, 0x27, 0x60].contains(bytes[start - 1]) else { continue }
      let quote = bytes[start - 1]
      while at < range.upperBound, bytes[at] != quote, bytes[at] != 0x0A, bytes[at] != 0x5C { at += 1 }
      if at < range.upperBound, bytes[at] == quote { add(start..<at, isDrawn: false) }
    }
  }

  private mutating func add(_ range: Range<Int>, isDrawn: Bool) {
    var (low, high) = (range.lowerBound, range.upperBound)
    while low < high, Self.isSpace(bytes[low]) { low += 1 }
    while low < high, Self.isSpace(bytes[high - 1]) { high -= 1 }
    guard low < high, high - low <= 1024, found.count < limit else { return }
    let source = text(low..<high)
    let head = source.prefix(8).lowercased()
    let isWeb = head.hasPrefix("http://") || head.hasPrefix("https://") || head.hasPrefix("//")
    // `url()` also names fonts, so there only the ending tells.
    guard isWeb ? isDrawn || Self.hasSuffix(Self.plain(source)) : Self.isPath(source, climbs: climbs) else {
      return
    }
    found.append(.init(range: low..<high, source: source, isWeb: isWeb))
  }

  // MARK: - Paths

  /// Without `?v=2` and `#part`. A `#` can also be a part of the path, as in `C#/plot.png`.
  static func plain(_ source: String) -> String {
    let path = source.firstIndex(of: "?").map { String(source[..<$0]) } ?? source
    guard !hasSuffix(path), let mark = path.lastIndex(of: "#"), mark > path.startIndex else { return path }
    return plain(String(path[..<mark]))
  }

  private static func hasSuffix(_ path: String) -> Bool {
    guard let dot = path.lastIndex(of: ".") else { return false }
    return suffixes.contains(path[path.index(after: dot)...].lowercased())
  }

  static func isPath(_ source: String, climbs: Bool) -> Bool {
    let path = plain(source)
    guard hasSuffix(path), !path.unicodeScalars.contains(where: { $0.value < 32 }) else { return false }
    let names = path.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" })
    guard climbs || !names.contains("..") else { return false }
    if path.lowercased().hasPrefix("file://") || OrcaHostPath.isAbsolute(path) { return true }
    guard !path.contains(":"), !path.contains("\\"), !path.hasPrefix("#") else { return false }
    return names.enumerated().allSatisfy { place, name in
      if name == "." { return place == 0 || climbs }
      if name == ".." { return climbs }
      return !name.isEmpty && name.first != "." && name.first != " "
    }
  }

  // MARK: - Bytes

  private func text(_ range: Range<Int>) -> String { String(decoding: bytes[range], as: UTF8.self) }

  private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }
  private static func isLetter(_ byte: UInt8) -> Bool { (97...122).contains(byte | 0x20) }

  /// ASCII letters match in both cases.
  private func starts(_ word: StaticString, at index: Int) -> Bool {
    word.withUTF8Buffer { matches($0, at: index) }
  }

  private func matches(_ word: some Collection<UInt8>, at index: Int) -> Bool {
    guard index + word.count <= bytes.count else { return false }
    var place = index
    for expected in word {
      let byte = bytes[place]
      guard byte == expected || ((65...90).contains(byte) && byte | 0x20 == expected) else { return false }
      place += 1
    }
    return true
  }

  private func index(of word: String, from start: Int, to end: Int? = nil) -> Int? {
    let word = Array(word.utf8)
    let last = (end ?? bytes.count) - word.count
    guard start <= last else { return nil }
    for place in start...last where matches(word, at: place) { return place }
    return nil
  }
}
