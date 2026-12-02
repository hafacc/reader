import Foundation

/// A name with accents dropped and capitals ignored, for its first comparison.
private func plainName(_ name: String) -> String {
  let kept = name.decomposedStringWithCanonicalMapping.unicodeScalars.filter { scalar in
    switch scalar.properties.generalCategory {
    case .nonspacingMark, .spacingMark, .enclosingMark: false
    default: true
    }
  }
  return String(String.UnicodeScalarView(kept)).lowercased()
}

/// The order of two topic or section names, the same on every platform: by the names with accents
/// and capitals ignored, then with capitals ignored, then as written, each in UTF-16 code-unit
/// order. A locale's collation is not used, since engines order punctuation such as `7-1` and
/// `7.1` apart.
///
/// Returns a negative number when `first` goes first, zero when they tie, and a positive number
/// when `second` goes first.
public func compareNames(_ first: String, _ second: String) -> Int {
  let plain = compareCodeUnits(plainName(first), plainName(second))
  let lower = compareCodeUnits(first.lowercased(), second.lowercased())
  return plain != 0 ? plain : lower != 0 ? lower : compareCodeUnits(first, second)
}
