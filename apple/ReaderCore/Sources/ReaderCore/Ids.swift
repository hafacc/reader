import CryptoKit
import Foundation

/// Hex SHA-256 of a string's UTF-8 bytes.
public func sha256Hex(_ source: String) -> String {
  SHA256.hash(data: Data(source.utf8))
    .map { byte in String(format: "%02x", byte) }
    .joined()
}

// What JavaScript's trim() and \s count as white space, byte-order mark included, so text reads as
// on the web.
private let jsSpaceCharacters: Set<Unicode.Scalar> = {
  var scalars: Set<Unicode.Scalar> = [
    "\t", "\n", "\u{0B}", "\u{0C}", "\r", " ", "\u{A0}", "\u{1680}", "\u{2028}", "\u{2029}",
    "\u{202F}", "\u{205F}", "\u{3000}", "\u{FEFF}",
  ]
  for value in UInt32(0x2000)...0x200A {
    if let scalar = Unicode.Scalar(value) {
      scalars.insert(scalar)
    }
  }
  return scalars
}()

/// Whether a character is white space as JavaScript's `\s` matches it.
func isJsSpace(_ scalar: Unicode.Scalar) -> Bool {
  jsSpaceCharacters.contains(scalar)
}

/// Text with each run of white space, as JavaScript's `\s+` matches it, replaced by one space.
func collapseJsSpace(_ text: String) -> String {
  var result = String.UnicodeScalarView()
  var inSpace = false
  for scalar in text.unicodeScalars {
    if isJsSpace(scalar) {
      if !inSpace {
        result.append(" ")
      }
      inSpace = true
    } else {
      result.append(scalar)
      inSpace = false
    }
  }
  return String(result)
}

/// Text with white space taken off both ends as JavaScript's `trim()` does.
public func jsTrim(_ text: String) -> String {
  let scalars = text.unicodeScalars
  if let first = scalars.firstIndex(where: { scalar in !isJsSpace(scalar) }),
    let last = scalars.lastIndex(where: { scalar in !isJsSpace(scalar) })
  {
    return String(scalars[first...last])
  } else {
    return ""
  }
}

/// Identifier of a feed, from its address.
public func feedId(_ feedUrl: String) -> String {
  sha256Hex(jsTrim(feedUrl))
}

/// Identifier of an entry, the same on every device.
public func entryId(_ feed: String, guid: String) -> String {
  sha256Hex("\(feed)\n\(guid)")
}
