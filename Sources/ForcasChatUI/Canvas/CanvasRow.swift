import OrcaProtocol

/// One row of the chat page, in the words of `Scripts/Canvas/src/types.ts`.
struct CanvasRow: Equatable {
  let id: String
  private(set) var fields: [String: JSONValue]
  /// When the running part began, in milliseconds since 1970. The page counts on from there by itself, so
  /// the passing of time alone never makes a row different.
  let since: Double?

  init(_ id: String, _ kind: String, since: Double? = nil, _ fields: KeyValuePairs<String, JSONValue?>) {
    self.id = id
    self.since = since
    self.fields = JSONValue.fields(fields)
    self.fields["kind"] = .string(kind)
    self.fields["id"] = .string(id)
  }

  init(_ id: String, _ kind: String, values: [String: JSONValue]) {
    self.id = id
    since = nil
    fields = values
    fields["kind"] = .string(kind)
    fields["id"] = .string(id)
  }

  var kind: String { fields["kind"]?.stringValue ?? "" }

  func json(now: Double) -> JSONValue {
    guard let since, since > 0 else { return .object(fields) }
    var fields = fields
    fields["ms"] = .int(Int64(min(604_800_000, max(0, now - since))))
    return .object(fields)
  }

  /// The text that `next` adds to this answer, when nothing else about it changed. `base` is counted like
  /// JavaScript counts: a row of emoji or combined letters is longer there than in Swift.
  func appended(by next: CanvasRow) -> (base: Int, text: String)? {
    guard kind == "answer", next.kind == "answer", let old = fields["markdown"]?.stringValue,
      let new = next.fields["markdown"]?.stringValue, new.utf8.count > old.utf8.count,
      new.utf8.starts(with: old.utf8)
    else { return nil }
    var same = next
    same.fields["markdown"] = .string(old)
    guard same == self else { return nil }
    return (old.utf16.count, String(decoding: new.utf8.dropFirst(old.utf8.count), as: UTF8.self))
  }
}

extension JSONValue {
  /// Leaves out what is nil.
  static func fields(_ values: KeyValuePairs<String, JSONValue?>) -> [String: JSONValue] {
    var result: [String: JSONValue] = [:]
    for (key, value) in values {
      if let value { result[key] = value }
    }
    return result
  }

  static func record(_ values: KeyValuePairs<String, JSONValue?>) -> JSONValue { .object(fields(values)) }

}

/// Values that are left out when they say nothing. `JSONValue` can be written as `nil` too, which means
/// null, so these return early instead of choosing between a value and `nil` in one expression.
extension Optional where Wrapped == JSONValue {
  static func words(_ text: String?) -> JSONValue? {
    guard let text, !text.isEmpty else { return .none }
    return JSONValue.string(text)
  }

  static func number(_ value: Int?) -> JSONValue? {
    guard let value else { return .none }
    return JSONValue.int(Int64(value))
  }

  static func flag(_ on: Bool) -> JSONValue? {
    guard on else { return .none }
    return JSONValue.bool(true)
  }

  static func list(_ values: [JSONValue]) -> JSONValue? {
    guard !values.isEmpty else { return .none }
    return JSONValue.array(values)
  }
}

/// The smallest set of changes that turns the rows on the page into the next ones.
enum CanvasDiff {
  static func ops(from old: [CanvasRow], to new: [CanvasRow], older: Bool, now: Double) -> [JSONValue] {
    var ops: [JSONValue] = []
    let known = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let kept = Set(new.map(\.id))
    func remove(_ id: String) { ops.append(["op": "remove", "id": .string(id)]) }
    var order: [String] = []
    for row in old {
      if kept.contains(row.id) { order.append(row.id) } else { remove(row.id) }
    }
    // Rows before everything that was there are older turns. The page keeps the reader's place for them.
    var start = 0
    if !order.isEmpty {
      start = new.firstIndex { known[$0.id] != nil } ?? 0
      if start > 0 {
        let rows = new[..<start].map { $0.json(now: now) }
        ops.append(["op": "prepend", "rows": .array(rows), "older": .bool(older)])
        order.insert(contentsOf: new[..<start].map(\.id), at: 0)
      }
    }
    for index in new.indices.dropFirst(start) {
      let row = new[index]
      var isPlaced = index < order.count && order[index] == row.id
      if !isPlaced, known[row.id] != nil {
        // It moved. This is rare, so it goes and comes back.
        order.removeAll { $0 == row.id }
        remove(row.id)
      } else if isPlaced, let was = known[row.id] {
        if was == row { continue }
        if let more = was.appended(by: row) {
          ops.append([
            "op": "append", "id": .string(row.id), "base": .int(Int64(more.base)), "text": .string(more.text)
          ])
          continue
        }
      } else {
        isPlaced = false
      }
      if !isPlaced { order.insert(row.id, at: index) }
      let before = index == 0 ? "" : new[index - 1].id
      ops.append(["op": "upsert", "row": row.json(now: now), "after": .string(before)])
    }
    return ops
  }
}
