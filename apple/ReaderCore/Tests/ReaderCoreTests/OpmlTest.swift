import Testing

@testable import ReaderCore

struct OpmlTest {
  @Test("lists feeds with their folders")
  func listsFeeds() {
    let source = """
      <?xml version="1.0"?><opml version="2.0"><head><title>x</title></head><body>
                  <outline text="News" title="News">
                    <outline type="rss" text="One" xmlUrl="https://one.example/feed" htmlUrl="https://one.example/"/>
                  </outline>
                  <outline type="rss" title="Two" text="Ignored" xmlUrl="two.example/rss"/>
                  <outline type="rss" xmlUrl="https://three.example/feed"/>
                  </body></opml>
      """
    #expect(
      parseOpml(source) == [
        OpmlFeed(
          url: "https://one.example/feed", title: "One", folder: "News",
          siteUrl: "https://one.example/"),
        OpmlFeed(url: "two.example/rss", title: "Two", folder: ""),
        OpmlFeed(url: "https://three.example/feed", title: "", folder: ""),
      ])
    #expect(parseOpml("not opml") == [])
  }

  @Test("attribute names in any case are read, and a damaged file gives what it can")
  func anyCaseAndDamaged() {
    let source = """
      <opml><body><outline TEXT="Tech"><outline XMLURL="https://one.example/feed" Title="One">
                  <outline xmlurl="https://two.example/feed" title="Two"></body>
      """
    #expect(
      parseOpml(source) == [
        OpmlFeed(url: "https://one.example/feed", title: "One", folder: "Tech"),
        OpmlFeed(url: "https://two.example/feed", title: "Two", folder: "Tech"),
      ])
  }

  @Test("an empty title falls back to the text")
  func emptyTitle() {
    let source =
      #"<opml><body><outline title="" text="Tech"><outline title="" text="One" xmlUrl="https://one.example/feed"/></outline></body></opml>"#
    #expect(
      parseOpml(source) == [OpmlFeed(url: "https://one.example/feed", title: "One", folder: "Tech")]
    )
  }
}

struct BuildOpmlTest {
  private let feeds = [
    OpmlFeed(url: "https://a.example/feed?x=1&y=2", title: "A & \"B\" <c>", folder: ""),
    OpmlFeed(
      url: "https://b.example/feed", title: "B", folder: "Tech",
      siteUrl: "https://b.example/?a=1&b=2"),
    OpmlFeed(url: "https://c.example/feed", title: "C", folder: "News"),
  ]

  @Test("groups become folder outlines, loose feeds follow, attributes are escaped")
  func groupsAndEscapes() throws {
    let text = buildOpml(feeds)
    #expect(text.contains(#"text="A &amp; &quot;B&quot; &lt;c&gt;""#))
    #expect(text.contains(#"xmlUrl="https://a.example/feed?x=1&amp;y=2""#))
    #expect(text.contains(#"htmlUrl="https://b.example/?a=1&amp;b=2""#))
    #expect(!text.contains("htmlUrl=\"\""))
    let news = try #require(text.range(of: "News")).lowerBound
    let tech = try #require(text.range(of: "Tech")).lowerBound
    let loose = try #require(text.range(of: "a.example")).lowerBound
    #expect(news < tech)
    #expect(tech < loose)
  }

  @Test("an export reads back as the same feeds")
  func exportReadsBack() {
    let byUrl = { (first: OpmlFeed, second: OpmlFeed) in first.url < second.url }
    #expect(parseOpml(buildOpml(feeds)).sorted(by: byUrl) == feeds.sorted(by: byUrl))
  }
}
