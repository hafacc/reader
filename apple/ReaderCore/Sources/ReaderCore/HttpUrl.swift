import Foundation

private let usernameEncodeSet = Set(" \"':;<=>@[]^`{}|/\\?#".unicodeScalars)
private let pathSegmentEncodeSet = Set(" \"<>^`{}|/\\?#".unicodeScalars)
private let queryEncodeSet = Set(" \"'<>#".unicodeScalars)
private let queryComponentEncodeSet = Set(" !\"#$&'(),/:;<=>?@[]\\^`{|}~".unicodeScalars)
private let invalidHostCharacters = Set(" #%/:?@[\\]".unicodeScalars)

/// An `http` or `https` address, read and written out as OkHttp's `HttpUrl` does on Android, so
/// every client makes the same text (and the same feed ids) of the same address.
///
/// Make one with ``init(_:)``, which gives nil for anything that is not a web address, and resolve
/// links against it with ``resolve(_:)``.
public struct HttpUrl: Sendable, Hashable, CustomStringConvertible {
  /// `http` or `https`.
  public let scheme: String
  /// The user name as written, escapes kept.
  let encodedUsername: String
  /// The password as written, escapes kept.
  let encodedPassword: String
  /// The host in lower case, an international name in its `xn--` form, IPv6 without brackets.
  public let host: String
  /// The port, the scheme's own when none is written.
  public let port: Int
  /// The path's segments as written, escapes kept; at least one.
  let encodedPathSegments: [String]
  /// The query as written, without its `?`; nil when there is none.
  public let encodedQuery: String?
  /// The fragment as written, without its `#`; nil when there is none.
  public let encodedFragment: String?

  /// The address read as OkHttp reads it; nil when it is not an http or https address.
  public init?(_ address: String) {
    if let parsed = HttpUrl.parse(address, base: nil) {
      self = parsed
    } else {
      return nil
    }
  }

  init(
    scheme: String, encodedUsername: String, encodedPassword: String, host: String, port: Int,
    encodedPathSegments: [String], encodedQuery: String?, encodedFragment: String?
  ) {
    self.scheme = scheme
    self.encodedUsername = encodedUsername
    self.encodedPassword = encodedPassword
    self.host = host
    self.port = port
    self.encodedPathSegments = encodedPathSegments
    self.encodedQuery = encodedQuery
    self.encodedFragment = encodedFragment
  }

  /// The port a scheme uses when none is written: 443 for https, 80 for http, else -1.
  public static func defaultPort(_ scheme: String) -> Int {
    switch scheme {
    case "https": 443
    case "http": 80
    default: -1
    }
  }

  /// Whether the scheme is https.
  public var isHttps: Bool { scheme == "https" }

  /// The user name, escapes decoded.
  public var username: String { percentDecode(Array(encodedUsername.unicodeScalars)) }

  /// The password, escapes decoded.
  public var password: String { percentDecode(Array(encodedPassword.unicodeScalars)) }

  /// The path as written, from its first `/`.
  public var encodedPath: String {
    encodedPathSegments.map { segment in "/" + segment }.joined()
  }

  /// The path's segments, escapes decoded.
  public var pathSegments: [String] {
    encodedPathSegments.map { segment in percentDecode(Array(segment.unicodeScalars)) }
  }

  /// The decoded value of the first query parameter called `name`; nil when there is none or it
  /// has no `=`.
  public func queryParameter(_ name: String) -> String? {
    if let encodedQuery {
      for pair in encodedQuery.split(separator: "&", omittingEmptySubsequences: false) {
        let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        let decodedName = percentDecode(Array(String(parts[0]).unicodeScalars), plusIsSpace: true)
        if decodedName == name {
          return parts.count > 1
            ? percentDecode(Array(String(parts[1]).unicodeScalars), plusIsSpace: true) : nil
        }
      }
      return nil
    } else {
      return nil
    }
  }

  /// The address written out as OkHttp writes it.
  public var description: String {
    var written = scheme + "://"
    if !encodedUsername.isEmpty || !encodedPassword.isEmpty {
      written += encodedUsername
      if !encodedPassword.isEmpty {
        written += ":" + encodedPassword
      }
      written += "@"
    }
    written += host.contains(":") ? "[\(host)]" : host
    if port != HttpUrl.defaultPort(scheme) {
      written += ":\(port)"
    }
    written += encodedPath
    if let encodedQuery {
      written += "?" + encodedQuery
    }
    if let encodedFragment {
      written += "#" + encodedFragment
    }
    return written
  }

  /// A link resolved against this address; nil when the result is not an http or https address.
  public func resolve(_ link: String) -> HttpUrl? {
    HttpUrl.parse(link, base: self)
  }

  /// This address at another scheme and port, the rest kept.
  func with(scheme newScheme: String, port newPort: Int) -> HttpUrl {
    HttpUrl(
      scheme: newScheme, encodedUsername: encodedUsername, encodedPassword: encodedPassword,
      host: host, port: newPort, encodedPathSegments: encodedPathSegments,
      encodedQuery: encodedQuery, encodedFragment: encodedFragment)
  }

  /// The scheme, host and port, as a browser's `URL.origin` gives it.
  public func origin() -> String {
    let portPart = port == HttpUrl.defaultPort(scheme) ? "" : ":\(port)"
    return "\(scheme)://\(host)\(portPart)"
  }
}

extension HttpUrl {
  // OkHttp's HttpUrl.Builder.parse, over Unicode scalars rather than UTF-16 code units.
  static func parse(_ input: String, base: HttpUrl?) -> HttpUrl? {
    let characters = Array(input.unicodeScalars)
    var pos = skipLeadingAsciiWhitespace(characters, 0, characters.count)
    let limit = skipTrailingAsciiWhitespace(characters, pos, characters.count)
    let scheme: String
    if schemeDelimiterOffset(characters, pos, limit) != -1 {
      if startsWithIgnoringCase(characters, pos, "https:") {
        scheme = "https"
        pos += "https:".count
      } else if startsWithIgnoringCase(characters, pos, "http:") {
        scheme = "http"
        pos += "http:".count
      } else {
        return nil
      }
    } else if let base {
      scheme = base.scheme
    } else {
      return nil
    }

    var encodedUsername = ""
    var encodedPassword = ""
    var host = ""
    var port = -1
    var segments = [""]
    var query: String?
    var hasUsername = false
    var hasPassword = false
    let slashes = slashCount(characters, pos, limit)
    if let base, slashes < 2, base.scheme == scheme {
      // A relative link: copy the authority, and the query too when no path or query follows.
      encodedUsername = base.encodedUsername
      encodedPassword = base.encodedPassword
      host = base.host
      port = base.port
      segments = base.encodedPathSegments
      if pos == limit || characters[pos] == "#" {
        query = base.encodedQuery
      }
    } else {
      pos += slashes
      while true {
        let delimiter = delimiterOffset(characters, "@/\\?#", pos, limit)
        if delimiter != limit && characters[delimiter] == "@" {
          if !hasPassword {
            let colon = delimiterOffset(characters, ":", pos, delimiter)
            let canonicalUsername = canonicalize(
              characters, pos, colon, usernameEncodeSet, alreadyEncoded: true)
            encodedUsername =
              hasUsername ? encodedUsername + "%40" + canonicalUsername : canonicalUsername
            if colon != delimiter {
              hasPassword = true
              encodedPassword = canonicalize(
                characters, colon + 1, delimiter, usernameEncodeSet, alreadyEncoded: true)
            }
            hasUsername = true
          } else {
            encodedPassword +=
              "%40"
              + canonicalize(characters, pos, delimiter, usernameEncodeSet, alreadyEncoded: true)
          }
          pos = delimiter + 1
        } else {
          let colon = portColonOffset(characters, pos, delimiter)
          if let canonical = canonicalHost(percentDecode(Array(characters[pos..<colon]))) {
            host = canonical
            if colon + 1 < delimiter {
              port = parsePort(characters, colon + 1, delimiter)
              if port == -1 {
                return nil
              }
            } else {
              port = defaultPort(scheme)
            }
            pos = delimiter
            break
          } else {
            return nil
          }
        }
      }
    }

    let pathDelimiter = delimiterOffset(characters, "?#", pos, limit)
    resolvePath(characters, pos, pathDelimiter, &segments)
    pos = pathDelimiter

    if pos < limit && characters[pos] == "?" {
      let queryDelimiter = delimiterOffset(characters, "#", pos, limit)
      query = canonicalize(
        characters, pos + 1, queryDelimiter, queryEncodeSet, alreadyEncoded: true,
        plusIsSpace: true)
      pos = queryDelimiter
    }

    var fragment: String?
    if pos < limit && characters[pos] == "#" {
      fragment = canonicalize(
        characters, pos + 1, limit, [], alreadyEncoded: true, unicodeAllowed: true)
    }
    return HttpUrl(
      scheme: scheme, encodedUsername: encodedUsername, encodedPassword: encodedPassword,
      host: host, port: port, encodedPathSegments: segments, encodedQuery: query,
      encodedFragment: fragment)
  }
}

private func isAsciiWhitespace(_ character: Unicode.Scalar) -> Bool {
  character == "\t" || character == "\n" || character == "\u{0C}" || character == "\r"
    || character == " "
}

private func skipLeadingAsciiWhitespace(_ characters: [Unicode.Scalar], _ pos: Int, _ limit: Int)
  -> Int
{
  var index = pos
  while index < limit && isAsciiWhitespace(characters[index]) {
    index += 1
  }
  return index
}

private func skipTrailingAsciiWhitespace(_ characters: [Unicode.Scalar], _ pos: Int, _ limit: Int)
  -> Int
{
  var index = limit
  while index > pos && isAsciiWhitespace(characters[index - 1]) {
    index -= 1
  }
  return index
}

private func isAsciiLetter(_ character: Unicode.Scalar) -> Bool {
  ("a"..."z").contains(character) || ("A"..."Z").contains(character)
}

private func schemeDelimiterOffset(_ characters: [Unicode.Scalar], _ pos: Int, _ limit: Int)
  -> Int
{
  if limit - pos < 2 || !isAsciiLetter(characters[pos]) {
    return -1
  } else {
    for index in (pos + 1)..<limit {
      let character = characters[index]
      if isAsciiLetter(character) || ("0"..."9").contains(character) || character == "+"
        || character == "-" || character == "."
      {
        continue
      } else if character == ":" {
        return index
      } else {
        return -1
      }
    }
    return -1
  }
}

private func startsWithIgnoringCase(
  _ characters: [Unicode.Scalar], _ pos: Int, _ prefix: String
) -> Bool {
  let wanted = Array(prefix.unicodeScalars)
  if pos + wanted.count <= characters.count {
    return zip(characters[pos..<(pos + wanted.count)], wanted).allSatisfy { character, expected in
      String(character).lowercased() == String(expected)
    }
  } else {
    return false
  }
}

private func slashCount(_ characters: [Unicode.Scalar], _ pos: Int, _ limit: Int) -> Int {
  var count = 0
  var index = pos
  while index < limit && (characters[index] == "/" || characters[index] == "\\") {
    count += 1
    index += 1
  }
  return count
}

private func delimiterOffset(
  _ characters: [Unicode.Scalar], _ delimiters: String, _ pos: Int, _ limit: Int
) -> Int {
  let set = Set(delimiters.unicodeScalars)
  var index = pos
  while index < limit {
    if set.contains(characters[index]) {
      return index
    }
    index += 1
  }
  return limit
}

private func portColonOffset(_ characters: [Unicode.Scalar], _ pos: Int, _ limit: Int) -> Int {
  var index = pos
  while index < limit {
    if characters[index] == "[" {
      index += 1
      while index < limit && characters[index] != "]" {
        index += 1
      }
    } else if characters[index] == ":" {
      return index
    }
    index += 1
  }
  return limit
}

private func parsePort(_ characters: [Unicode.Scalar], _ pos: Int, _ limit: Int) -> Int {
  let text = canonicalize(characters, pos, limit, [])
  if let port = Int(text), (1...65535).contains(port) {
    return port
  } else {
    return -1
  }
}

private func resolvePath(
  _ characters: [Unicode.Scalar], _ start: Int, _ limit: Int, _ segments: inout [String]
) {
  var pos = start
  if pos == limit {
    return
  }
  if characters[pos] == "/" || characters[pos] == "\\" {
    segments = [""]
    pos += 1
  } else {
    segments[segments.count - 1] = ""
  }
  var index = pos
  while index < limit {
    let segmentEnd = delimiterOffset(characters, "/\\", index, limit)
    let hasTrailingSlash = segmentEnd < limit
    pushSegment(characters, index, segmentEnd, hasTrailingSlash, &segments)
    index = segmentEnd
    if hasTrailingSlash {
      index += 1
    }
  }
}

private func pushSegment(
  _ characters: [Unicode.Scalar], _ pos: Int, _ limit: Int, _ addTrailingSlash: Bool,
  _ segments: inout [String]
) {
  let segment = canonicalize(characters, pos, limit, pathSegmentEncodeSet, alreadyEncoded: true)
  let lower = segment.lowercased()
  if segment == "." || lower == "%2e" {
    return
  } else if segment == ".." || lower == "%2e." || lower == ".%2e" || lower == "%2e%2e" {
    let removed = segments.removeLast()
    // The path must still end with a "/", by an empty last segment.
    if removed.isEmpty && !segments.isEmpty {
      segments[segments.count - 1] = ""
    } else {
      segments.append("")
    }
    return
  } else {
    if segments[segments.count - 1].isEmpty {
      segments[segments.count - 1] = segment
    } else {
      segments.append(segment)
    }
    if addTrailingSlash {
      segments.append("")
    }
  }
}

/// Text with the characters an address may not hold percent-encoded, as OkHttp's
/// `canonicalize` does.
func canonicalize(
  _ characters: [Unicode.Scalar], _ pos: Int, _ limit: Int, _ encodeSet: Set<Unicode.Scalar>,
  alreadyEncoded: Bool = false, plusIsSpace: Bool = false, unicodeAllowed: Bool = false
) -> String {
  var result = String.UnicodeScalarView()
  for index in pos..<max(pos, limit) {
    let character = characters[index]
    let value = character.value
    if alreadyEncoded && (value == 0x09 || value == 0x0A || value == 0x0C || value == 0x0D) {
      continue
    } else if character == "+" && plusIsSpace {
      result.append(contentsOf: (alreadyEncoded ? "+" : "%2B").unicodeScalars)
    } else if value < 0x20 || value == 0x7F || (value >= 0x80 && !unicodeAllowed)
      || encodeSet.contains(character) || (character == "%" && !alreadyEncoded)
    {
      for byte in String(character).utf8 {
        result.append(contentsOf: String(format: "%%%02X", byte).unicodeScalars)
      }
    } else {
      result.append(character)
    }
  }
  return String(result)
}

/// A query parameter's name or value escaped as OkHttp's `addQueryParameter` escapes it.
func encodeQueryComponent(_ text: String) -> String {
  let characters = Array(text.unicodeScalars)
  return canonicalize(
    characters, 0, characters.count, queryComponentEncodeSet, plusIsSpace: true)
}

private func hexValue(_ character: Unicode.Scalar) -> Int? {
  switch character {
  case "0"..."9": Int(character.value) - 0x30
  case "a"..."f": Int(character.value) - 0x61 + 10
  case "A"..."F": Int(character.value) - 0x41 + 10
  default: nil
  }
}

/// Text with `%XX` escapes decoded as UTF-8, as OkHttp's `percentDecode` does.
func percentDecode(_ characters: [Unicode.Scalar], plusIsSpace: Bool = false) -> String {
  var bytes: [UInt8] = []
  var index = 0
  while index < characters.count {
    let character = characters[index]
    if character == "%" && index + 2 < characters.count,
      let high = hexValue(characters[index + 1]), let low = hexValue(characters[index + 2])
    {
      bytes.append(UInt8(high << 4 + low))
      index += 3
    } else if character == "+" && plusIsSpace {
      bytes.append(0x20)
      index += 1
    } else {
      bytes.append(contentsOf: String(character).utf8)
      index += 1
    }
  }
  return String(decoding: bytes, as: UTF8.self)
}

/// A host in the form OkHttp keeps it; nil when it is not a usable host.
private func canonicalHost(_ host: String) -> String? {
  if host.contains(":") {
    let characters = Array(host.unicodeScalars)
    let bracketed = host.hasPrefix("[") && host.hasSuffix("]")
    let address =
      bracketed
      ? decodeIpv6(characters, 1, characters.count - 1)
      : decodeIpv6(characters, 0, characters.count)
    return address.map(inet6AddressToAscii)
  } else {
    if let result = idnToAscii(host), !result.isEmpty {
      let invalidCharacter = result.unicodeScalars.contains { character in
        character.value <= 0x1F || character.value >= 0x7F
          || invalidHostCharacters.contains(character)
      }
      return invalidCharacter || hasInvalidLabelLengths(result) ? nil : result
    } else {
      return nil
    }
  }
}

private func hasInvalidLabelLengths(_ host: String) -> Bool {
  let units = Array(host.utf16)
  if !(1...253).contains(units.count) {
    return true
  } else {
    var labelStart = 0
    while true {
      let dot = units[labelStart...].firstIndex(of: 0x2E)
      let labelLength = (dot ?? units.count) - labelStart
      if !(1...63).contains(labelLength) {
        return true
      }
      if let dot, dot != units.count - 1 {
        labelStart = dot + 1
      } else {
        return false
      }
    }
  }
}

private func decodeIpv6(_ input: [Unicode.Scalar], _ pos: Int, _ limit: Int) -> [UInt8]? {
  var address = [UInt8](repeating: 0, count: 16)
  var written = 0
  var compress = -1
  var groupOffset = -1
  var index = pos
  while index < limit {
    if written == address.count {
      return nil
    }
    if index + 2 <= limit && input[index] == ":" && input[index + 1] == ":" {
      if compress != -1 {
        return nil
      }
      index += 2
      written += 2
      compress = written
      if index == limit {
        break
      }
    } else if written != 0 {
      if input[index] == ":" {
        index += 1
      } else if input[index] == "." {
        if !decodeIpv4Suffix(input, groupOffset, limit, &address, written - 2) {
          return nil
        }
        written += 2
        break
      } else {
        return nil
      }
    }
    var value = 0
    groupOffset = index
    while index < limit, let digit = hexValue(input[index]) {
      value = (value << 4) + digit
      index += 1
    }
    let groupLength = index - groupOffset
    if groupLength == 0 || groupLength > 4 || written + 2 > address.count {
      return nil
    }
    address[written] = UInt8((value >> 8) & 0xFF)
    address[written + 1] = UInt8(value & 0xFF)
    written += 2
  }
  if written != address.count {
    if compress == -1 {
      return nil
    }
    let moved = Array(address[compress..<written])
    let target = address.count - moved.count
    for offset in compress..<address.count {
      address[offset] = 0
    }
    for (offset, byte) in moved.enumerated() {
      address[target + offset] = byte
    }
  }
  return address
}

private func decodeIpv4Suffix(
  _ input: [Unicode.Scalar], _ pos: Int, _ limit: Int, _ address: inout [UInt8], _ offset: Int
) -> Bool {
  var written = offset
  var index = pos
  while index < limit {
    if written == address.count {
      return false
    }
    if written != offset {
      if input[index] != "." {
        return false
      }
      index += 1
    }
    var value = 0
    let groupOffset = index
    while index < limit, ("0"..."9").contains(input[index]) {
      if value == 0 && groupOffset != index {
        return false
      }
      value = value * 10 + Int(input[index].value) - 0x30
      if value > 255 {
        return false
      }
      index += 1
    }
    if index == groupOffset {
      return false
    }
    address[written] = UInt8(value)
    written += 1
  }
  return written == offset + 4
}

private func inet6AddressToAscii(_ address: [UInt8]) -> String {
  // An IPv4 address mapped into IPv6 is written as IPv4, as Java's InetAddress gives it.
  if address[0..<10].allSatisfy({ byte in byte == 0 }) && address[10] == 0xFF
    && address[11] == 0xFF
  {
    return address[12...].map { byte in String(byte) }.joined(separator: ".")
  }
  // The longest run of zero groups, longer than one group, becomes "::"; the first on a tie.
  var longestRunOffset = -1
  var longestRunLength = 0
  var index = 0
  while index < address.count {
    let runOffset = index
    while index < 16 && address[index] == 0 && address[index + 1] == 0 {
      index += 2
    }
    let runLength = index - runOffset
    if runLength > longestRunLength && runLength >= 4 {
      longestRunOffset = runOffset
      longestRunLength = runLength
    }
    index += 2
  }
  var result = ""
  index = 0
  while index < address.count {
    if index == longestRunOffset {
      result += ":"
      index += longestRunLength
      if index == 16 {
        result += ":"
      }
    } else {
      if index > 0 {
        result += ":"
      }
      let group = Int(address[index]) << 8 | Int(address[index + 1])
      result += String(group, radix: 16)
      index += 2
    }
  }
  return result
}

/// A host name in its ASCII form: mapped and normalized as IDNA maps it, each label holding other
/// characters written in Punycode; nil when it holds a character no host may.
private func idnToAscii(_ host: String) -> String? {
  var mapped = String.UnicodeScalarView()
  for scalar in host.unicodeScalars {
    if scalar.isASCII {
      mapped.append(contentsOf: String(scalar).lowercased().unicodeScalars)
    } else if scalar == "\u{3002}" || scalar == "\u{FF0E}" || scalar == "\u{FF61}" {
      mapped.append(".")
    } else {
      switch scalar.properties.generalCategory {
      case .privateUse, .surrogate, .unassigned, .control, .spaceSeparator, .lineSeparator,
        .paragraphSeparator:
        return nil
      case .format:
        continue
      default:
        mapped.append(scalar)
      }
    }
  }
  let normalized = String(mapped).precomposedStringWithCompatibilityMapping.lowercased()
    .precomposedStringWithCanonicalMapping
  var labels: [String] = []
  for label in normalized.split(separator: ".", omittingEmptySubsequences: false) {
    if label.hasPrefix("xn--") {
      if let decoded = punycodeDecode(String(label.dropFirst(4))),
        decoded == decoded.precomposedStringWithCanonicalMapping
      {
        labels.append(punycodeLabel(decoded))
      } else {
        return nil
      }
    } else {
      labels.append(punycodeLabel(String(label)))
    }
  }
  return labels.joined(separator: ".")
}

private let punycodeBase = 36
private let punycodeTMin = 1
private let punycodeTMax = 26
private let punycodeSkew = 38
private let punycodeDamp = 700
private let punycodeInitialBias = 72
private let punycodeInitialN = 128

/// A label as it goes in a host: as it is when all ASCII, else `xn--` and its Punycode.
private func punycodeLabel(_ label: String) -> String {
  label.unicodeScalars.allSatisfy(\.isASCII) ? label : "xn--" + punycodeEncode(label)
}

private func punycodeThreshold(_ position: Int, _ bias: Int) -> Int {
  position <= bias
    ? punycodeTMin : position >= bias + punycodeTMax ? punycodeTMax : position - bias
}

private func punycodeAdapt(_ delta: Int, _ count: Int, _ first: Bool) -> Int {
  var scaled = first ? delta / punycodeDamp : delta / 2
  scaled += scaled / count
  var position = 0
  while scaled > ((punycodeBase - punycodeTMin) * punycodeTMax) / 2 {
    scaled /= punycodeBase - punycodeTMin
    position += punycodeBase
  }
  return position + (punycodeBase - punycodeTMin + 1) * scaled / (scaled + punycodeSkew)
}

private func punycodeDigit(_ value: Int) -> Unicode.Scalar {
  Unicode.Scalar(UInt8(value < 26 ? 0x61 + value : 0x30 + value - 26))
}

private func punycodeEncode(_ label: String) -> String {
  let input = label.unicodeScalars.map { scalar in Int(scalar.value) }
  var output = String.UnicodeScalarView(label.unicodeScalars.filter(\.isASCII))
  let basicCount = output.count
  var handled = basicCount
  if basicCount > 0 {
    output.append("-")
  }
  var next = punycodeInitialN
  var delta = 0
  var bias = punycodeInitialBias
  while handled < input.count {
    let smallest = input.filter { value in value >= next }.min() ?? next
    delta += (smallest - next) * (handled + 1)
    next = smallest
    for value in input {
      if value < next {
        delta += 1
      }
      if value == next {
        var remainder = delta
        var position = punycodeBase
        while true {
          let threshold = punycodeThreshold(position, bias)
          if remainder < threshold {
            break
          }
          output.append(
            punycodeDigit(threshold + (remainder - threshold) % (punycodeBase - threshold)))
          remainder = (remainder - threshold) / (punycodeBase - threshold)
          position += punycodeBase
        }
        output.append(punycodeDigit(remainder))
        bias = punycodeAdapt(delta, handled + 1, handled == basicCount)
        delta = 0
        handled += 1
      }
    }
    delta += 1
    next += 1
  }
  return String(output)
}

private func punycodeDecode(_ encoded: String) -> String? {
  let input = Array(encoded.unicodeScalars)
  let dash = input.lastIndex(of: "-")
  var output: [Unicode.Scalar] = []
  if let dash {
    for scalar in input[..<dash] {
      if scalar.isASCII {
        output.append(scalar)
      } else {
        return nil
      }
    }
  }
  var next = punycodeInitialN
  var index = 0
  var bias = punycodeInitialBias
  var pos = dash.map { found in found + 1 } ?? 0
  while pos < input.count {
    let oldIndex = index
    var weight = 1
    var position = punycodeBase
    while true {
      if pos < input.count {
        let character = input[pos]
        pos += 1
        let digit: Int
        switch character {
        case "a"..."z": digit = Int(character.value) - 0x61
        case "A"..."Z": digit = Int(character.value) - 0x41
        case "0"..."9": digit = Int(character.value) - 0x30 + 26
        default: return nil
        }
        let (product, overflow) = digit.multipliedReportingOverflow(by: weight)
        if !overflow, index <= Int(Int32.max) - product {
          index += product
          let threshold = punycodeThreshold(position, bias)
          if digit < threshold {
            break
          }
          weight *= punycodeBase - threshold
          if weight <= Int(Int32.max) {
            position += punycodeBase
          } else {
            return nil
          }
        } else {
          return nil
        }
      } else {
        return nil
      }
    }
    bias = punycodeAdapt(index - oldIndex, output.count + 1, oldIndex == 0)
    next += index / (output.count + 1)
    index %= output.count + 1
    if next <= 0x10FFFF, let scalar = Unicode.Scalar(UInt32(next)) {
      output.insert(scalar, at: index)
      index += 1
    } else {
      return nil
    }
  }
  return String(String.UnicodeScalarView(output))
}
