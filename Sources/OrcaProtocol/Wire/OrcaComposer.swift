import Foundation

public struct OrcaComposerCommand: Identifiable, Equatable, Sendable, Hashable {
  public enum Category: String, Sendable {
    case command = "/"
    case skill = "$"
    case file = "@"
  }
  public var id: String { category.rawValue + name + "\0" + (path ?? "") }
  public var token: String { category.rawValue + name }
  public let category: Category
  public let name: String
  public let description: String?
  public let path: String?
  public init(_ category: Category, name: String, description: String? = nil, path: String? = nil) {
    self.category = category
    self.name = name
    self.description = description
    self.path = path
  }
  public static func parse(_ value: JSONValue) -> [Self] {
    var seen = Set<String>()
    return (value["commands"]?.arrayValue ?? []).compactMap { row in
      guard let name = row["name"]?.stringValue?.nonEmpty else { return nil }
      let entry = Self(
        row["kind"] == "skill" ? .skill : .command, name: name,
        description: row["description"]?.stringValue ?? row["argumentHint"]?.stringValue,
        path: row["path"]?.stringValue)
      return seen.insert(entry.id).inserted ? entry : nil
    }
  }
}

public struct OrcaComposerOptions: Equatable, Sendable {
  public let permission: String?
  public let fastMode: Bool?
  public let serviceTier: String?
  public let interaction: String?
  public struct Category: Equatable, Sendable {
    public let name: String
    public let tokens: Int
    public let deferred: Bool
  }
  public let window: Int?
  public let categories: [Category]
  public let hostGoal: Bool
  public let rewind: Bool
  public let contextFloorEpoch: String?
  public let contextFloorSequence: Int?
  public let goal: String?
  public let contextPercent: Int?
  public let tokens: Int?
  public init(_ raw: JSONValue = .null) {
    let current = raw["current"]
    permission = current?["permissionMode"]?.stringValue
    fastMode =
      raw["fastModeSupport"]?["supported"]?.boolValue == true
      ? (current?["fastMode"]?.boolValue ?? false) : nil
    serviceTier = current?["serviceTier"]?.stringValue
    interaction = current?["interactionMode"]?.stringValue
    let active = raw["threadGoal"]?["current"] ?? raw["reportedThreadGoal"]?["current"]
    rewind = raw["rewind"]?["supported"] == true
    let floor =
      raw["contextUsage"]?["contextFloor"] ?? raw["threadGoal"]?["contextFloor"]
      ?? raw["reportedThreadGoal"]?["contextFloor"]
    contextFloorEpoch = floor?["epoch"]?.stringValue
    contextFloorSequence = floor?["sequence"]?.intValue
    hostGoal = raw["threadGoal"]?.objectValue != nil
    goal = active?["objective"]?.stringValue?.nonEmpty
    let context = raw["contextUsage"]?["current"]
    let used = context?["used"]
    window = used?["windowTokens"]?.intValue ?? context?["window"]?["tokens"]?.intValue
    categories = (used?["categories"]?.arrayValue ?? []).prefix(64).compactMap { row in
      guard let name = row["name"]?.stringValue, let count = row["tokens"]?.intValue, count >= 0 else {
        return nil
      }
      return Category(name: name, tokens: count, deferred: row["deferred"] == true)
    }
    let usage = used?["usage"]
    let count = ["inputTokens", "cacheCreationInputTokens", "cacheReadInputTokens"].compactMap {
      usage?[$0]?.doubleValue
    }.reduce(0, +)
    tokens = used?["usedTokens"]?.intValue ?? (used?["kind"] == "estimate" ? Int(exactly: count) : nil)
    if let percent = used?["percentage"]?.doubleValue {
      contextPercent = Int(exactly: percent.rounded())
    } else if let window = context?["window"]?["tokens"]?.doubleValue, window > 0, let tokens {
      contextPercent = Int(exactly: (100 * Double(tokens) / window).rounded())
    } else {
      contextPercent = nil
    }
  }
  public static func permissions(_ agent: String?) -> [String] {
    switch agent {
    case "claude", "qwen-code", "devin", "codebuddy": ["ask", "accept-edits", "auto", "full-access"]
    case "codex", "kimi", "goose", "droid": ["ask", "auto", "full-access"]
    case "antigravity", "hermes": ["ask", "accept-edits", "full-access"]
    case "pi", "aug", nil: []
    default: ["ask", "full-access"]
    }
  }
}
