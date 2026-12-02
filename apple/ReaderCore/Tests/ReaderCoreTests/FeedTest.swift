import Foundation
import Testing

@testable import ReaderCore

struct FeedTest {
  @Test("parses RSS 2.0 with content, media and relative links")
  func parsesRss() throws {
    let feed = try parseFeed(try fixtureText("rss.xml"), feedUrl: "https://example.com/rss")
    #expect(feed.title == "Example Blog")
    #expect(feed.siteUrl == "https://example.com/")
    #expect(feed.iconUrl == "https://example.com/icon.png")
    #expect(feed.entries.count == 2)
    let first = feed.entries[0]
    let second = feed.entries[1]
    #expect(first.guid == "post-1")
    #expect(first.url == "https://example.com/posts/first")
    #expect(first.author == "Ada")
    #expect(first.summary == "Short & sweet summary")
    // a topic under two schemes is kept with each, and each pair once
    #expect(first.categories == ["Elections", "World", "World"])
    #expect(
      first.categorySchemes == [
        "http://www.nytimes.com/namespaces/keywords/des", "",
        "http://www.nytimes.com/namespaces/keywords/nyt_geo",
      ])
    #expect(first.sourceUrl == "")
    #expect(first.published == millis("2026-10-06T09:14:00Z"))
    #expect(first.html.contains("Full <b>body</b>"))
    #expect(first.imageUrl == "https://example.com/img/a.png")
    #expect(second.guid == "https://example.com/posts/second")
    #expect(second.imageUrl == "https://example.com/thumb.jpg")
    #expect(second.published == 0)
    #expect(second.sourceUrl == "https://news.example.net/world/story")
  }

  @Test("parses Atom")
  func parsesAtom() throws {
    let feed = try parseFeed(
      try fixtureText("atom.xml"), feedUrl: "https://atom.example.org/feed.xml")
    #expect(feed.title == "Atom Example")
    #expect(feed.siteUrl == "https://atom.example.org/")
    #expect(feed.iconUrl == "https://atom.example.org/atom.ico")
    let entry = try #require(feed.entries.first)
    #expect(entry.guid == "tag:atom.example.org,2026:1")
    #expect(entry.url == "https://atom.example.org/entries/1")
    #expect(entry.author == "Grace")
    #expect(entry.html == "<p>Hello</p>")
  }

  @Test("parses JSON Feed")
  func parsesJsonFeed() throws {
    let feed = try parseFeed(
      try fixtureText("feed.json"), feedUrl: "https://json.example.net/feed.json")
    #expect(feed.title == "JSON Example")
    let entry = try #require(feed.entries.first)
    #expect(entry.guid == "42")
    #expect(entry.imageUrl == "https://json.example.net/42.png")
    #expect(entry.author == "Douglas")
  }

  @Test("rejects text that is not a feed")
  func rejectsNonFeeds() {
    #expect(throws: NotAFeedError.self) {
      try parseFeed("<html><body>hi</body></html>", feedUrl: "https://x.test/")
    }
    #expect(throws: NotAFeedError.self) {
      try parseFeed("{not json", feedUrl: "https://x.test/")
    }
  }

  @Test("ids are stable and differ by input")
  func idsAreStable() {
    let feed = feedId("https://example.com/rss")
    #expect(feed.count == 64)
    #expect(entryId(feed, guid: "a") == entryId(feed, guid: "a"))
    #expect(entryId(feed, guid: "a") != entryId(feed, guid: "b"))
    #expect(
      sha256Hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  }

  @Test("only web addresses are kept as links and images")
  func onlyWebAddresses() throws {
    let source = """
      <rss><channel><title>t</title><link>javascript:alert(1)</link>
                  <item><title>x</title><link>javascript:alert(1)</link><guid>g1</guid></item>
                  <item><title>y</title><link>https://ok.example/y</link><enclosure url="data:image/png;base64,AA" type="image/png"/></item>
                  </channel></rss>
      """
    let feed = try parseFeed(source, feedUrl: "https://ok.example/feed")
    #expect(feed.siteUrl == "")
    #expect(feed.entries[0].url == "")
    #expect(feed.entries[1].url == "https://ok.example/y")
    #expect(feed.entries[1].imageUrl == "")
  }

  @Test("a site link survives an Atom link placed before it, and xhtml bodies are not empty")
  func siteLinkAndXhtml() throws {
    let rss = """
      <rss xmlns:atom="http://www.w3.org/2005/Atom"><channel><title>t</title>
                  <atom:link href="https://w.example/feed" rel="self"/><link>https://w.example/</link></channel></rss>
      """
    #expect(try parseFeed(rss, feedUrl: "https://w.example/feed").siteUrl == "https://w.example/")
    let atom = """
      <feed xmlns="http://www.w3.org/2005/Atom"><title>a</title><entry><id>1</id><title>t</title>
                  <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Hello</p><p>there</p></div></content></entry></feed>
      """
    #expect(
      try parseFeed(atom, feedUrl: "https://a.example/feed").entries[0].html.contains("Hello"))
  }

  @Test("items that identify nothing are dropped and untitled ones keep a stable id")
  func itemsThatIdentifyNothing() throws {
    let source = """
      <rss><channel><title>t</title><item><description>no id at all</description></item>
                  <item><title>Same title</title></item></channel></rss>
      """
    let first = try parseFeed(source, feedUrl: "https://x.example/feed")
    let second = try parseFeed(source, feedUrl: "https://x.example/feed")
    #expect(first.entries.count == 1)
    #expect(second.entries[0].guid == first.entries[0].guid)
  }

  @Test("an impossible character code does not spoil the feed")
  func impossibleCharacterCode() throws {
    let source = """
      <rss><channel><title>t</title><item><title>x</title><guid>1</guid>
                  <description><![CDATA[bad &#99999999; and &#x110000; but fine &#233;]]></description></item></channel></rss>
      """
    let feed = try parseFeed(source, feedUrl: "https://x.example/feed")
    #expect(feed.entries.count == 1)
    #expect(feed.entries[0].summary.contains("fine é"))
  }

  @Test("Atom and JSON summaries are the feed's own summary, not the whole body")
  func summariesAreTheFeedsOwn() throws {
    let atom = """
      <feed xmlns="http://www.w3.org/2005/Atom"><title>a</title><entry><id>1</id><title>t</title>
                  <content type="html">&lt;p&gt;long body&lt;/p&gt;</content></entry></feed>
      """
    #expect(try parseFeed(atom, feedUrl: "https://a.example/feed").entries[0].summary == "")
  }

  @Test("dates come from the usual fields and from common time zone names")
  func datesFromUsualFields() throws {
    let source = """
      <rss xmlns:a10="http://www.w3.org/2005/Atom"><channel><title>t</title>
                  <item><title>a</title><guid>a</guid><a10:updated>2026-10-06T09:14:00Z</a10:updated></item>
                  <item><title>b</title><guid>b</guid><pubDate>Tue, 06 Oct 2026 11:14:00 CEST</pubDate></item>
                  <item><title>c</title><guid>c</guid><pubDate>sometime last week</pubDate></item>
                  </channel></rss>
      """
    let entries = try parseFeed(source, feedUrl: "https://x.example/feed").entries
    #expect(entries[0].published == millis("2026-10-06T09:14:00Z"))
    #expect(entries[1].published == millis("2026-10-06T09:14:00Z"))
    #expect(entries[2].published == 0)
  }

  @Test("dates in the forms browsers read")
  func datesInBrowserForms() throws {
    let expected = millis("2026-10-06T09:14:00Z")
    let forms = [
      "Tue, 06 Oct 2026 09:14:00 GMT",
      "Tue, 06 Oct 2026 09:14:00 +0000",
      "Tue, 6 Oct 2026 05:14:00 EDT",
      "Tue, 06 Oct 2026 02:14 PDT",
      "06 Oct 2026 10:14:00 CET",
      "Tue, 06 Oct 26 09:14:00 UT",
      "2026-10-06T09:14:00Z",
      "2026-10-06T11:14:00+02:00",
      "2026-10-06T09:14:00.000Z",
      "2026-10-06 09:14:00",
      "October 6, 2026 9:14 am",
      "Tue Oct 06 2026 11:14:00 GMT+0200 (Central European Summer Time)",
      "10/06/2026 09:14:00",
    ]
    for form in forms {
      #expect(parseFeedDate(form, zone: .gmt) == expected, "\(form)")
    }
    let fiveHours = try #require(TimeZone(secondsFromGMT: 5 * 3600))
    #expect(parseFeedDate("2026-10-06", zone: fiveHours) == millis("2026-10-06T00:00:00Z"))
    #expect(
      parseFeedDate("2026-10-06T09:14:00", zone: fiveHours) == millis("2026-10-06T04:14:00Z"))
    #expect(parseFeedDate("", zone: .gmt) == 0)
    #expect(parseFeedDate("2026-13-45", zone: .gmt) == 0)
    #expect(parseFeedDate("06 Oct 2026 at noon", zone: .gmt) == 0)
  }

  @Test("a JSON Feed item with a numeric id keeps it as its guid")
  func numericJsonId() throws {
    let source =
      #"{"version":"https://jsonfeed.org/version/1.1","items":[{"id":42,"content_text":"x"}]}"#
    let feed = try parseFeed(source, feedUrl: "https://j.example/feed.json")
    #expect(feed.entries.count == 1)
    #expect(feed.entries[0].guid == "42")
  }

  @Test("JSON Feed plain text is shown as text, with its line breaks")
  func jsonPlainText() throws {
    let source =
      #"{"version":"https://jsonfeed.org/version/1.1","items":[{"id":"1","content_text":"Use <b> for bold\nand & more"}]}"#
    #expect(
      try parseFeed(source, feedUrl: "https://j.example/feed.json").entries[0].html
        == "Use &lt;b&gt; for bold<br>and &amp; more")
  }

  @Test("JSON that is not a JSON Feed is not a feed")
  func jsonThatIsNotAFeed() throws {
    #expect(throws: NotAFeedError.self) {
      try parseFeed(#"{"title":"api","data":[1,2]}"#, feedUrl: "https://j.example/api")
    }
    #expect(try parseFeed(#"{"items":[]}"#, feedUrl: "https://j.example/feed.json").entries == [])
  }

  @Test("Atom XHTML content keeps its markup and all its text")
  func atomXhtmlKeepsMarkup() throws {
    let atom = """
      <feed xmlns="http://www.w3.org/2005/Atom"><title>a</title><entry><id>1</id><title>t</title>
                  <content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml"><p>Hello <a href="/x">link</a> &amp; more</p></div></content>
                  <media:content xmlns:media="http://search.yahoo.com/mrss/" url="https://a.example/i.png" medium="image"/></entry></feed>
      """
    let entry = try #require(try parseFeed(atom, feedUrl: "https://a.example/feed").entries.first)
    #expect(entry.html.contains(#"<p>Hello <a href="/x">link</a> &amp; more</p>"#))
    #expect(entry.imageUrl == "https://a.example/i.png")
  }

  @Test("image addresses taken from article HTML have their entities decoded")
  func imageAddressEntities() throws {
    let rss = """
      <rss><channel><title>t</title>
                  <item><guid>1</guid><description><![CDATA[<img src="https://i.example/x.png?w=1&amp;h=2">]]></description></item>
                  <item><guid>2</guid><description>&lt;img src="https://i.example/y.png?w=1&amp;amp;h=2&amp;#38;q=3"&gt;</description></item>
                  <item><guid>3</guid><enclosure type="image/png" url="https://i.example/e.png?w=1&amp;h=2"/></item>
                  </channel></rss>
      """
    #expect(
      try parseFeed(rss, feedUrl: "https://s.example/feed").entries.map(\.imageUrl) == [
        "https://i.example/x.png?w=1&h=2", "https://i.example/y.png?w=1&h=2&q=3",
        "https://i.example/e.png?w=1&h=2",
      ])
  }

  @Test("numeric character references are decoded in titles, authors and topics but not guids")
  func numericReferences() throws {
    let rss = """
      <rss><channel><title>Tom&#8217;s &amp;amp; blog</title>
                  <item><title>It&#8217;s &#x2014; done</title><guid>post&#8217;1</guid><author>Ren&#233;e</author><category>Q&#38;A</category></item>
                  <item><title>Only&#8217;title</title></item>
                  </channel></rss>
      """
    let feed = try parseFeed(rss, feedUrl: "https://s.example/feed")
    #expect(feed.title == "Tom\u{2019}s &amp; blog")
    let first = feed.entries[0]
    let second = feed.entries[1]
    #expect(first.title == "It\u{2019}s \u{2014} done")
    #expect(first.author == "Ren\u{E9}e")
    #expect(first.categories == ["Q&A"])
    #expect(first.guid == "post&#8217;1")
    #expect(second.title == "Only\u{2019}title")
    #expect(second.guid == "Only&#8217;title")
    let atom = """
      <feed xmlns="http://www.w3.org/2005/Atom"><title>A&#8217;s</title><entry><id>1</id><title>B&#8217;s</title><author><name>C&#8217;s</name></author></entry></feed>
      """
    let parsedAtom = try parseFeed(atom, feedUrl: "https://a.example/feed")
    #expect(parsedAtom.title == "A\u{2019}s")
    #expect(parsedAtom.entries[0].title == "B\u{2019}s")
    #expect(parsedAtom.entries[0].author == "C\u{2019}s")
  }

  @Test("an entry id comes from the guid as written, references and all")
  func entryIdFromRawGuid() throws {
    let rss = """
      <rss><channel><title>t</title><item><title>x</title><guid>a&#8217;b</guid></item></channel></rss>
      """
    let entries = try parseFeed(rss, feedUrl: "https://s.example/feed").entries
    #expect(entries.count == 1)
    let guid = entries[0].guid
    #expect(guid == "a&#8217;b")
    #expect(entryId("feed", guid: "a&#8217;b") == entryId("feed", guid: guid))
    #expect(entryId("feed", guid: "a\u{2019}b") != entryId("feed", guid: guid))
  }

  @Test(
    "plain http addresses in a feed are upgraded to https, other schemes dropped, and guids from links are upgraded too"
  )
  func plainHttpUpgraded() throws {
    let rss = """
      <rss><channel><title>t</title><link>http://s.example/</link><image><url>http://s.example/i.png</url></image>
                  <item><title>a</title><link>http://s.example/a</link><enclosure type="image/png" url="http://s.example/e.png"/></item>
                  <item><title>b</title><link>javascript:alert(1)</link>
                  <description><![CDATA[<img src="http://s.example/x.png">]]></description></item>
                  <item><title>c</title><guid>c</guid><link>/c</link></item>
                  </channel></rss>
      """
    let feed = try parseFeed(rss, feedUrl: "http://s.example/feed")
    #expect(feed.siteUrl == "https://s.example/")
    #expect(feed.iconUrl == "https://s.example/i.png")
    let entries = feed.entries
    #expect(entries[0].url == "https://s.example/a")
    #expect(entries[0].guid == "https://s.example/a")
    #expect(entries[0].imageUrl == "https://s.example/e.png")
    #expect(entries[1].url == "")
    #expect(entries[1].imageUrl == "https://s.example/x.png")
    #expect(entries[2].url == "https://s.example/c")
  }

  @Test("links, pictures and the site from a feed are https only")
  func httpsOnlyLinks() throws {
    let rss = """
      <rss><channel><title>t</title><link>http://s.example/</link><image><url>http://s.example/i.png</url></image>
                  <item><guid>1</guid><title>x</title><link>http://s.example/1</link><enclosure type="image/png" url="http://s.example/e.png"/></item>
                  </channel></rss>
      """
    let feed = try parseFeed(rss, feedUrl: "https://s.example/feed")
    #expect(feed.siteUrl == "https://s.example/")
    #expect(feed.iconUrl == "https://s.example/i.png")
    #expect(feed.entries[0].url == "https://s.example/1")
    #expect(feed.entries[0].imageUrl == "https://s.example/e.png")
  }

  @Test("plain text drops tags and decodes entities")
  func plainTextDecodes() {
    #expect(plainText("<p>a &amp; b</p> &lt;c&gt; &#xe9;") == "a & b <c> é")
  }
}
