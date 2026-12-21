import Foundation

/// Strict RFC 8259 UTF-8 byte scanner producing `JSONValue` directly without `JSONDecoder`
/// exception cascades or intermediate `Any` boxing.
enum JSONValueParser {
  private static let maxDepth = 256

  static func parse(_ data: Data) throws -> JSONValue {
    try data.withUnsafeBytes { rawBuffer in
      let bytes = rawBuffer.bindMemory(to: UInt8.self)
      var scanner = Scanner(bytes: bytes)
      scanner.skipWhitespace()
      guard scanner.index < scanner.count else {
        throw error("Empty JSON input")
      }
      let value = try scanner.parseValue(depth: 0)
      scanner.skipWhitespace()
      guard scanner.index == scanner.count else {
        throw error("Unexpected trailing bytes in JSON input")
      }
      return value
    }
  }

  private static func error(_ description: String) -> DecodingError {
    DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: description))
  }

  private struct Scanner {
    let bytes: UnsafeBufferPointer<UInt8>
    let count: Int
    var index: Int = 0

    init(bytes: UnsafeBufferPointer<UInt8>) {
      self.bytes = bytes
      self.count = bytes.count
    }

    @inline(__always)
    mutating func skipWhitespace() {
      while index < count {
        switch bytes[index] {
        case 0x20, 0x09, 0x0A, 0x0D:
          index &+= 1
        default:
          return
        }
      }
    }

    mutating func parseValue(depth: Int) throws -> JSONValue {
      guard depth <= JSONValueParser.maxDepth else {
        throw JSONValueParser.error("JSON nesting depth exceeded \(JSONValueParser.maxDepth)")
      }
      guard index < count else {
        throw JSONValueParser.error("Unexpected end of JSON input")
      }
      switch bytes[index] {
      case 0x7B:  // '{'
        return try parseObject(depth: depth &+ 1)
      case 0x5B:  // '['
        return try parseArray(depth: depth &+ 1)
      case 0x22:  // '"'
        return .string(try parseString())
      case 0x74:  // 't'
        return try parseTrue()
      case 0x66:  // 'f'
        return try parseFalse()
      case 0x6E:  // 'n'
        return try parseNull()
      case 0x2D, 0x30...0x39:  // '-' or '0'...'9'
        return try parseNumber()
      default:
        throw JSONValueParser.error("Unexpected byte in JSON value")
      }
    }

    mutating func parseObject(depth: Int) throws -> JSONValue {
      index &+= 1  // consume '{'
      skipWhitespace()
      if index < count, bytes[index] == 0x7D {  // '}'
        index &+= 1
        return .object([:])
      }
      var result: [String: JSONValue] = [:]
      result.reserveCapacity(8)
      while true {
        skipWhitespace()
        guard index < count, bytes[index] == 0x22 else {
          throw JSONValueParser.error("Expected string key in JSON object")
        }
        let key = try parseString()
        skipWhitespace()
        guard index < count, bytes[index] == 0x3A else {  // ':'
          throw JSONValueParser.error("Expected ':' after JSON object key")
        }
        index &+= 1
        skipWhitespace()
        let value = try parseValue(depth: depth)
        result[key] = value
        skipWhitespace()
        guard index < count else {
          throw JSONValueParser.error("Unterminated JSON object")
        }
        let delimiter = bytes[index]
        if delimiter == 0x2C {  // ','
          index &+= 1
          continue
        }
        if delimiter == 0x7D {  // '}'
          index &+= 1
          return .object(result)
        }
        throw JSONValueParser.error("Expected ',' or '}' in JSON object")
      }
    }

    mutating func parseArray(depth: Int) throws -> JSONValue {
      index &+= 1  // consume '['
      skipWhitespace()
      if index < count, bytes[index] == 0x5D {  // ']'
        index &+= 1
        return .array([])
      }
      var result: [JSONValue] = []
      result.reserveCapacity(8)
      while true {
        skipWhitespace()
        result.append(try parseValue(depth: depth))
        skipWhitespace()
        guard index < count else {
          throw JSONValueParser.error("Unterminated JSON array")
        }
        let delimiter = bytes[index]
        if delimiter == 0x2C {  // ','
          index &+= 1
          continue
        }
        if delimiter == 0x5D {  // ']'
          index &+= 1
          return .array(result)
        }
        throw JSONValueParser.error("Expected ',' or ']' in JSON array")
      }
    }

    mutating func parseString() throws -> String {
      index &+= 1  // consume opening '"'
      let start = index
      var hasEscape = false
      var isPureASCII = true
      while index < count {
        let byte = bytes[index]
        if byte == 0x22 {  // '"'
          let end = index
          index &+= 1
          if !hasEscape {
            if start == end { return "" }
            let slice = UnsafeBufferPointer(rebasing: bytes[start..<end])
            if isPureASCII {
              return String(decoding: slice, as: UTF8.self)
            }
            guard let decoded = String(bytes: slice, encoding: .utf8) else {
              throw JSONValueParser.error("Invalid UTF-8 in JSON string")
            }
            return decoded
          }
          return try decodeEscapedString(from: start, to: end)
        }
        if byte == 0x5C {  // '\\'
          hasEscape = true
          index &+= 2
          continue
        }
        if byte < 0x20 {
          throw JSONValueParser.error("Unescaped control character in JSON string")
        }
        if byte >= 0x80 {
          isPureASCII = false
        }
        index &+= 1
      }
      throw JSONValueParser.error("Unterminated JSON string")
    }

    private func decodeEscapedString(from start: Int, to end: Int) throws -> String {
      var output: [UInt8] = []
      output.reserveCapacity(end - start)
      var cursor = start
      while cursor < end {
        let byte = bytes[cursor]
        if byte != 0x5C {
          if byte < 0x20 {
            throw JSONValueParser.error("Unescaped control character in JSON string")
          }
          output.append(byte)
          cursor &+= 1
          continue
        }
        cursor &+= 1
        guard cursor < end else {
          throw JSONValueParser.error("Truncated escape sequence in JSON string")
        }
        switch bytes[cursor] {
        case 0x22: output.append(0x22)  // \"
        case 0x5C: output.append(0x5C)  // \\
        case 0x2F: output.append(0x2F)  // \/
        case 0x62: output.append(0x08)  // \b
        case 0x66: output.append(0x0C)  // \f
        case 0x6E: output.append(0x0A)  // \n
        case 0x72: output.append(0x0D)  // \r
        case 0x74: output.append(0x09)  // \t
        case 0x75:  // \uXXXX
          cursor &+= 1
          let unit = try parseHex4(at: &cursor, limit: end)
          let scalarValue: UInt32
          if (0xD800...0xDBFF).contains(unit) {
            guard cursor &+ 6 <= end, bytes[cursor] == 0x5C, bytes[cursor &+ 1] == 0x75 else {
              throw JSONValueParser.error("Unpaired high surrogate in JSON string")
            }
            cursor &+= 2
            let low = try parseHex4(at: &cursor, limit: end)
            guard (0xDC00...0xDFFF).contains(low) else {
              throw JSONValueParser.error("Invalid low surrogate in JSON string")
            }
            scalarValue = 0x10000 &+ ((UInt32(unit) &- 0xD800) << 10) &+ (UInt32(low) &- 0xDC00)
          } else if (0xDC00...0xDFFF).contains(unit) {
            throw JSONValueParser.error("Unpaired low surrogate in JSON string")
          } else {
            scalarValue = UInt32(unit)
          }
          guard let scalar = UnicodeScalar(scalarValue) else {
            throw JSONValueParser.error("Invalid Unicode scalar in JSON escape")
          }
          for utf8Byte in scalar.utf8 {
            output.append(utf8Byte)
          }
          continue
        default:
          throw JSONValueParser.error("Invalid escape sequence in JSON string")
        }
        cursor &+= 1
      }
      guard let decoded = String(bytes: output, encoding: .utf8) else {
        throw JSONValueParser.error("Invalid UTF-8 in JSON string")
      }
      return decoded
    }

    @inline(__always)
    private func parseHex4(at cursor: inout Int, limit: Int) throws -> UInt16 {
      guard cursor &+ 4 <= limit else {
        throw JSONValueParser.error("Truncated \\uXXXX escape")
      }
      var value: UInt16 = 0
      for _ in 0..<4 {
        let byte = bytes[cursor]
        cursor &+= 1
        let digit: UInt16
        if byte >= 0x30 && byte <= 0x39 {
          digit = UInt16(byte &- 0x30)
        } else if byte >= 0x41 && byte <= 0x46 {
          digit = UInt16(byte &- 0x41 &+ 10)
        } else if byte >= 0x61 && byte <= 0x66 {
          digit = UInt16(byte &- 0x61 &+ 10)
        } else {
          throw JSONValueParser.error("Invalid hex digit in \\uXXXX escape")
        }
        value = (value << 4) | digit
      }
      return value
    }

    @inline(__always)
    mutating func parseTrue() throws -> JSONValue {
      guard index &+ 4 <= count,
        bytes[index] == 0x74, bytes[index &+ 1] == 0x72,
        bytes[index &+ 2] == 0x75, bytes[index &+ 3] == 0x65
      else {
        throw JSONValueParser.error("Invalid literal in JSON input")
      }
      index &+= 4
      return .bool(true)
    }

    @inline(__always)
    mutating func parseFalse() throws -> JSONValue {
      guard index &+ 5 <= count,
        bytes[index] == 0x66, bytes[index &+ 1] == 0x61,
        bytes[index &+ 2] == 0x6C, bytes[index &+ 3] == 0x73,
        bytes[index &+ 4] == 0x65
      else {
        throw JSONValueParser.error("Invalid literal in JSON input")
      }
      index &+= 5
      return .bool(false)
    }

    @inline(__always)
    mutating func parseNull() throws -> JSONValue {
      guard index &+ 4 <= count,
        bytes[index] == 0x6E, bytes[index &+ 1] == 0x75,
        bytes[index &+ 2] == 0x6C, bytes[index &+ 3] == 0x6C
      else {
        throw JSONValueParser.error("Invalid literal in JSON input")
      }
      index &+= 4
      return .null
    }

    mutating func parseNumber() throws -> JSONValue {
      let start = index
      var negative = false
      if bytes[index] == 0x2D {  // '-'
        negative = true
        index &+= 1
        guard index < count else {
          throw JSONValueParser.error("Unexpected end after '-' in JSON number")
        }
      }

      var magnitude: UInt64 = 0
      var intOverflow = false
      let firstDigit = bytes[index]
      if firstDigit == 0x30 {  // '0'
        index &+= 1
        if index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 {
          throw JSONValueParser.error("Leading zeros are not allowed in JSON numbers")
        }
      } else if firstDigit >= 0x31 && firstDigit <= 0x39 {  // '1'...'9'
        while index < count {
          let digit = bytes[index]
          guard digit >= 0x30 && digit <= 0x39 else { break }
          if !intOverflow {
            let (mul, overflow1) = magnitude.multipliedReportingOverflow(by: 10)
            let (sum, overflow2) = mul.addingReportingOverflow(UInt64(digit &- 0x30))
            if overflow1 || overflow2 {
              intOverflow = true
            } else {
              magnitude = sum
            }
          }
          index &+= 1
        }
      } else {
        throw JSONValueParser.error("Invalid JSON number")
      }

      var isFloat = false
      if index < count, bytes[index] == 0x2E {  // '.'
        isFloat = true
        index &+= 1
        let fracStart = index
        while index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 {
          index &+= 1
        }
        guard index > fracStart else {
          throw JSONValueParser.error("Expected digits after decimal point in JSON number")
        }
      }

      if index < count, bytes[index] == 0x65 || bytes[index] == 0x45 {  // 'e' or 'E'
        isFloat = true
        index &+= 1
        if index < count, bytes[index] == 0x2B || bytes[index] == 0x2D {
          index &+= 1
        }
        let expStart = index
        while index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 {
          index &+= 1
        }
        guard index > expStart else {
          throw JSONValueParser.error("Expected digits in JSON number exponent")
        }
      }

      if !isFloat && !intOverflow {
        if negative {
          if magnitude == 0 { return .int(0) }
          if magnitude <= UInt64(Int64.max) {
            return .int(-Int64(magnitude))
          }
          if magnitude == UInt64(Int64.max) &+ 1 {
            return .int(Int64.min)
          }
        } else if magnitude <= UInt64(Int64.max) {
          return .int(Int64(magnitude))
        }
      }

      let slice = UnsafeBufferPointer(rebasing: bytes[start..<index])
      let text = String(decoding: slice, as: UTF8.self)
      guard let doubleValue = Double(text), doubleValue.isFinite else {
        throw JSONValueParser.error("Out-of-range JSON number")
      }
      return .double(doubleValue)
    }
  }
}
