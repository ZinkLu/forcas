import Foundation

/// One reader per subscribe request. Orca's append offsets count JavaScript
/// UTF-16 code units. A bad base invalidates this stream, never a partial line.
public struct OrcaLiveAppend: Sendable {
  public enum ReadError: Error { case needsSnapshot }
  private let tools: Bool
  private var bases: [String: String] = [:]
  private var order: [String] = []
  private var epoch: String?
  private var lastSequence: Int?

  public init(tools: Bool) { self.tools = tools }

  public mutating func read(_ frame: JSONValue) throws -> JSONValue {
    switch frame["type"]?.stringValue {
    case "snapshot", "reset":
      self = Self(tools: tools)
      let page = frame["page"]
      epoch = page?["epoch"]?.stringValue ?? page?["liveCursor"]?["epoch"]?.stringValue
      lastSequence = page?["liveCursor"]?["sequence"]?.intValue
      for item in page?["items"]?.arrayValue ?? [] {
        guard item["textAppend"] == nil else { throw ReadError.needsSnapshot }
        note(item)
      }
      return frame
    case "batch":
      guard var envelope = frame.objectValue, var batch = frame["batch"]?.objectValue else {
        throw ReadError.needsSnapshot
      }
      if let cursor = batch["cursor"], let current = cursor["epoch"]?.stringValue {
        guard epoch == nil || current == epoch else { throw ReadError.needsSnapshot }
        epoch = current
        if let sequence = cursor["sequence"]?.intValue {
          if let lastSequence, sequence < lastSequence { return frame }
          lastSequence = sequence
        }
      }
      for id in batch["removedItemIds"]?.stringArrayValue ?? [] { remove(id) }
      var items = batch["items"]?.arrayValue ?? []
      var changed = false
      for i in items.indices {
        if let append = items[i]["textAppend"] {
          items[i] = try expand(items[i], append: append)
          changed = true
        }
        note(items[i])
      }
      guard changed else { return frame }
      batch["items"] = .array(items)
      envelope["batch"] = .object(batch)
      return .object(envelope)
    default: return frame
    }
  }

  private func growing(_ item: JSONValue) -> String? {
    guard item["shortened"]?.boolValue != true, let body = item["body"] else { return nil }
    if body["kind"]?.stringValue == "tool-call" {
      return tools ? body["output"]?["head"]?.stringValue : nil
    }
    guard body["kind"]?.stringValue == "message",
      ["assistant", "reasoning"].contains(body["role"]?.stringValue),
      let blocks = body["blocks"]?.arrayValue, blocks.count == 1, blocks[0]["type"]?.stringValue == "text"
    else { return nil }
    return blocks[0]["text"]?.stringValue
  }

  private mutating func remove(_ id: String) {
    if bases.removeValue(forKey: id) != nil { order.removeAll { $0 == id } }
  }

  private mutating func note(_ item: JSONValue) {
    guard let key = item["itemId"]?.stringValue else { return }
    remove(key)
    guard let text = growing(item), let body = item["body"] else { return }
    if body["kind"]?.stringValue == "tool-call" {
      if body["state"]?.stringValue != "running" { return }
    } else if body["completedAt"] != nil {
      return
    }
    bases[key] = text
    order.append(key)
    if order.count > (tools ? 16 : 8) { remove(order[0]) }
  }

  private func expand(_ item: JSONValue, append: JSONValue) throws -> JSONValue {
    guard let id = item["itemId"]?.stringValue, let base = bases[id],
      base.utf16.count == append["from"]?.intValue,
      let suffix = append["text"]?.stringValue, growing(item) == "",
      var fields = item.objectValue, var body = fields["body"]?.objectValue
    else { throw ReadError.needsSnapshot }
    if var output = body["output"]?.objectValue, body["kind"]?.stringValue == "tool-call" {
      output["head"] = .string(base + suffix)
      body["output"] = .object(output)
    } else if var block = body["blocks"]?.arrayValue?.first?.objectValue {
      block["text"] = .string(base + suffix)
      body["blocks"] = .array([.object(block)])
    } else {
      throw ReadError.needsSnapshot
    }
    fields["body"] = .object(body)
    fields["textAppend"] = nil
    return .object(fields)
  }
}
