import Foundation
import Synchronization

/// The details of an article that filters look at.
public protocol FilterEntry {
  /// Headline.
  var title: String { get }
  /// The feed's short description, as plain text.
  var summary: String { get }
  /// Sections, topics and tags the feed lists for the article.
  var categories: [String] { get }
  /// The scheme of each of ``categories`` at the same index; empty for none.
  var categorySchemes: [String] { get }
  /// Link to the original; sections come from it.
  var url: String { get }
  /// Address of the story's source, which sections come from instead; empty for none.
  var sourceUrl: String { get }
}

extension FilterEntry {
  /// No schemes.
  public var categorySchemes: [String] { [] }
  /// No link.
  public var url: String { "" }
  /// No source.
  public var sourceUrl: String { "" }
}

/// Order of the article list.
public enum Sort: Sendable, Hashable {
  /// Latest first.
  case newest
  /// Earliest first.
  case oldest
}

/// How one feed, group or the main list is shown.
public struct ViewSettings: Sendable, Hashable {
  /// Order of the list.
  public var sort: Sort
  /// Words or phrases that hide an article when its title or summary has one.
  public var hideWords: [String]
  /// When not empty, only articles whose title or summary has one of these stay.
  public var onlyWords: [String]
  /// Topics turned off; an article with any of them is hidden. Entries starting with
  /// ``sectionPrefix`` hold turned-off sections' places instead, which hide every article in them.
  public var offTopics: [String]

  /// Settings; every field defaults to nothing changed.
  public init(
    sort: Sort = .newest,
    hideWords: [String] = [],
    onlyWords: [String] = [],
    offTopics: [String] = []
  ) {
    self.sort = sort
    self.hideWords = hideWords
    self.onlyWords = onlyWords
    self.offTopics = offTopics
  }
}

/// Settings before anything is changed.
public let defaultSettings = ViewSettings()

/// Whether `settings` turn `topic` off, ignoring case.
public func topicOff(_ settings: ViewSettings, _ topic: String) -> Bool {
  settings.offTopics.contains { known in known.caseInsensitiveCompare(topic) == .orderedSame }
}

/// A topic the articles carry, with how many have it.
public struct TopicCount: Sendable, Hashable {
  /// The topic as the last article carrying it spelled it.
  public var topic: String
  /// Articles that carry it.
  public var count: Int

  /// A topic and its count.
  public init(topic: String, count: Int) {
    self.topic = topic
    self.count = count
  }
}

// Same word and whitespace sets as subtube's pattern language, so a phrase means the same on every
// platform and in every engine.
private let wordClass = "A-Za-z0-9_"
private let spaceClass =
  "\\u0009-\\u000D\\u0020\\u0085\\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000"
private let specialCharacters = Set("\\^$.|?*+()[]{}".unicodeScalars)

/// Most word lists whose matchers are kept; past it the kept ones are dropped.
private let matcherLimit = 64

/// Matchers already built, so each list of words is compiled once.
private let matchers = Mutex<[String: WordMatcher]>([:])

private func isSpace(_ character: Unicode.Scalar?) -> Bool {
  if let value = character?.value {
    return (0x09...0x0D).contains(value) || value == 0x20 || value == 0x85 || value == 0xA0
      || value == 0x1680 || (0x2000...0x200A).contains(value) || value == 0x2028
      || value == 0x2029 || value == 0x202F || value == 0x205F || value == 0x3000
  } else {
    return false
  }
}

private func isWordCharacter(_ character: Unicode.Scalar?) -> Bool {
  if let character {
    return character.isASCII
      && (character.properties.isAlphabetic || ("0"..."9").contains(character)
        || character == "_")
  } else {
    return false
  }
}

private func trimSpace(_ characters: [Unicode.Scalar]) -> ArraySlice<Unicode.Scalar> {
  var start = 0
  var end = characters.count
  while start < end && isSpace(characters[start]) {
    start += 1
  }
  while end > start && isSpace(characters[end - 1]) {
    end -= 1
  }
  return characters[start..<end]
}

private func escapeBody(_ characters: ArraySlice<Unicode.Scalar>) -> String {
  var body = ""
  var previous: Unicode.Scalar?
  for character in characters {
    if isSpace(character) {
      if !isSpace(previous) {
        body += "[\(spaceClass)]+"
      }
    } else if specialCharacters.contains(character) {
      body += "\\" + String(character)
    } else {
      body.unicodeScalars.append(character)
    }
    previous = character
  }
  return body
}

/// One phrase as a pattern: runs of whitespace match any whitespace, and a word boundary is
/// required at an end only when that end is a word character.
private func phrasePattern(_ phrase: String) -> String {
  let trimmed = trimSpace(Array(phrase.unicodeScalars))
  if trimmed.isEmpty {
    return ""
  } else {
    let before = isWordCharacter(trimmed.first) ? "(?<![\(wordClass)])" : ""
    let after = isWordCharacter(trimmed.last) ? "(?![\(wordClass)])" : ""
    return before + escapeBody(trimmed) + after
  }
}

/// Tells whether a text has any of a list of words; built once per list. A list whose pattern
/// does not compile matches nothing rather than stopping the app.
final class WordMatcher: Sendable {
  private let pattern: Pattern?

  init(_ words: [String]) {
    var parts: [String] = []
    for part in words.map(phrasePattern) where !part.isEmpty && !parts.contains(part) {
      parts.append(part)
    }
    pattern =
      parts.isEmpty
      ? nil : try? Pattern(compiling: parts.joined(separator: "|"), ignoreCase: true)
  }

  /// Whether `text` has any of the words.
  func matches(_ text: String) -> Bool {
    pattern?.contains(in: text) ?? false
  }
}

/// The matcher telling whether a text has any of the words; built once per list.
func matcherFor(_ words: [String]) -> WordMatcher {
  let key = words.joined(separator: "\n")
  return matchers.withLock { known in
    if let found = known[key] {
      return found
    } else {
      if known.count >= matcherLimit {
        known.removeAll()
      }
      let built = WordMatcher(words)
      known[key] = built
      return built
    }
  }
}

/// Whether an article's title or summary has any of the words.
public func hasWord(_ words: [String], _ entry: some FilterEntry) -> Bool {
  let matcher = matcherFor(words)
  return matcher.matches(entry.title) || matcher.matches(entry.summary)
}

/// The inputs and result of the last ``wordCounts(_:_:)``, so the panel counts again only when a
/// word or an article's text changes.
private struct CountedWords {
  let titles: [String]
  let summaries: [String]
  let words: [String]
  let counts: [String: Int]

  func matches(_ otherEntries: [some FilterEntry], _ otherWords: [String]) -> Bool {
    words == otherWords && titles.count == otherEntries.count
      && zip(otherEntries.indices, otherEntries).allSatisfy { index, other in
        titles[index] == other.title && summaries[index] == other.summary
      }
  }
}

private let lastWordCounts = Mutex<CountedWords?>(nil)

/// The last ``wordCounts(_:_:)`` for these articles and words, if it is still current.
public func knownWordCounts(_ entries: [some FilterEntry], _ words: [String]) -> [String: Int]? {
  let cached = lastWordCounts.withLock { cached in cached }
  return cached.flatMap { found in found.matches(entries, words) ? found.counts : nil }
}

/// How many of the articles each of the words matches in the title or summary. Slow on a large
/// view, so it is meant to run off the main thread; the last result is kept and reused while the
/// words and the articles' text stay the same.
public func wordCounts(_ entries: [some FilterEntry], _ words: [String]) -> [String: Int] {
  if let known = knownWordCounts(entries, words) {
    return known
  } else {
    var counts: [String: Int] = [:]
    for word in words {
      let matcher = matcherFor([word])
      counts[word] = entries.count { entry in
        matcher.matches(entry.title) || matcher.matches(entry.summary)
      }
    }
    let counted = CountedWords(
      titles: entries.map(\.title), summaries: entries.map(\.summary), words: words,
      counts: counts)
    lastWordCounts.withLock { cached in cached = counted }
    return counts
  }
}

/// The topics the articles carry, with how many articles carry each, commonest first and then by
/// name.
public func topicCounts(_ entries: [some FilterEntry]) -> [TopicCount] {
  var order: [String] = []
  var counts: [String: TopicCount] = [:]
  for entry in entries {
    var seen = Set<String>()
    for topic in entry.categories {
      let key = topicKey(topic)
      if seen.insert(key).inserted {
        if let known = counts[key] {
          counts[key] = TopicCount(topic: topic, count: known.count + 1)
        } else {
          order.append(key)
          counts[key] = TopicCount(topic: topic, count: 1)
        }
      }
    }
  }
  return order.compactMap { key in counts[key] }
    .sortedWith { first, second in
      compareCounted(first.count, first.topic, second.count, second.topic)
    }
}

private func compareCounted(
  _ firstCount: Int, _ firstName: String, _ secondCount: Int, _ secondName: String
) -> Int {
  let byCount = secondCount - firstCount
  return byCount != 0 ? byCount : compareNames(firstName, secondName)
}

/// The `names` with the highest counts first and then by name, the order every list of topics or
/// words is shown in.
public func byCount(_ names: [String], _ count: (String) -> Int) -> [String] {
  names
    .map { name in (name, count(name)) }
    .sortedWith { first, second in compareCounted(first.1, first.0, second.1, second.0) }
    .map { name, _ in name }
}

/// A view's topic counts, commonest first, with the count of each topic looked up by its trimmed
/// lowercase name; built once per view so ordering an article's topics does not go through all of
/// them again.
public final class TopicOrder: Sendable, Equatable {
  /// The view's topics and how many of its articles carry each, commonest first and then by name.
  public let counts: [TopicCount]
  private let byName: [String: Int]

  /// The order of `counts`.
  public init(_ counts: [TopicCount]) {
    self.counts = counts
    var byName: [String: Int] = [:]
    for item in counts {
      byName[topicKey(item.topic)] = item.count
    }
    self.byName = byName
  }

  /// How many of the view's articles carry `topic`, ignoring capitals and surrounding space.
  public func countOf(_ topic: String) -> Int {
    byName[topicKey(topic)] ?? 0
  }

  /// Whether both are the same order, as Kotlin compares a plain class.
  public static func == (first: TopicOrder, second: TopicOrder) -> Bool {
    first === second
  }
}

private func topicKey(_ topic: String) -> String {
  topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
}

private func distinctBy<Key: Hashable>(_ items: [String], _ key: (String) -> Key) -> [String] {
  var seen = Set<Key>()
  return items.filter { item in seen.insert(key(item)).inserted }
}

/// An article's topics, each once, in the view's `order`: most articles in the view first, then by
/// name.
public func articleTopics(_ categories: [String], _ order: TopicOrder) -> [String] {
  byCount(distinctBy(categories, topicKey), order.countOf)
}

/// A topic's trimmed lowercase name and its scheme.
private struct SchemedTopic: Hashable {
  let key: String
  let scheme: String
}

/// Each topic of an article with its scheme ("" for none), each pair once, blank topics left out.
private func schemedTopics(_ entry: some FilterEntry) -> [SchemedTopic] {
  var pairs: [SchemedTopic] = []
  var seen = Set<SchemedTopic>()
  let schemes = entry.categorySchemes
  for (index, topic) in entry.categories.enumerated() {
    let key = topicKey(topic)
    if !key.isEmpty {
      let pair = SchemedTopic(key: key, scheme: index < schemes.count ? schemes[index] : "")
      if seen.insert(pair).inserted {
        pairs.append(pair)
      }
    }
  }
  return pairs
}

/// Schemes the articles use for more than one distinct topic; the others join the plain group.
private func groupingSchemes(_ pairs: [[SchemedTopic]]) -> Set<String> {
  var keysByScheme: [String: Set<String>] = [:]
  for pair in pairs.joined() {
    keysByScheme[pair.scheme, default: []].insert(pair.key)
  }
  return Set(
    keysByScheme.filter { scheme, keys in !scheme.isEmpty && keys.count > 1 }.keys)
}

/// The scheme that covers more articles, then the later in code-unit order.
private func largerScheme(_ first: String, _ second: String, _ articles: [String: Int]) -> String {
  let difference = (articles[second] ?? 0) - (articles[first] ?? 0)
  return difference > 0 || (difference == 0 && compareCodeUnits(second, first) > 0)
    ? second : first
}

/// The view's topics in groups, by the scheme the feed gives each (RSS `domain`, Atom `scheme`):
/// topics with no scheme, and those under a scheme the articles use for only one topic, form the
/// plain group; a topic under two schemes goes in the group covering more articles. Groups come in
/// order of how many articles they cover (then by scheme); topics in each by count, then name, as
/// ``topicCounts(_:)``.
public func topicGroups(_ entries: [some FilterEntry]) -> [[TopicCount]] {
  let pairs = entries.map(schemedTopics)
  let grouping = groupingSchemes(pairs)
  var articles: [String: Int] = [:]
  var schemesOf: [String: [String]] = [:]
  for article in pairs {
    let grouped = article.map { pair in
      SchemedTopic(key: pair.key, scheme: grouping.contains(pair.scheme) ? pair.scheme : "")
    }
    for used in Set(grouped.map(\.scheme)) {
      articles[used, default: 0] += 1
    }
    for pair in grouped where !(schemesOf[pair.key]?.contains(pair.scheme) ?? false) {
      schemesOf[pair.key, default: []].append(pair.scheme)
    }
  }
  var groupOrder: [String] = []
  var groups: [String: [TopicCount]] = [:]
  for counted in topicCounts(entries) {
    let schemes = schemesOf[topicKey(counted.topic)] ?? [""]
    let scheme = schemes.dropFirst().reduce(schemes.first ?? "") { best, other in
      largerScheme(best, other, articles)
    }
    if groups[scheme] == nil {
      groupOrder.append(scheme)
    }
    groups[scheme, default: []].append(counted)
  }
  return
    groupOrder
    .sortedWith { first, second in
      let byArticles = (articles[second] ?? 0) - (articles[first] ?? 0)
      return byArticles != 0 ? byArticles : compareCodeUnits(first, second)
    }
    .map { scheme in groups[scheme] ?? [] }
}

/// Each topic's group and place in it, by its trimmed lowercase form, from
/// ``topicGroups(_:)``; built once per view.
public final class GroupOrder: Sendable, Equatable {
  /// The view's topic groups, the group covering most articles first.
  public let groups: [[TopicCount]]
  private let group: [String: Int]
  private let rank: [String: Int]

  /// The order of `groups`.
  public init(_ groups: [[TopicCount]]) {
    self.groups = groups
    var group: [String: Int] = [:]
    var rank: [String: Int] = [:]
    for (index, topics) in groups.enumerated() {
      for (place, item) in topics.enumerated() {
        group[topicKey(item.topic)] = index
        rank[topicKey(item.topic)] = place
      }
    }
    self.group = group
    self.rank = rank
  }

  /// An article's topics as rows, one per group of the view it has topics in, in the view's
  /// order; topics the view does not know form a last row, by name.
  public func articleRows(_ categories: [String]) -> [[String]] {
    let topics = distinctBy(
      categories.filter { topic in !topicKey(topic).isEmpty }, topicKey)
    var rowOrder: [Int] = []
    var rows: [Int: [String]] = [:]
    for topic in topics {
      let index = group[topicKey(topic)] ?? Int.max
      if rows[index] == nil {
        rowOrder.append(index)
      }
      rows[index, default: []].append(topic)
    }
    return rowOrder.stableSorted { first, second in first < second }
      .map { index in
        (rows[index] ?? []).sortedWith { first, second in
          let firstRank = rank[topicKey(first)] ?? Int.max
          let secondRank = rank[topicKey(second)] ?? Int.max
          return firstRank != secondRank
            ? (firstRank < secondRank ? -1 : 1) : compareNames(first, second)
        }
      }
  }

  /// Whether both are the same order, as Kotlin compares a plain class.
  public static func == (first: GroupOrder, second: GroupOrder) -> Bool {
    first === second
  }
}

/// Whether an article stays after the settings' filters are applied.
public func passes(_ settings: ViewSettings, _ entry: some FilterEntry) -> Bool {
  compiledFilter(settings).keeps(entry)
}

/// One settings' topic set and word matchers, made once.
private struct CompiledFilter: Sendable {
  let off: Set<String>
  let places: [String]
  let hide: WordMatcher
  let only: WordMatcher?

  init(_ settings: ViewSettings) {
    off = Set(
      settings.offTopics.filter { topic in !topic.hasPrefix(sectionPrefix) }
        .map { topic in topic.lowercased() })
    places = offPlaces(settings.offTopics)
    hide = matcherFor(settings.hideWords)
    only = settings.onlyWords.isEmpty ? nil : matcherFor(settings.onlyWords)
  }

  func keeps(_ entry: some FilterEntry) -> Bool {
    let topicsOff = entry.categories.contains { topic in off.contains(topicKey(topic)) }
    let hidden =
      hide.matches(entry.title) || hide.matches(entry.summary)
      || (!places.isEmpty && placeHidden(places, articlePlace(entry)))
    let kept = only.map { matcher in matcher.matches(entry.title) || matcher.matches(entry.summary)
    }
    return !(topicsOff || hidden) && (kept ?? true)
  }
}

/// Filters already built, so each settings' topic set and word matchers are made once.
private let filters = Mutex<[ViewSettings: CompiledFilter]>([:])

private func compiledFilter(_ settings: ViewSettings) -> CompiledFilter {
  if let known = filters.withLock({ known in known[settings] }) {
    return known
  } else {
    let built = CompiledFilter(settings)
    filters.withLock { known in
      if known.count >= matcherLimit {
        known.removeAll()
      }
      known[settings] = built
    }
    return built
  }
}
