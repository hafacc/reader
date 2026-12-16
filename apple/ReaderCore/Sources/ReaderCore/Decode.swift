import Foundation

private let charsetPattern = Pattern(
  "charset[ \\t\\n\\u000B\\f\\r]*=[ \\t\\n\\u000B\\f\\r]*[\"']?([A-Za-z0-9_.:-]+)", ignoreCase: true
)
private let xmlEncodingPattern = Pattern(
  "^[ \\t\\n\\u000B\\f\\r]*<\\?xml\\b[^>]*\\bencoding[ \\t\\n\\u000B\\f\\r]*=[ \\t\\n\\u000B\\f\\r]*"
    + "[\"']([A-Za-z0-9_.:-]+)[\"']")

// Bytes enough to hold any XML declaration.
private let declarationBytes = 256

private func byteOrderMarkLabel(_ bytes: [UInt8]) -> String {
  if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
    "UTF-8"
  } else if bytes.starts(with: [0xFE, 0xFF]) {
    "UTF-16BE"
  } else if bytes.starts(with: [0xFF, 0xFE]) {
    "UTF-16LE"
  } else {
    ""
  }
}

// Labels browsers read as windows-1252, which agrees with them on every byte they share.
private let windows1252Labels: Set<String> = [
  "iso-8859-1", "iso8859-1", "latin1", "l1", "us-ascii", "ascii", "iso_8859-1", "cp819",
]

// What windows-1252 makes of bytes 0x80 to 0x9F; the bytes it leaves undefined read as their own
// code points, as Java's decoder gives them.
private let windows1252High: [UInt32] = [
  0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039,
  0x0152, 0x8D, 0x017D, 0x8F, 0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
  0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178,
]

/// The text of bytes in a character set.
private enum Charset {
  case windows1252
  case foundation(String.Encoding)

  /// The set a label names; nil when it is unknown.
  init?(label: String) {
    let lower = label.lowercased()
    if windows1252Labels.contains(lower) || lower == "windows-1252" || lower == "cp1252" {
      self = .windows1252
    } else {
      let converted = CFStringConvertIANACharSetNameToEncoding(lower as CFString)
      if converted == kCFStringEncodingInvalidId {
        return nil
      } else {
        self = .foundation(
          String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(converted)))
      }
    }
  }

  func decode(_ bytes: [UInt8]) -> String {
    switch self {
    case .windows1252:
      var scalars = String.UnicodeScalarView()
      for byte in bytes {
        let value = (0x80...0x9F).contains(byte) ? windows1252High[Int(byte) - 0x80] : UInt32(byte)
        scalars.append(Unicode.Scalar(value) ?? "\u{FFFD}")
      }
      return String(scalars)
    case .foundation(let encoding):
      if encoding == .utf8 {
        return String(decoding: bytes, as: UTF8.self)
      } else {
        return String(data: Data(bytes), encoding: encoding)
          ?? String(decoding: bytes, as: UTF8.self)
      }
    }
  }
}

/// Text of a response body in the character set it names: a byte order mark first, then the
/// `Content-Type` charset, then an XML declaration's encoding, else UTF-8. An unknown name falls
/// through to the next; a leading byte order mark is dropped.
public func decodeBody(_ bytes: [UInt8], contentType: String) -> String {
  let declaration = Charset.windows1252.decode(Array(bytes.prefix(declarationBytes)))
  let labels = [
    byteOrderMarkLabel(bytes),
    charsetPattern.firstMatch(in: contentType)?.group(1) ?? "",
    xmlEncodingPattern.firstMatch(in: declaration)?.group(1) ?? "",
  ]
  let charset =
    labels.filter { label in !label.isEmpty }.lazy.compactMap { label in Charset(label: label) }
    .first ?? .foundation(.utf8)
  let text = charset.decode(bytes)
  return text.unicodeScalars.first == "\u{FEFF}" ? String(text.unicodeScalars.dropFirst()) : text
}
