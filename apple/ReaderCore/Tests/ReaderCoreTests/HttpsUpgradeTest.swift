import Synchronization
import Testing

@testable import ReaderCore

/// Work running now, and the most that ran at once.
private final class Counts: Sendable {
  let state = Mutex((running: 0, most: 0))
}

/// The shared `https.json` fixture, and trying http feeds over https with a fake fetcher.
struct HttpsUpgradeTest {
  private func cases(_ name: String) throws -> [[String: Any]] {
    items(members(try fixtureJSON("https.json"))[name]).map(members)
  }

  @Test("plain http addresses are told apart as the fixture says")
  func plainHttpFixture() throws {
    for item in try cases("plainHttp") {
      let input = text(item, "input")
      #expect(isPlainHttp(input) == flag(item, "output"), "\(input)")
    }
  }

  @Test("https addresses are written as http as the fixture says")
  func plainAddressFixture() throws {
    for item in try cases("plainAddress") {
      #expect(plainAddress(text(item, "input")) == text(item, "output"), "\(text(item, "input"))")
    }
  }

  @Test("addresses are written out as the fixture says")
  func webAddressFixture() throws {
    for item in try cases("webAddress") {
      #expect(webAddress(text(item, "input")) == text(item, "output"), "\(text(item, "name"))")
    }
  }

  @Test("only public hosts are tried over https, as the fixture says")
  func probeAllowedFixture() throws {
    for item in try cases("probeAllowed") {
      let input = text(item, "input")
      #expect(probeAllowed(input) == flag(item, "output"), "\(input)")
    }
  }

  @Test("answers settle a probe as the fixture says")
  func settledAnswerFixture() throws {
    for item in try cases("settledAnswer") {
      let outcome = FetchOutcome(
        status: Int(number(item, "status")), insecure: flag(item, "insecure"))
      #expect(settledAnswer(outcome) == flag(item, "settled"), "\(text(item, "name"))")
    }
    #expect(!settledAnswer(nil))
  }

  @Test("feeds count as the same as the fixture says")
  func sameFeedFixture() throws {
    for item in try cases("sameFeed") {
      let known = members(item["known"])
      let found = members(item["found"])
      let links = texts(found, "links")
      let parsed = ParsedFeed(
        title: text(found, "title"), siteUrl: text(found, "siteUrl"), iconUrl: "",
        entries: texts(found, "guids").enumerated().map { index, guid in
          FeedEntry(
            guid: guid, title: "", url: index < links.count ? links[index] : "", published: 0,
            author: "", imageUrl: "", summary: "", categories: [], html: "")
        })
      let knownFeed = KnownFeed(
        url: text(known, "url"), title: text(known, "title"), siteUrl: text(known, "siteUrl"),
        guids: texts(known, "guids"), links: texts(known, "links"))
      #expect(sameFeed(knownFeed, parsed) == flag(item, "same"), "\(text(item, "name"))")
    }
  }

  @Test("web addresses keep http and https and drop the rest")
  func webAddressesKeepHttp() {
    #expect(webAddress(" HTTP://Example.com/rss ") == "http://example.com/rss")
    #expect(webAddress("https://example.com") == "https://example.com/")
    #expect(webAddress("ftp://example.com/rss") == "")
    #expect(webAddress("") == "")
  }

  private let known = KnownFeed(url: "http://blog.example/rss", title: "Blog", siteUrl: "")
  private let feed =
    "<rss><channel><title>Blog</title><link>https://blog.example/</link><item><title>a</title><guid>a</guid></item></channel></rss>"

  @Test("the https address is fetched and a matching feed taken")
  func httpsFetchedAndTaken() async {
    let fetcher = FakeFetcher()
    fetcher.answer(
      "https://blog.example/rss",
      FetchOutcome(status: 200, text: feed, url: "https://blog.example/rss"))
    let match = await probeHttps(known, fetcher: fetcher)
    #expect(fetcher.requests == ["https://blog.example/rss"])
    #expect(match?.url == "https://blog.example/rss")
    #expect(match?.feed.title == "Blog")
  }

  @Test("failures, redirects off https, non-feeds and other feeds are refused")
  func refusals() async {
    let outcomes = [
      FetchOutcome(status: 0),
      FetchOutcome(status: 404),
      FetchOutcome(status: 0, insecure: true),
      FetchOutcome(status: 200, text: "<html><body>Hello</body></html>"),
      FetchOutcome(
        status: 200,
        text:
          "<rss><channel><title>Parked</title><link>https://parking.example/</link></channel></rss>"
      ),
    ]
    for outcome in outcomes {
      let fetcher = FunctionFeedFetcher { _, _, _, _ in outcome }
      #expect(await probeHttps(known, fetcher: fetcher) == nil, "\(outcome)")
    }
  }

  @Test("nothing is fetched for an address that is not plain http")
  func nothingFetchedForOthers() async {
    let fetcher = FakeFetcher()
    var secure = known
    secure.url = "https://blog.example/rss"
    var other = known
    other.url = "ftp://blog.example/rss"
    #expect(await probeHttps(secure, fetcher: fetcher) == nil)
    #expect(await probeHttps(other, fetcher: fetcher) == nil)
    #expect(fetcher.requests == [])
  }

  @Test("work runs a few at a time and keeps its order")
  func fewAtATime() async {
    let counts = Counts()
    let results = await mapConcurrently(Array(1...7), limit: 3) { item in
      counts.state.withLock { current in
        current.running += 1
        current.most = max(current.most, current.running)
      }
      try? await Task.sleep(for: .milliseconds(10 - item))
      counts.state.withLock { current in current.running -= 1 }
      return item * 10
    }
    #expect(results == (1...7).map { item in item * 10 })
    #expect(counts.state.withLock { current in current.most } == 3)
  }
}
