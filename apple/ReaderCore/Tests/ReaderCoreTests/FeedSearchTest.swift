import Testing

@testable import ReaderCore

struct FeedSearchTest {
  private let answer = """
    {"queryType":"term","results":[
      {"feedId":"feed/https://cooking.example/feed","title":"Cooking","description":"Recipes daily",
       "iconUrl":"https://cooking.example/icon.png","subscribers":12345,"website":"https://cooking.example/"},
      {"feedId":"feed/http://plain.example/rss"},
      {"title":"no id, skipped"},
      "not a hit"
    ]}
    """

  @Test("hits are read with the feed prefix dropped, gaps filled and http kept for a later try")
  func hitsAreRead() {
    #expect(
      parseFeedSearch(answer) == [
        FeedHit(
          url: "https://cooking.example/feed", title: "Cooking", description: "Recipes daily",
          icon: "https://cooking.example/icon.png", subscribers: 12345,
          siteUrl: "https://cooking.example/"),
        FeedHit(
          url: "http://plain.example/rss", title: "feed/http://plain.example/rss", description: "",
          icon: "", subscribers: 0),
      ])
  }

  @Test("only feed ids with web addresses count, and repeats are dropped")
  func onlyWebFeedIds() {
    let answer = """
      {"results":[
        {"feedId":"feed/http://a.example/rss","title":"A"},
        {"feedId":"feed/https://a.example/rss","title":"A again"},
        {"feedId":"feed/https://a.example/rss","title":"A once more"},
        {"feedId":"topic/cooking","title":"Not a feed"},
        {"feedId":"feed/ftp://b.example/rss","title":"Not web"}
      ]}
      """
    let hits = parseFeedSearch(answer)
    #expect(hits.map(\.url) == ["http://a.example/rss", "https://a.example/rss"])
    #expect(hits.map(\.title) == ["A", "A again"])
  }

  @Test("an unreadable answer has no hits")
  func unreadableAnswer() {
    #expect(parseFeedSearch("<html>") == [])
    #expect(parseFeedSearch(#"{"results":"nope"}"#) == [])
  }

  @Test("the query is trimmed and encoded")
  func queryTrimmedAndEncoded() {
    #expect(
      feedSearchAddress("  slow cooking & more ")
        == "https://cloud.feedly.com/v3/search/feeds?count=8&query=slow%20cooking%20%26%20more")
  }
}
