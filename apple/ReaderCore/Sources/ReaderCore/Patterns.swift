import Foundation

/// A regular expression matched as Kotlin's `Regex` matches it on Android: over UTF-16, with
/// `find`, whole-text `matches` and replacement by a function.
///
/// Patterns are written without `\s`, `\d` and `\w`, which ICU reads as Unicode classes where
/// Java reads ASCII ones; they spell the ASCII classes out instead.
struct Pattern: @unchecked Sendable {
  // NSRegularExpression is immutable and documented as safe to share between threads.
  private let expression: NSRegularExpression

  /// A pattern from constant source text.
  init(_ source: String, ignoreCase: Bool = false) {
    // Only for constants of this module, where a bad one is a programming error.
    try! self.init(compiling: source, ignoreCase: ignoreCase)
  }

  /// A pattern from source text built at run time; throws when it does not compile.
  init(compiling source: String, ignoreCase: Bool = false) throws {
    expression = try NSRegularExpression(
      pattern: source, options: ignoreCase ? [.caseInsensitive] : [])
  }

  /// The first match anywhere in `text`; nil for none.
  func firstMatch(in text: String) -> PatternMatch? {
    let whole = NSRange(text.startIndex..., in: text)
    return expression.firstMatch(in: text, range: whole).map { result in
      PatternMatch(text: text, result: result)
    }
  }

  /// Every match in `text`, in order.
  func allMatches(in text: String) -> [PatternMatch] {
    let whole = NSRange(text.startIndex..., in: text)
    return expression.matches(in: text, range: whole).map { result in
      PatternMatch(text: text, result: result)
    }
  }

  /// Whether the pattern matches somewhere in `text`.
  func contains(in text: String) -> Bool {
    firstMatch(in: text) != nil
  }

  /// Whether the pattern matches the whole of `text`.
  func matches(_ text: String) -> Bool {
    let whole = NSRange(text.startIndex..., in: text)
    return expression.firstMatch(in: text, options: [.anchored], range: whole).map { result in
      result.range.location == 0 && result.range.length == whole.length
    } ?? false
  }

  /// `text` with each match replaced by what `replacement` makes of it.
  func replacing(in text: String, with replacement: (PatternMatch) -> String) -> String {
    let found = allMatches(in: text)
    if found.isEmpty {
      return text
    } else {
      var result = ""
      var cursor = text.startIndex
      for match in found {
        result += text[cursor..<match.range.lowerBound]
        result += replacement(match)
        cursor = match.range.upperBound
      }
      result += text[cursor...]
      return result
    }
  }

  /// `text` with each match replaced by `replacement`, taken literally.
  func replacing(in text: String, with replacement: String) -> String {
    replacing(in: text) { _ in replacement }
  }
}

/// One match of a ``Pattern``.
struct PatternMatch {
  /// Where the match lies in the text it was found in.
  let range: Range<String.Index>
  /// The text matched.
  let value: String
  /// Each group's text, index 0 being the whole match; nil for a group that took no part.
  let groups: [String?]

  init(text: String, result: NSTextCheckingResult) {
    let whole = Range(result.range, in: text) ?? text.startIndex..<text.startIndex
    range = whole
    value = String(text[whole])
    groups = (0..<result.numberOfRanges).map { index in
      Range(result.range(at: index), in: text).map { found in String(text[found]) }
    }
  }

  /// A group's text, or empty when it took no part, as Kotlin's `groupValues` gives it.
  func group(_ index: Int) -> String {
    index < groups.count ? groups[index] ?? "" : ""
  }
}
