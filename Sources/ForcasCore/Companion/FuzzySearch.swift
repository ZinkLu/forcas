import Foundation

public enum FuzzySearch {
  /// Exact prefixes and adjacent runs win, followed by matches on word boundaries.
  public static func score(_ input: String, in label: String) -> Int? {
    let query = input.lowercased().filter { !$0.isWhitespace }
    if query.isEmpty { return 0 }
    let haystack = Array(label.lowercased())
    var start = 0
    var score = 0
    for character in query {
      guard let match = haystack[start...].firstIndex(of: character) else { return nil }
      if match == 0 {
        score += 32
      } else if !haystack[match - 1].isLetter && !haystack[match - 1].isNumber {
        score += 12
      }
      if match == start { score += 16 }
      score -= min(12, match - start)
      start = match + 1
    }
    return score
  }
}
