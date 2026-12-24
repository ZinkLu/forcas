import Foundation

/// The words that answer a Bot's question.
///
/// The host pairs each line with a question by the words in front of its arrow, so this follows Orca's own
/// functions character for character. A small difference would leave the question half answered.
///
/// Ported from Orca, `src/shared/bots/bot-item-ask.ts` and `bot-item-answer-lines.ts`.
/// MIT License, Copyright (c) 2026 Lovecast Inc. The notice is in `Resources/ThirdPartyNotices.txt`.
public enum BotItemAnswerText {
  public typealias Decision = BotItemQuestion.Decision

  /// A question's first line with words, without its Markdown marks.
  public static func questionLine(_ text: String) -> String {
    for line in lines(text) {
      let plain = plainLine(line)
      if !plain.isEmpty { return plain }
    }
    return ""
  }

  /// Checked labels in the Bot's order, then the person's own words.
  public static func picksText(
    _ replies: [BotItemQuestion.Reply], checked: Set<String>, other: String? = nil
  ) -> String {
    var parts = replies.map(\.label).filter(checked.contains)
    let extra = trimmed(other ?? "")
    if !extra.isEmpty { parts.append(extra) }
    return parts.joined(separator: ", ")
  }

  /// One line per answered question. A question left out keeps an empty line when a later one with the same
  /// first line is answered, because lines pair by position then.
  public static func answersText(_ decisions: [Decision], _ answers: [String?]) -> String {
    let leads = decisions.map { questionLine($0.question) }
    let words = decisions.indices.map { index in
      collapsed(answers.indices.contains(index) ? answers[index] ?? "" : "")
    }
    return decisions.indices.compactMap { index -> String? in
      let head = leads[index] + " →"
      let answer = words[index]
      if answer.isEmpty {
        let keepsPlace = leads.indices.contains {
          $0 > index && leads[$0] == leads[index] && !words[$0].isEmpty
        }
        return keepsPlace ? head : nil
      }
      if decisions.count == 1, let reply = decisions[index].replies.first(where: { $0.label == answer }) {
        return reply.label
      }
      // More spaces keep the line from starting like a longer question, and read the same.
      var separator = " "
      while lineHeads(decisions, head + separator + answer).contains(where: {
        ($0?.utf16.count ?? 0) > head.utf16.count
      }) {
        separator += " "
      }
      return head + separator + answer
    }.joined(separator: "\n")
  }

  // MARK: - Pairing

  /// For each question, the “Question →” this line starts with.
  private static func lineHeads(_ decisions: [Decision], _ line: String) -> [String?] {
    let heads = decisions.map { decision in questionLeads(decision.question).map { $0 + " →" } }
    let current = heads.map { starts(line, with: $0[0]) ? $0[0] : nil }
    let longest = current.map { $0?.utf16.count ?? 0 }.max() ?? 0
    return heads.indices.map { index in
      current[index]
        ?? heads[index].dropFirst().first { $0.utf16.count > longest && starts(line, with: $0) }
    }
  }

  /// The first line as this version writes it, then as older versions did.
  private static func questionLeads(_ text: String) -> [String] {
    let first = lines(text).first { !trimmed($0).isEmpty } ?? ""
    let legacy = trimmed(
      replacing(codeSpan, in: inline(replacing(leadingMark, in: trimmed(first), with: ""))))
    let line = questionLine(text)
    return legacy.isEmpty || legacy == line ? [line] : [line, legacy]
  }

  // MARK: - Markdown marks

  // The host's patterns are JavaScript, where `\w` and `\d` are ASCII and `\s` is this set.
  private static let space = #"\t\n\u000B\f\r \u00A0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000\uFEFF"#
  private static let word = "A-Za-z0-9_"
  private static let lineMark = "(?:#{1,6}|>|[-*+]|[0-9]+[.)])"
  private static let anyInLine = #"[^\n\r\u2028\u2029]"#

  private static let codeSpan = expression("`([^`]*)`")
  private static let leadingMark = expression(#"\A"# + lineMark + "[" + space + "]+")
  private static let leadingMarkOnly = expression(#"\A"# + lineMark + "(?:[" + space + #"]+|\z)"#)
  private static let link = expression(#"!?\[([^\]]*)\]\([^)]*\)"#)
  private static let doubleMarks = expression(#"(\*\*|__)("# + anyInLine + #"+?)\1"#)
  private static let singleMarks = expression(
    #"(\A|[^"# + word + #"*])[*_]([^*_"# + space + #"][^*_]*?)[*_](?=[^"# + word + #"*]|\z)"#)

  private static func expression(_ pattern: String) -> NSRegularExpression? {
    try? NSRegularExpression(pattern: pattern)
  }

  private static func inline(_ line: String) -> String {
    let unlinked = replacing(link, in: line)
    let plain = replacing(doubleMarks, in: unlinked, with: "$2")
    return replacing(singleMarks, in: plain, with: "$1$2")
  }

  /// Code keeps its marks: spans stand aside as numbered placeholders while the rest is cleaned.
  private static func plainLine(_ line: String) -> String {
    var spans: [String] = []
    let clean = String(
      String.UnicodeScalarView(line.unicodeScalars.filter { $0.value != 1 && $0.value != 2 }))
    let parts = clean.unicodeScalars.split(separator: "`", omittingEmptySubsequences: false)
      .map { String($0) }
    var unmarked = parts[0]
    var next = 1
    while next < parts.count {
      if next + 1 < parts.count {
        unmarked += "\u{1}\(spans.count)\u{2}" + parts[next + 1]
        spans.append(parts[next])
      } else {
        unmarked += "`" + parts[next]
      }
      next += 2
    }
    var plain = inline(replacing(leadingMarkOnly, in: trimmed(unmarked), with: ""))
    for (index, span) in spans.enumerated() {
      plain = plain.replacingOccurrences(of: "\u{1}\(index)\u{2}", with: span)
    }
    return trimmed(plain)
  }

  private static func replacing(
    _ expression: NSRegularExpression?, in text: String, with template: String = "$1"
  ) -> String {
    guard let expression else { return text }
    return expression.stringByReplacingMatches(
      in: text, range: NSRange(location: 0, length: text.utf16.count), withTemplate: template)
  }

  // MARK: - JavaScript's text rules

  private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
      true
    default: false
    }
  }

  /// By scalar, because Swift reads a carriage return and its newline as one character.
  private static func lines(_ text: String) -> [String] {
    text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
  }

  private static func trimmed(_ text: String) -> String {
    let scalars = text.unicodeScalars
    guard let first = scalars.firstIndex(where: { !isSpace($0) }),
      let last = scalars.lastIndex(where: { !isSpace($0) })
    else { return "" }
    return String(scalars[first...last])
  }

  private static func collapsed(_ text: String) -> String {
    text.unicodeScalars.split(whereSeparator: isSpace).map { String($0) }.joined(separator: " ")
  }

  private static func starts(_ line: String, with head: String) -> Bool {
    line.unicodeScalars.starts(with: head.unicodeScalars)
  }
}
