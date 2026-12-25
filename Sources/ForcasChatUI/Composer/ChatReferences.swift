import Foundation

/// Committed leading `@file` and `$skill` mentions parsed out of a sent user message.
struct ChatReferences: Equatable, Sendable {
  struct Part: Equatable, Sendable {
    let title: String
    let skill: Bool
  }
  let parts: [Part]
  let body: String

  init(_ text: String) {
    var rest = text[...]
    var refs: [Part] = []
    while refs.count < 8, let marker = rest.first, marker == "@" || marker == "$" {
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
      guard title.count > 1, tail.isEmpty || tail.first?.isWhitespace == true else { break }
      if !tail.isEmpty { tail = tail.dropFirst() }
      refs.append(Part(title: title, skill: marker == "$"))
      rest = tail
    }
    parts = refs
    body = String(rest)
  }
}
