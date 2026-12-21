import CryptoKit
import Foundation

/// Recursive key-sorted canonical JSON + SHA-256 fingerprint matching
/// `structuredAgentSessionPayloadFingerprint` in Orca's shared contract.
public enum CanonicalFingerprint {
  public static func canonicalJSON(_ value: JSONValue) -> String {
    switch value {
    case .null:
      return "null"
    case .bool(let b):
      return b ? "true" : "false"
    case .int(let n):
      return String(n)
    case .double(let d):
      if d.rounded(.towardZero) == d, abs(d) < Double(Int64.max) {
        return String(Int64(d))
      }
      return String(d)
    case .string(let s):
      return encodeJSONString(s)
    case .array(let arr):
      return "[" + arr.map(canonicalJSON).joined(separator: ",") + "]"
    case .object(let dict):
      // Match ECMAScript UTF-16 code-unit lexicographic key ordering.
      let sortedKeys = dict.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
      let pairs = sortedKeys.compactMap { key -> String? in
        guard let element = dict[key] else { return nil }
        return "\(encodeJSONString(key)):\(canonicalJSON(element))"
      }
      return "{\(pairs.joined(separator: ","))}"
    }
  }

  public static func payloadFingerprint(
    method: String,
    sessionId: String,
    fields: [String: JSONValue]
  ) -> String {
    let envelope: JSONValue = .object([
      "method": .string(method),
      "sessionId": .string(sessionId),
      "fields": .object(fields)
    ])
    let canonical = canonicalJSON(envelope)
    let digest = SHA256.hash(data: Data(canonical.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  /// Generates `<13-digit-epoch-ms>-<32-hex-chars>` matching `createStructuredAgentSessionOperationId`.
  public static func makeOperationId(
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) -> String {
    let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    return "\(nowMs)-\(hex)"
  }

  /// JSON string escaping matching ECMAScript `JSON.stringify` (including control chars).
  private static func encodeJSONString(_ string: String) -> String {
    var out = "\""
    out.reserveCapacity(string.count + 2)
    for scalar in string.unicodeScalars {
      switch scalar.value {
      case 0x22: out += "\\\""
      case 0x5c: out += "\\\\"
      case 0x08: out += "\\b"
      case 0x0c: out += "\\f"
      case 0x0a: out += "\\n"
      case 0x0d: out += "\\r"
      case 0x09: out += "\\t"
      case 0x00..<0x20:
        out += String(format: "\\u%04x", scalar.value)
      default:
        out.unicodeScalars.append(scalar)
      }
    }
    out += "\""
    return out
  }
}
