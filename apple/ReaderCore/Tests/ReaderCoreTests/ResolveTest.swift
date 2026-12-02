import Testing

@testable import ReaderCore

struct ResolveTest {
  private func known(_ address: String) -> [String] {
    HttpUrl(address).map(knownFeedUrls) ?? ["unreadable \(address)"]
  }

  @Test("services with a feed address pattern")
  func servicesWithPatterns() {
    #expect(
      known("https://www.youtube.com/channel/UCBJycsmduvYEL83R_U4JriQ") == [
        "https://www.youtube.com/feeds/videos.xml?channel_id=UCBJycsmduvYEL83R_U4JriQ"
      ])
    #expect(
      known("https://www.youtube.com/playlist?list=PL123") == [
        "https://www.youtube.com/feeds/videos.xml?playlist_id=PL123"
      ])
    #expect(known("https://www.reddit.com/r/rust/") == ["https://www.reddit.com/r/rust/.rss"])
    #expect(
      known("https://github.com/rust-lang/rust") == [
        "https://github.com/rust-lang/rust/releases.atom",
        "https://github.com/rust-lang/rust/commits.atom",
      ])
    #expect(known("https://medium.com/@someone") == ["https://medium.com/feed/@someone"])
    #expect(known("https://writer.medium.com/") == ["https://writer.medium.com/feed"])
    #expect(known("https://staff.tumblr.com/") == ["https://staff.tumblr.com/rss"])
    #expect(
      known("https://bsky.app/profile/someone.bsky.social") == [
        "https://bsky.app/profile/someone.bsky.social/rss"
      ])
    #expect(known("https://mastodon.social/@Gargron") == ["https://mastodon.social/@Gargron.rss"])
  }

  @Test("pages with no known pattern give nothing")
  func noKnownPattern() {
    #expect(known("https://example.com/about") == [])
  }

  @Test("finds feed links in a page head")
  func feedLinksInHead() {
    let html = """
      <head>
                  <link rel="stylesheet" href="/a.css">
                  <link rel="alternate" type="application/rss+xml" title="Posts" href="/posts.xml">
                  <link href='https://other.example/atom?x=1&amp;y=2' type='application/atom+xml' rel='alternate'>
                </head>
      """
    #expect(
      discoverFeedLinks(html, base: "https://example.com/blog/") == [
        "https://example.com/posts.xml", "https://other.example/atom?x=1&y=2",
      ])
  }

  @Test("candidates start with the address itself and drop repeats")
  func candidatesStartWithAddress() {
    let found = feedCandidates("https://example.com/")
    #expect(found.first == "https://example.com/")
    #expect(found.contains("https://example.com/feed"))
    #expect(found.count == Set(found).count)
    let reddit = feedCandidates("https://www.reddit.com/r/rust/")
    #expect(reddit.dropFirst().first == "https://www.reddit.com/r/rust/.rss")
  }

  @Test("finds a site's pictures, touch icons first and web addresses only")
  func sitePictures() {
    let html = """
      <head>
                  <link rel="shortcut icon" href="/old.ico">
                  <link rel="icon" type="image/png" href="/icon.png">
                  <link rel="apple-touch-icon" sizes="180x180" href="/touch.png">
                  <link rel="icon" href="/logo.svg">
                  <link rel="icon" href="javascript:alert(1)">
                  <link rel="stylesheet" href="/a.css">
                </head>
      """
    #expect(
      discoverIconLinks(html, base: "https://example.com/blog/") == [
        "https://example.com/touch.png",
        "https://example.com/logo.svg",
        "https://example.com/icon.png",
        "https://example.com/old.ico",
      ])
    #expect(discoverIconLinks("<head></head>", base: "https://example.com/") == [])
  }

  @Test("finds feed links whose attributes are not quoted")
  func unquotedAttributes() {
    let html = "<head><link rel=alternate type=application/rss+xml href=/index.xml></head>"
    #expect(
      discoverFeedLinks(html, base: "https://example.com/") == ["https://example.com/index.xml"])
  }

  @Test("discovery upgrades http to https and drops other schemes")
  func discoveryUpgrades() {
    let html = """
      <head>
                  <link rel="alternate" type="application/rss+xml" href="http://s.example/rss">
                  <link rel="alternate" type="application/atom+xml" href="javascript:alert(1)">
                  <link rel="icon" href="http://s.example/i.png">
                </head>
      """
    #expect(discoverFeedLinks(html, base: "https://s.example/") == ["https://s.example/rss"])
    #expect(discoverIconLinks(html, base: "https://s.example/") == ["https://s.example/i.png"])
    let found = feedCandidates("http://s.example/blog")
    #expect(found.first == "https://s.example/blog")
    #expect(found.allSatisfy { address in address.hasPrefix("https://") })
    #expect(feedCandidates("ftp://s.example/") == [])
  }

  @Test("http addresses move to https and their default port with them")
  func httpsOnlyMovesPort() {
    #expect(httpsOnly("http://a.example/feed") == "https://a.example/feed")
    #expect(httpsOnly("http://a.example:8080/feed") == "https://a.example:8080/feed")
    #expect(httpsOnly("https://a.example/feed") == "https://a.example/feed")
  }

  @Test("favicons and site addresses come from the origin")
  func faviconsAndSites() {
    #expect(faviconFor("https://example.com:8443/a/b") == "https://example.com:8443/favicon.ico")
    #expect(siteAddress("https://example.com/feed.xml") == "https://example.com/")
    #expect(faviconFor("not an address") == "")
  }
}
