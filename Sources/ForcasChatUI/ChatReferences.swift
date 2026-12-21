import Foundation

/// A presentation of committed leading mentions. Keep each delimiter and escape so that
/// editing the remaining draft cannot change the command or file expression sent to Orca.
struct ChatReferences: Equatable, Sendable {
  struct Part: Equatable, Sendable {
    let raw: String
    let title: String
    var skill: Bool { raw.hasPrefix("$") }
  }
  let parts: [Part]
  let body: String
  var prefix: String { parts.map(\.raw).joined() }

  init(_ text: String, editing: Bool = true) {
    var rest = text[...]
    var refs: [Part] = []
    let limit = editing ? 2 : 8
    while refs.count < limit, let marker = rest.first, marker == "@" || marker == "$" {
      var tail = rest.dropFirst()
      var title = String(marker)
      if marker == "@", tail.first == "\"" {
        tail = tail.dropFirst()
        var closed = false
        while let c = tail.first, !c.isNewline, title.utf8.count < 4096 {
          tail = tail.dropFirst()
          if c == "\"" {
            closed = true
            break
          }
          if c == "\\", let next = tail.first, next == "\"" || next == "\\" {
            title.append(next)
            tail = tail.dropFirst()
          } else {
            title.append(c)
          }
        }
        guard closed else { break }
      } else {
        let name = tail.prefix(4096).prefix(while: { !$0.isWhitespace })
        guard name.first != "$", name.first != "(", !name.contains("\u{60}") else { break }
        title += name
        tail = tail.dropFirst(name.count)
      }
      guard title.count > 1, (!editing && tail.isEmpty) || tail.first?.isWhitespace == true else { break }
      if editing && tail.first?.isNewline == true { break }
      if !tail.isEmpty { tail = tail.dropFirst() }
      refs.append(Part(raw: String(rest[..<tail.startIndex]), title: title))
      rest = tail
    }
    parts = refs
    body = String(rest)
  }

  func removing(_ index: Int) -> String {
    parts.indices.compactMap { $0 == index ? nil : parts[$0].raw }.joined() + body
  }
}
