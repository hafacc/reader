import Foundation
import Testing

@testable import ReaderCore

@Suite(.serialized)
struct FilterTest {
  private struct Story: FilterEntry, Equatable {
    var title: String
    var summary: String
    var categories: [String]
  }

  private let story = Story(
    title: "Senate Passes Budget After Long Night",
    summary: "Lawmakers ended a standoff over spending.",
    categories: ["U.S.", "Politics"])

  private func with(title: String) -> Story {
    var changed = story
    changed.title = title
    return changed
  }

  private func with(categories: [String]) -> Story {
    var changed = story
    changed.categories = categories
    return changed
  }

  @Test("with nothing set everything stays")
  func nothingSet() {
    #expect(passes(defaultSettings, story))
  }

  @Test("hide words remove articles whose title or summary has one")
  func hideWords() {
    #expect(!passes(ViewSettings(hideWords: ["budget"]), story))
    #expect(!passes(ViewSettings(hideWords: ["standoff"]), story))
    #expect(passes(ViewSettings(hideWords: ["sports"]), story))
  }

  @Test("words match whole words and ignore capitals")
  func wholeWords() {
    #expect(!hasWord(["bud"], story))
    #expect(hasWord(["SENATE passes"], story))
    #expect(hasWord(["long night"], story))
  }

  @Test("spaces match any whitespace and boundaries sit only at word ends")
  func spacesAndBoundaries() {
    #expect(hasWord(["passes budget after"], with(title: "Senate  passes budget\tafter")))
    let abbreviation = with(title: "Plans for the U.S.A. tour")
    #expect(hasWord(["u.s."], abbreviation))
    #expect(hasWord([".s.a"], abbreviation))
    #expect(!hasWord(["plan"], abbreviation))
    #expect(!hasWord(["a tour"], abbreviation))
  }

  @Test("every typed character makes a word that compiles and finds itself")
  func everyCharacter() {
    let printable = (0x20...0x7E).compactMap { value in Unicode.Scalar(value) }.map(String.init)
    let unicode = ["é", "ß", "ñ", "日本", "Ελλάδα", "😀", "👩‍👩‍👧", "\u{200B}", "\u{00A0}x", "a\u{0301}"]
    for word in printable + unicode + ["\\", "\\Q", "\\E", "[", "(?", "a|", "\\p{", "#"] {
      let title = "before \(word) after"
      #expect(
        hasWord([word], with(title: title)) || word.trimmingCharacters(in: .whitespaces).isEmpty,
        "word \(word.debugDescription)")
      _ = hasWord([word, "x" + word, word + word], story)
    }
  }

  @Test("any of several words is enough, and blank ones count for nothing")
  func anyOfSeveral() {
    #expect(hasWord(["poll", "budget", "crossword"], story))
    #expect(!hasWord(["poll", "quiz"], story))
    #expect(!hasWord(["", "  "], story))
    #expect(!passes(ViewSettings(onlyWords: ["", " "]), story))
  }

  @Test("only words keep articles that have one of them")
  func onlyWords() {
    #expect(passes(ViewSettings(onlyWords: ["world", "senate"]), story))
    #expect(!passes(ViewSettings(onlyWords: ["world"]), story))
  }

  @Test("hide wins over only")
  func hideWinsOverOnly() {
    #expect(!passes(ViewSettings(hideWords: ["budget"], onlyWords: ["senate"]), story))
  }

  @Test("an article is hidden when any of its topics is off")
  func topicsOff() {
    #expect(passes(ViewSettings(offTopics: ["sports"]), story))
    #expect(!passes(ViewSettings(offTopics: ["Politics"]), story))
    #expect(!passes(ViewSettings(offTopics: ["u.s."]), story))
    #expect(passes(ViewSettings(offTopics: ["politics"]), with(categories: [])))
  }

  @Test("topics are counted, commonest first")
  func topicsCounted() {
    let other = with(categories: ["Politics", "Business"])
    #expect(
      topicCounts([story, other, other]) == [
        TopicCount(topic: "Politics", count: 3), TopicCount(topic: "Business", count: 2),
        TopicCount(topic: "U.S.", count: 1),
      ])
  }

  @Test("a topic an article lists twice counts once, and ties go by name")
  func topicListedTwice() {
    #expect(
      topicCounts([with(categories: ["Zoo", "zoo ", "Apple"])]) == [
        TopicCount(topic: "Apple", count: 1), TopicCount(topic: "Zoo", count: 1),
      ])
  }

  @Test("names go most counted first, then by name")
  func namesByCount() {
    let counts = ["budget": 2, "senate": 5, "night": 2]
    #expect(
      byCount(["budget", "night", "senate", "zoo"]) { name in counts[name] ?? 0 } == [
        "senate", "budget", "night", "zoo",
      ])
  }

  @Test("an article's topics follow the view's counts, each once")
  func articleTopicsFollowCounts() {
    let counts = [
      TopicCount(topic: "Politics", count: 3), TopicCount(topic: "Business", count: 2),
      TopicCount(topic: "U.S.", count: 2),
    ]
    #expect(
      articleTopics(["U.S.", "Zoo", "politics ", "Business", "US"], TopicOrder(counts)) == [
        "politics ", "Business", "U.S.", "US", "Zoo",
      ])
    #expect(articleTopics(["U.S.", "u.s."], TopicOrder(counts)) == ["U.S."])
  }

  @Test("word counts count each word's articles and are kept while the text stays the same")
  func wordCountsKept() {
    let other = Story(title: "Night market opens", summary: "Food stalls.", categories: [])
    let entries = [story, other]
    let counts = wordCounts(entries, ["night", "budget", "zoo"])
    #expect(counts == ["night": 2, "budget": 1, "zoo": 0])
    #expect(knownWordCounts([story, other], ["night", "budget", "zoo"]) == counts)
    #expect(knownWordCounts(entries, ["night"]) == nil)
  }

  @Test("a list of words is compiled once and reused")
  func matcherReused() {
    let first = matcherFor(["reuse check"])
    for _ in 0..<50 {
      _ = hasWord(["reuse check"], story)
    }
    #expect(first === matcherFor(["reuse check"]))
  }

  @Test("words still match after many lists have been used")
  func manyLists() {
    for index in 0..<200 {
      _ = hasWord(["word \(index)"], story)
    }
    #expect(hasWord(["budget"], story))
  }

  @Test("characters with a meaning in patterns are taken literally")
  func literalCharacters() {
    let priced = with(title: "Costs (about $5) rose [again]?")
    #expect(hasWord(["(about $5)"], priced))
    #expect(hasWord(["[again]?"], priced))
    #expect(!hasWord(["a.out"], priced))
  }
}
