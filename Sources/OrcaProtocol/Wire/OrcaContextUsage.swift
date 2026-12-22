import Foundation

/// How full a chat's context window is, ready to draw.
public struct OrcaContextUsage: Equatable, Sendable {
  public struct Category: Equatable, Sendable {
    public let name: String
    public let tokens: Int
    /// Counted outside the used total until the agent loads it.
    public let deferred: Bool

    public init(name: String, tokens: Int, deferred: Bool = false) {
      self.name = name
      self.tokens = tokens
      self.deferred = deferred
    }
  }

  /// Rounded, not clamped: a chat over its limit reads above 100.
  public let percent: Int
  /// Nil, along with `window`, when the agent states only a percentage.
  public let tokens: Int?
  public let window: Int?
  /// The agent's own breakdown, if it gives one.
  public let categories: [Category]

  public init(percent: Int, tokens: Int? = nil, window: Int? = nil, categories: [Category] = []) {
    self.percent = percent
    self.tokens = tokens
    self.window = window
    self.categories = categories
  }
}

/// What a turn row, an options answer or a live push says about the context. The count in use and the
/// window are measured apart, so either can be missing, and each carries the host's time of measurement.
public struct OrcaContextFacts: Equatable, Sendable {
  private enum Count: Equatable, Sendable {
    /// The agent measured the count against its own window.
    case measured(OrcaContextUsage)
    /// The last response's tokens, to be read against the reported window.
    case tokens(Int)
    /// No count holds right now, for example after a compaction or a model change.
    case unknown
  }

  private struct Fact<Value: Equatable & Sendable>: Equatable, Sendable {
    let value: Value
    let at: Double
  }

  private var used: Fact<Count>?
  private var window: Fact<Int>?

  public init() {}

  /// Nil unless `raw` is an object: a host that sends null has nothing to say.
  public init?(_ raw: JSONValue?) {
    guard let raw, raw.objectValue != nil else { return nil }
    if let part = raw["used"], part.objectValue != nil {
      used = Fact(value: Self.count(part), at: part["capturedAt"]?.doubleValue ?? 0)
    }
    if let part = raw["window"], let tokens = Self.whole(part["tokens"]?.doubleValue), tokens > 0 {
      window = Fact(value: tokens, at: part["capturedAt"]?.doubleValue ?? 0)
    }
  }

  /// True once anything was said about the count, even that it is unknown.
  public var counted: Bool { used != nil }

  /// Nil while no count holds: never measured, unknown since a change, or a kind this version can't read.
  public var usage: OrcaContextUsage? {
    switch used?.value {
    case .measured(let usage): return usage
    case .tokens(let tokens):
      guard let window = window?.value, let percent = Self.share(tokens, of: window) else { return nil }
      return OrcaContextUsage(percent: percent, tokens: tokens, window: window)
    case .unknown, nil: return nil
    }
  }

  /// Takes each part that `other` measured no earlier than this did.
  public func updated(by other: Self?) -> Self {
    guard let other else { return self }
    var next = self
    next.used = Self.newest(used, other.used)
    next.window = Self.newest(window, other.window)
    return next
  }

  private static func newest<Value>(_ fact: Fact<Value>?, _ other: Fact<Value>?) -> Fact<Value>? {
    guard let fact, let other else { return fact ?? other }
    return other.at >= fact.at ? other : fact
  }

  private static func count(_ raw: JSONValue) -> Count {
    let percent = whole(raw["percentage"]?.doubleValue)
    switch raw["kind"]?.stringValue {
    case "report":
      let tokens = whole(raw["usedTokens"]?.doubleValue)
      let window = whole(raw["windowTokens"]?.doubleValue)
      guard let percent = percent ?? share(tokens, of: window) else { return .unknown }
      return .measured(
        OrcaContextUsage(
          percent: percent, tokens: tokens, window: window, categories: categories(raw["categories"])))
    case "percentage":
      guard let percent else { return .unknown }
      return .measured(OrcaContextUsage(percent: percent))
    case "estimate":
      guard let usage = raw["usage"], usage.objectValue != nil else { return .unknown }
      // The response itself enters the context with the next request, which counts it as input.
      let input = ["inputTokens", "cacheCreationInputTokens", "cacheReadInputTokens"].reduce(0.0) {
        $0 + (usage[$1]?.doubleValue ?? 0)
      }
      guard let tokens = whole(input) else { return .unknown }
      return .tokens(tokens)
    default: return .unknown
    }
  }

  private static func categories(_ raw: JSONValue?) -> [OrcaContextUsage.Category] {
    (raw?.arrayValue ?? []).prefix(64).compactMap { row in
      guard let name = row["name"]?.stringValue, let tokens = whole(row["tokens"]?.doubleValue) else {
        return nil
      }
      return OrcaContextUsage.Category(name: name, tokens: tokens, deferred: row["deferred"] == true)
    }
  }

  private static func share(_ tokens: Int?, of window: Int?) -> Int? {
    guard let tokens, let window, window > 0 else { return nil }
    return whole(Double(tokens) / Double(window) * 100)
  }

  /// Rounds a count from the wire. Nil if it is negative, not finite or too large to hold.
  private static func whole(_ value: Double?) -> Int? {
    guard let value, value >= 0 else { return nil }
    return Int(exactly: value.rounded())
  }
}
