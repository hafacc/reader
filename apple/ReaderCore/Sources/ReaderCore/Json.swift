import Foundation

/// A JSON value as kotlinx.serialization reads it on Android: objects keep their keys' order, and
/// numbers keep the text they were written as.
indirect enum JsonValue: Sendable, Equatable {
  /// An object's keys in order, with their values; a repeated key keeps its first place and its
  /// last value.
  case object(keys: [String], values: [String: JsonValue])
  /// An array.
  case array([JsonValue])
  /// A string.
  case string(String)
  /// A number, `true` or `false`, as written.
  case literal(String)
  /// `null`.
  case null

  /// A member of an object; nil for anything else or a missing key.
  subscript(key: String) -> JsonValue? {
    if case .object(_, let values) = self {
      values[key]
    } else {
      nil
    }
  }

  /// The string's text; nil for anything else.
  var stringValue: String? {
    if case .string(let text) = self {
      text
    } else {
      nil
    }
  }

  /// The values of an object, in order of their keys.
  var objectValues: [JsonValue]? {
    if case .object(let keys, let values) = self {
      keys.compactMap { key in values[key] }
    } else {
      nil
    }
  }
}

/// Text that is not JSON.
struct JsonError: Error {}

/// Read JSON text, as strictly as kotlinx.serialization's default reader.
func parseJson(_ text: String) throws -> JsonValue {
  var reader = JsonReader(Array(text.utf8))
  let value = try reader.readValue(depth: 0)
  reader.skipWhitespace()
  guard reader.atEnd else {
    throw JsonError()
  }
  return value
}

private struct JsonReader {
  // Deeper nesting is refused rather than overflowing the stack.
  static let maxDepth = 512

  let bytes: [UInt8]
  var pos = 0

  init(_ bytes: [UInt8]) {
    self.bytes = bytes
  }

  var atEnd: Bool { pos >= bytes.count }

  mutating func skipWhitespace() {
    while pos < bytes.count && [0x20, 0x09, 0x0A, 0x0D].contains(bytes[pos]) {
      pos += 1
    }
  }

  mutating func expect(_ byte: UInt8) throws {
    skipWhitespace()
    guard pos < bytes.count, bytes[pos] == byte else {
      throw JsonError()
    }
    pos += 1
  }

  mutating func readValue(depth: Int) throws -> JsonValue {
    guard depth < JsonReader.maxDepth else {
      throw JsonError()
    }
    skipWhitespace()
    guard pos < bytes.count else {
      throw JsonError()
    }
    switch bytes[pos] {
    case UInt8(ascii: "{"):
      return try readObject(depth: depth)
    case UInt8(ascii: "["):
      return try readArray(depth: depth)
    case UInt8(ascii: "\""):
      return .string(try readString())
    default:
      return try readLiteral()
    }
  }

  mutating func readObject(depth: Int) throws -> JsonValue {
    pos += 1
    var keys: [String] = []
    var values: [String: JsonValue] = [:]
    skipWhitespace()
    if pos < bytes.count && bytes[pos] == UInt8(ascii: "}") {
      pos += 1
      return .object(keys: keys, values: values)
    }
    while true {
      skipWhitespace()
      guard pos < bytes.count, bytes[pos] == UInt8(ascii: "\"") else {
        throw JsonError()
      }
      let key = try readString()
      try expect(UInt8(ascii: ":"))
      let value = try readValue(depth: depth + 1)
      if values[key] == nil {
        keys.append(key)
      }
      values[key] = value
      skipWhitespace()
      guard pos < bytes.count else {
        throw JsonError()
      }
      if bytes[pos] == UInt8(ascii: ",") {
        pos += 1
      } else if bytes[pos] == UInt8(ascii: "}") {
        pos += 1
        return .object(keys: keys, values: values)
      } else {
        throw JsonError()
      }
    }
  }

  mutating func readArray(depth: Int) throws -> JsonValue {
    pos += 1
    var items: [JsonValue] = []
    skipWhitespace()
    if pos < bytes.count && bytes[pos] == UInt8(ascii: "]") {
      pos += 1
      return .array(items)
    }
    while true {
      items.append(try readValue(depth: depth + 1))
      skipWhitespace()
      guard pos < bytes.count else {
        throw JsonError()
      }
      if bytes[pos] == UInt8(ascii: ",") {
        pos += 1
      } else if bytes[pos] == UInt8(ascii: "]") {
        pos += 1
        return .array(items)
      } else {
        throw JsonError()
      }
    }
  }

  mutating func readHex4() throws -> UInt16 {
    guard pos + 4 <= bytes.count,
      let value = UInt16(String(decoding: bytes[pos..<(pos + 4)], as: UTF8.self), radix: 16)
    else {
      throw JsonError()
    }
    pos += 4
    return value
  }

  mutating func readString() throws -> String {
    pos += 1
    var units: [UInt16] = []
    var raw: [UInt8] = []
    func flush() {
      units.append(contentsOf: String(decoding: raw, as: UTF8.self).utf16)
      raw.removeAll()
    }
    while true {
      guard pos < bytes.count else {
        throw JsonError()
      }
      let byte = bytes[pos]
      pos += 1
      if byte == UInt8(ascii: "\"") {
        flush()
        return String(decoding: units, as: UTF16.self)
      } else if byte == UInt8(ascii: "\\") {
        flush()
        guard pos < bytes.count else {
          throw JsonError()
        }
        let escape = bytes[pos]
        pos += 1
        switch escape {
        case UInt8(ascii: "\""): units.append(0x22)
        case UInt8(ascii: "\\"): units.append(0x5C)
        case UInt8(ascii: "/"): units.append(0x2F)
        case UInt8(ascii: "b"): units.append(0x08)
        case UInt8(ascii: "f"): units.append(0x0C)
        case UInt8(ascii: "n"): units.append(0x0A)
        case UInt8(ascii: "r"): units.append(0x0D)
        case UInt8(ascii: "t"): units.append(0x09)
        case UInt8(ascii: "u"): units.append(try readHex4())
        default: throw JsonError()
        }
      } else {
        raw.append(byte)
      }
    }
  }

  mutating func readLiteral() throws -> JsonValue {
    let start = pos
    while pos < bytes.count
      && ![
        UInt8(ascii: ","), UInt8(ascii: "}"), UInt8(ascii: "]"), UInt8(ascii: ":"), 0x20, 0x09,
        0x0A, 0x0D, UInt8(ascii: "\""), UInt8(ascii: "{"), UInt8(ascii: "["),
      ].contains(bytes[pos])
    {
      pos += 1
    }
    let text = String(decoding: bytes[start..<pos], as: UTF8.self)
    if text.isEmpty {
      throw JsonError()
    } else if text == "null" {
      return .null
    } else {
      return .literal(text)
    }
  }
}
