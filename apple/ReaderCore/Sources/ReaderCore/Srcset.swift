import Foundation

private let widthDescriptor = Pattern("^([0-9]+)w$", ignoreCase: true)
private let densityDescriptor = Pattern("^([0-9]+(?:\\.[0-9]+)?|\\.[0-9]+)x$", ignoreCase: true)
private let whitespace = Pattern("[ \\t\\n\\u000B\\f\\r]+")

/// One picture a `srcset` offers: its address and its width or density descriptor.
public struct SrcsetCandidate: Sendable, Hashable {
  /// Picture address, which may hold commas (as `data:` addresses do).
  public var address: String
  /// Width (`640w`) or density (`2x`); empty when none is given.
  public var descriptor: String

  /// A candidate.
  public init(address: String, descriptor: String) {
    self.address = address
    self.descriptor = descriptor
  }
}

/// The candidates of a `srcset`, read as browsers do: an address is a run of non-space characters
/// (a trailing comma ends it), then an optional descriptor up to the next comma.
public func srcsetCandidates(_ srcset: String) -> [SrcsetCandidate] {
  let characters = Array(srcset.unicodeScalars)
  func text(_ range: Range<Int>) -> String {
    String(String.UnicodeScalarView(characters[range]))
  }
  var found: [SrcsetCandidate] = []
  var index = 0
  while index < characters.count {
    while index < characters.count
      && (characters[index].properties.isWhitespace || characters[index] == ",")
    {
      index += 1
    }
    let start = index
    while index < characters.count && !characters[index].properties.isWhitespace {
      index += 1
    }
    var address = text(start..<index)
    var descriptor = ""
    if address.hasSuffix(",") {
      while address.hasSuffix(",") {
        address.removeLast()
      }
    } else {
      let end = characters[index...].firstIndex(of: ",") ?? characters.count
      descriptor = text(index..<end).trimmingCharacters(in: .whitespacesAndNewlines)
      index = end
    }
    if !address.isEmpty {
      found.append(SrcsetCandidate(address: address, descriptor: descriptor))
    }
  }
  return found
}

/// A `srcset` written back from its candidates.
public func joinSrcset(_ candidates: [SrcsetCandidate]) -> String {
  candidates.map { candidate in
    [candidate.address, candidate.descriptor].filter { part in !part.isEmpty }
      .joined(separator: " ")
  }
  .joined(separator: ", ")
}

/// The addresses a `srcset` lists.
public func srcsetAddresses(_ srcset: String) -> [String] {
  srcsetCandidates(srcset).map(\.address)
}

/// The largest picture a `srcset` offers, by its width, then its density; empty if none.
public func bestSrcsetCandidate(_ srcset: String) -> String {
  largestCandidate(srcsetCandidates(srcset))
}

/// The largest of `candidates` that loads from the web, by width, then density, with
/// `declaredWidth` (0 when unknown) turning densities into widths; empty if none.
public func largestCandidate(_ candidates: [SrcsetCandidate], declaredWidth: Double = 0.0)
  -> String
{
  largestOf(candidates, declaredWidth: declaredWidth)?.address ?? ""
}

/// The candidate ``largestCandidate(_:declaredWidth:)`` picks; nil if none loads from the web.
public func largestOf(_ candidates: [SrcsetCandidate], declaredWidth: Double = 0.0)
  -> SrcsetCandidate?
{
  var chosen: SrcsetCandidate?
  var chosenSize = CandidateSize(width: 0.0, density: 0.0)
  for candidate in candidates where !candidate.address.hasPrefix("data:") {
    let size = candidateSize(candidate.descriptor, declaredWidth: declaredWidth)
    if chosen == nil || isLarger(size, chosenSize) {
      chosen = candidate
      chosenSize = size
    }
  }
  return chosen
}

/// How large a picture is: its width in pixels when known, and its pixel density.
public struct CandidateSize: Sendable, Hashable {
  /// Width in pixels; 0 when neither a width nor a density with a known width gives it.
  public var width: Double
  /// Pixel density, 1 unless an `x` descriptor says otherwise.
  public var density: Double

  /// A size.
  public init(width: Double, density: Double) {
    self.width = width
    self.density = density
  }
}

/// The size a candidate's `descriptors` give, with `declaredWidth` (the image's `width`
/// attribute, 0 when unknown) turning a density into a width.
public func candidateSize(_ descriptors: String, declaredWidth: Double) -> CandidateSize {
  var width = 0.0
  var density = 1.0
  for token in splitOnWhitespace(descriptors) {
    if let widthMatch = widthDescriptor.firstMatch(in: token) {
      width = Double(widthMatch.group(1)) ?? 0.0
    } else if let densityMatch = densityDescriptor.firstMatch(in: token) {
      density = Double(densityMatch.group(1)) ?? 0.0
    }
  }
  return CandidateSize(width: width != 0.0 ? width : density * declaredWidth, density: density)
}

/// Text split at each run of white space, empty pieces at the ends kept, as Kotlin's `split`
/// gives them.
private func splitOnWhitespace(_ text: String) -> [String] {
  var pieces: [String] = []
  var cursor = text.startIndex
  for match in whitespace.allMatches(in: text) {
    pieces.append(String(text[cursor..<match.range.lowerBound]))
    cursor = match.range.upperBound
  }
  pieces.append(String(text[cursor...]))
  return pieces
}

/// Whether a picture of size `next` is larger than one of size `current`: by width, then by
/// density.
public func isLarger(_ next: CandidateSize, _ current: CandidateSize) -> Bool {
  next.width == current.width ? next.density > current.density : next.width > current.width
}
