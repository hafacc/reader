import Testing

@testable import ReaderCore

/// The sections, topic groups, hiding and toggling in `shared/fixtures/filters.json`, which every
/// client's tests read.
struct FiltersFixtureTest {
  private struct Article: FilterEntry {
    var title: String
    var summary: String
    var categories: [String]
    var categorySchemes: [String]
    var url: String
    var sourceUrl: String
  }

  private func fixture() throws -> [String: Any] {
    members(try fixtureJSON("filters.json"))
  }

  private func article(_ value: Any) -> Article {
    let item = members(value)
    return Article(
      title: text(item, "title"), summary: text(item, "summary"),
      categories: texts(item, "categories"), categorySchemes: texts(item, "categorySchemes"),
      url: text(item, "url"), sourceUrl: text(item, "sourceUrl"))
  }

  private func chip(_ value: Any) -> SectionChip {
    let item = members(value)
    return SectionChip(label: text(item, "label"), place: text(item, "place"))
  }

  @Test("sections and topic groups match the fixture")
  func sectionsAndGroups() throws {
    for value in items(try fixture()["feeds"]) {
      let feedCase = members(value)
      let name = text(feedCase, "name")
      let entries = items(feedCase["input"]).map(article)
      let output = members(feedCase["output"])
      let sections = feedSections(entries, siteUrl: text(feedCase, "siteUrl"))
      #expect(
        sections == items(output["sections"]).map { chips in items(chips).map(chip) },
        "\(name)")
      #expect(
        sectionCounts(sections)
          == items(output["counts"]).map { item in
            let counted = members(item)
            return CountedSection(
              label: text(counted, "label"), place: text(counted, "place"),
              count: Int(number(counted, "count")))
          },
        "\(name)")
      let groups = topicGroups(entries)
      #expect(
        groups
          == items(output["groups"]).map { group in
            items(group).map { item in
              let counted = members(item)
              return TopicCount(topic: text(counted, "topic"), count: Int(number(counted, "count")))
            }
          },
        "\(name)")
      let order = GroupOrder(groups)
      #expect(
        entries.map { entry in order.articleRows(entry.categories) }
          == items(output["articleTopics"]).map { rows in
            items(rows).map { row in items(row).compactMap { topic in topic as? String } }
          },
        "\(name)")
    }
  }

  @Test("names sort as the fixture says")
  func namesSort() throws {
    let names = members(try fixture()["names"])
    #expect(
      texts(names, "input").sortedWith(compareNames) == texts(names, "output"))
  }

  @Test("article places match the fixture")
  func articlePlaces() throws {
    for value in items(try fixture()["places"]) {
      let input = members(members(value)["input"])
      let place = articlePlace(
        Article(
          title: "", summary: "", categories: [], categorySchemes: [], url: text(input, "url"),
          sourceUrl: text(input, "sourceUrl")))
      #expect(place == text(members(value), "output"), "\(text(input, "url"))")
    }
  }

  @Test("turned-off sections and topics hide as the fixture says")
  func hides() throws {
    for value in items(try fixture()["hides"]) {
      let input = members(members(value)["input"])
      let settings = ViewSettings(offTopics: texts(input, "offTopics"))
      let entry = article(input["entry"] as Any)
      #expect(!passes(settings, entry) == flag(members(value), "output"), "\(settings)")
    }
  }

  @Test("tapping a section changes the stored places as the fixture says")
  func toggles() throws {
    for value in items(try fixture()["toggles"]) {
      let input = members(members(value)["input"])
      let output = members(members(value)["output"])
      let offTopics = texts(input, "offTopics")
      let place = text(input, "place")
      #expect(sectionOff(offTopics, place) == flag(output, "off"), "\(place)")
      #expect(toggledSection(offTopics, place) == texts(output, "offTopics"), "\(place)")
    }
  }
}
