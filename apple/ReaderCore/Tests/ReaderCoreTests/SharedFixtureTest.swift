import Foundation
import Testing

@testable import ReaderCore

/// The parse and id fixtures in `shared/fixtures`, which every client's tests read.
struct SharedFixtureTest {
  @Test("feeds parse as the fixtures say")
  func feedsParseAsTheFixturesSay() throws {
    for item in items(members(try fixtureJSON("parse.json"))["cases"]) {
      let input = members(members(item)["input"])
      let output = members(members(item)["output"])
      let file = text(input, "file")
      let parsed = try parseFeed(try fixtureText(file), feedUrl: text(input, "feedUrl"))
      let expected = ParsedFeed(
        title: text(output, "title"),
        siteUrl: text(output, "siteUrl"),
        iconUrl: text(output, "iconUrl"),
        entries: items(output["entries"]).map { value in
          let entry = members(value)
          return FeedEntry(
            guid: text(entry, "guid"),
            title: text(entry, "title"),
            url: text(entry, "url"),
            published: Int64(number(entry, "published")),
            author: text(entry, "author"),
            imageUrl: text(entry, "imageUrl"),
            summary: text(entry, "summary"),
            categories: texts(entry, "categories"),
            html: text(entry, "html"),
            categorySchemes: texts(entry, "categorySchemes"),
            sourceUrl: text(entry, "sourceUrl")
          )
        }
      )
      #expect(parsed.title == expected.title, "\(file)")
      #expect(parsed.siteUrl == expected.siteUrl, "\(file)")
      #expect(parsed.iconUrl == expected.iconUrl, "\(file)")
      #expect(parsed.entries.count == expected.entries.count, "\(file)")
      for (got, wanted) in zip(parsed.entries, expected.entries) {
        #expect(got == wanted, "\(file)")
      }
    }
  }

  @Test("feed and entry ids match the fixtures")
  func idsMatchTheFixtures() throws {
    let ids = members(try fixtureJSON("ids.json"))
    for value in items(ids["feeds"]) {
      let item = members(value)
      let url = text(members(item["input"]), "url")
      #expect(feedId(url) == text(item, "output"), "\(url)")
    }
    for value in items(ids["entries"]) {
      let item = members(value)
      let input = members(item["input"])
      #expect(
        entryId(text(input, "feedId"), guid: text(input, "guid")) == text(item, "output"),
        "\(text(input, "guid"))")
    }
  }
}
