#if DEBUG
  import Foundation
  import ReaderCore
  import ReaderSync

  /// Made-up feeds and articles for the demo, all at `example.com` and `example.org`.
  enum DemoData {
    /// A demo feed's details.
    private struct FeedSpec {
      let key: String
      let url: String
      let title: String
      let site: String
      let folder: String
      var failing = false
    }

    private static let feedSpecs = [
      FeedSpec(
        key: "harbor", url: "https://news.example.com/feed.xml", title: "Harbor Daily",
        site: "https://news.example.com", folder: "News"),
      FeedSpec(
        key: "metro", url: "https://metro.example.org/rss", title: "Metro Wire",
        site: "https://metro.example.org", folder: "News"),
      FeedSpec(
        key: "circuit", url: "https://circuit.example.com/atom.xml", title: "Circuit Notes",
        site: "https://circuit.example.com", folder: "Tech"),
      FeedSpec(
        key: "bytes", url: "https://bytes.example.org/feed", title: "Byte Ledger",
        site: "https://bytes.example.org", folder: "Tech"),
      FeedSpec(
        key: "kitchen", url: "https://kitchen.example.com/feed", title: "Slow Kitchen",
        site: "https://kitchen.example.com", folder: ""),
      FeedSpec(
        key: "field", url: "https://field.example.org/feed.json", title: "Field Journal",
        site: "https://field.example.org", folder: ""),
      FeedSpec(
        key: "comics", url: "https://comics.example.com/rss", title: "Weekend Comics",
        site: "https://comics.example.com", folder: ""),
      FeedSpec(
        key: "signal", url: "https://signal.example.org/feed", title: "Quiet Signal",
        site: "https://signal.example.org", folder: "", failing: true),
    ]

    /// A demo article's details.
    private struct ArticleSpec {
      let feed: String
      let path: String
      let title: String
      let hoursAgo: Double
      var read = false
      var starred = false
      var topics: [String] = []
      var picture = ""
      var author = ""
      let excerpt: String
      var body = ""
    }

    private static let paragraph = """
      <p>Morning light came in low over the water as crews checked the last of the cables. \
      Nobody on the pier seemed in a hurry; the work had taken three seasons, and one more hour \
      would not change much. A gull walked the railing, inspecting each bolt as if it had signed \
      off on the plans itself.</p>
      """

    private static let articles: [ArticleSpec] = [
      ArticleSpec(
        feed: "harbor", path: "/world/europe/2026/12/02/old-bridge-reopens",
        title: "The old harbor bridge reopens after three years of repairs", hoursAgo: 1.2,
        topics: ["City", "Transport"], picture: "harbor", author: "Ines Varga",
        excerpt:
          "Cyclists were first across at dawn, followed by a brass band that had rehearsed for weeks.",
        body: """
          <p>Cyclists were first across at dawn, followed by a brass band that had rehearsed for \
          weeks and played, by most accounts, very nearly in time.</p>
          \(paragraph)
          <blockquote><p>“We kept the old railings,” the lead engineer said. “People lean on \
          them to watch the boats. That matters more than you would think.”</p></blockquote>
          <h2>What changed</h2>
          <ul><li>New deck boards of recycled oak</li><li>Wider lanes for bicycles</li>\
          <li>Lights that dim after midnight for the birds</li></ul>
          <p>The bridge will close again for one weekend in spring for a final inspection.</p>
          """),
      ArticleSpec(
        feed: "harbor", path: "/world/asia/2026/12/01/lantern-festival-returns",
        title: "Lantern festival returns to the river towns", hoursAgo: 5,
        topics: ["Culture", "Travel"], picture: "night",
        excerpt: "Paper boats, slow music and a sky full of small lights after a quiet year."),
      ArticleSpec(
        feed: "harbor", path: "/science/space/2026/12/01/comet-visible-this-week",
        title: "A faint comet is visible this week, if you know where to look", hoursAgo: 9,
        starred: true, topics: ["Science", "Space"], picture: "glacier",
        excerpt:
          "Binoculars help. Look north-east an hour before sunrise, just under the bright star.",
        body: """
          <p>Binoculars help. Look north-east an hour before sunrise, just under the bright \
          star that sailors once steered by.</p>
          <figure><img src="\(DemoPictures.picture("glacier"))" width="560" \
          alt="A pale sky over blue ice"><figcaption>The sky over the observatory on Monday.\
          </figcaption></figure>
          <p>The comet will fade by the weekend as it swings away from the sun.</p>
          """),
      ArticleSpec(
        feed: "harbor", path: "/science/health/2026/11/30/walking-study",
        title: "Short walks after meals help more than one long one, study finds", hoursAgo: 20,
        read: true, topics: ["Science", "Health"],
        excerpt: "Ten minutes after each meal beat a single half-hour walk in the evening."),
      ArticleSpec(
        feed: "harbor", path: "/sports/sailing/2026/11/30/regatta-results",
        title: "Underdog crew takes the winter regatta in a light wind", hoursAgo: 26,
        topics: ["Sports"], picture: "dunes",
        excerpt: "A borrowed boat, a patched sail and a crew of four friends from the rowing club."),
      ArticleSpec(
        feed: "harbor", path: "/sports/running/2026/11/29/harbor-run",
        title: "Harbor run raises funds for the new lifeboat", hoursAgo: 50, read: true,
        topics: ["Sports", "City"],
        excerpt: "More than two thousand runners took the coastal route on Sunday."),
      ArticleSpec(
        feed: "harbor", path: "/opinion/2026/11/29/in-praise-of-ferries",
        title: "In praise of the slow ferry", hoursAgo: 58, topics: ["Opinion", "Transport"],
        excerpt: "Forty minutes on deck is the best part of anyone's commute."),
      ArticleSpec(
        feed: "metro", path: "/2026/12/02/night-trams",
        title: "Night trams will run every twenty minutes from January", hoursAgo: 2.5,
        topics: ["Transport", "City"],
        excerpt: "The trial on two lines was popular enough to extend to the whole network."),
      ArticleSpec(
        feed: "metro", path: "/2026/12/01/library-hours",
        title: "Central library opens on Sundays again", hoursAgo: 14, read: true,
        topics: ["City", "Culture"],
        excerpt: "Volunteers will run the reading room; the café stays closed for now."),
      ArticleSpec(
        feed: "metro", path: "/2026/11/30/market-square",
        title: "Market square gets its trees back", hoursAgo: 30, topics: ["City"],
        picture: "orchard", excerpt: "Twenty-four lindens, chosen for shade and for the bees."),
      ArticleSpec(
        feed: "circuit", path: "/posts/tiny-computers",
        title: "Tiny computers, big patience: a weekend with a single-board server",
        hoursAgo: 3, starred: true, topics: ["Hardware", "Self-hosting"], author: "Dee Okafor",
        excerpt: "It serves my photos, my notes and, apparently, my neighbor's printer.",
        body: """
          <p>It serves my photos, my notes and, apparently, my neighbor's printer. Here is \
          what a weekend of tinkering taught me.</p>
          <h2>The setup</h2>
          <pre><code>$ uptime
           10:42  up 31 days,  2 users,  load average: 0.08 0.05 0.01</code></pre>
          <p>Thirty-one days without a restart is a personal record. The trick was a better \
          power supply and fewer clever ideas.</p>
          <table><tr><th>Part</th><th>Cost</th></tr><tr><td>Board</td><td>$45</td></tr>\
          <tr><td>Case</td><td>$12</td></tr><tr><td>Disk</td><td>$60</td></tr></table>
          """),
      ArticleSpec(
        feed: "circuit", path: "/posts/keyboard-repair",
        title: "Repairing a keyboard from 1989, one spring at a time", hoursAgo: 28,
        read: true, topics: ["Hardware", "Repair"], picture: "dunes",
        excerpt: "A box of springs, a pair of tweezers and a long evening."),
      ArticleSpec(
        feed: "bytes", path: "/2026/12/01/plain-text",
        title: "Why I keep my notes in plain text", hoursAgo: 7, topics: ["Writing", "Tools"],
        excerpt: "Files outlive apps. Mine have survived four laptops and two phones."),
      ArticleSpec(
        feed: "bytes", path: "/2026/11/29/small-feeds",
        title: "Feeds are still the best way to follow small sites", hoursAgo: 46,
        topics: ["Web", "Tools"],
        excerpt: "No algorithm, no account, just the sites you chose, in the order they posted."),
      ArticleSpec(
        feed: "bytes", path: "/2026/11/27/color-schemes",
        title: "A dark theme is more than inverted colors", hoursAgo: 96, read: true,
        topics: ["Design", "Web"],
        excerpt: "Shadows turn into lighter surfaces, and pure black is rarely the answer."),
      ArticleSpec(
        feed: "kitchen", path: "/recipes/winter-soup",
        title: "A winter soup that tastes better on the second day", hoursAgo: 4,
        starred: true, topics: ["Recipes", "Soup"], picture: "meadow", author: "Marta Lind",
        excerpt: "Roast the squash first. Everything else can wait.",
        body: """
          <p>Roast the squash first. Everything else can wait, and nothing else matters as much.</p>
          <img src="\(DemoPictures.picture("meadow"))" width="640" alt="">
          <h3>You will need</h3>
          <ol><li>One small squash</li><li>Two onions</li><li>A spoon of miso</li>\
          <li>Stock, as much as the pot holds</li></ol>
          <p>Simmer for forty minutes, blend half, and leave it overnight if you can.</p>
          """),
      ArticleSpec(
        feed: "kitchen", path: "/recipes/rye-bread",
        title: "The forgiving rye loaf", hoursAgo: 52, read: true, topics: ["Recipes", "Baking"],
        excerpt: "Dense, dark and nearly impossible to get wrong."),
      ArticleSpec(
        feed: "field", path: "/2026/12/02/frost",
        title: "First frost on the high meadow", hoursAgo: 0.6, topics: ["Photos", "Seasons"],
        picture: "meadow",
        excerpt: "Up before the sun to catch the grass while it was still white.",
        body: """
          <p>Up before the sun to catch the grass while it was still white.</p>
          <img src="\(DemoPictures.picture("meadow"))" width="640" alt="Frosted grass under a \
          pale sky" title="The light lasted about four minutes.">
          <p>By eight the frost had gone and the cows had opinions about my tripod.</p>
          """),
      ArticleSpec(
        feed: "field", path: "/2026/11/28/orchard",
        title: "The orchard in its last colors", hoursAgo: 110, topics: ["Photos", "Seasons"],
        picture: "orchard", excerpt: "A few apples still holding on, and a very patient robin."),
      ArticleSpec(
        feed: "comics", path: "/strips/412",
        title: "Strip 412: Automatic", hoursAgo: 8, topics: ["Comics"], picture: "comic",
        excerpt: "Some things are better when you don't have to remember them.",
        body: """
          <p><img src="\(DemoPictures.picture("comic"))" width="600" alt="Three panels" \
          title="She has been refreshing by hand since 2009. Nobody told her."></p>
          """),
      ArticleSpec(
        feed: "comics", path: "/strips/411", title: "Strip 411: Unsubscribe", hoursAgo: 176,
        read: true, topics: ["Comics"], excerpt: "A love story in three panels."),
      ArticleSpec(
        feed: "signal", path: "/posts/last-transmission", title: "Notes on a quiet week",
        hoursAgo: 300, read: true, topics: ["Notes"],
        excerpt: "Not much to say, which is its own kind of news."),
    ]

    private static let now = Int64(Date.now.timeIntervalSince1970 * 1000)

    /// The demo's feeds; Quiet Signal keeps failing.
    static func feeds() -> [Feed] {
      feedSpecs.map { spec in
        Feed(
          id: feedId(spec.url), url: spec.url, title: spec.title, siteUrl: spec.site,
          icon: DemoPictures.icon(spec.key), renamed: false, folder: spec.folder,
          error: spec.failing ? FeedProblem.status(503).code : "",
          schedule: FeedSchedule(
            nextFetch: now + 3_600_000 * (spec.failing ? 1 : 6),
            lastChecked: now - 600_000, failures: spec.failing ? 3 : 0,
            problem: spec.failing ? FeedProblem.status(503).code : ""),
          updatedAt: now)
      }
    }

    private static func spec(_ key: String) -> FeedSpec {
      feedSpecs.first { spec in spec.key == key } ?? feedSpecs[0]
    }

    /// The demo's articles with their bodies, by entry id.
    static func entries() -> (entries: [Entry], bodies: [String: String]) {
      var entries: [Entry] = []
      var bodies: [String: String] = [:]
      for (position, article) in articles.enumerated() {
        let feed = spec(article.feed)
        let id = feedId(feed.url)
        let link = feed.site + article.path
        let entry = Entry(
          id: entryId(id, guid: link), feedId: id, guid: link, title: article.title, url: link,
          published: now - Int64(article.hoursAgo * 3_600_000), dated: true,
          author: article.author,
          imageUrl: article.picture.isEmpty ? "" : DemoPictures.picture(article.picture),
          excerpt: article.excerpt, summary: article.excerpt, categories: article.topics,
          read: article.read, starred: article.starred,
          addedAt: now - Int64(article.hoursAgo * 3_600_000), position: position, updatedAt: now)
        entries.append(entry)
        bodies[entry.id] =
          article.body.isEmpty
          ? "<p>\(article.excerpt)</p>\(paragraph)\(paragraph)" : article.body
      }
      return (entries, bodies)
    }

    /// Harbor Daily's words and one topic turned off, so its filters hide something.
    static func settings() -> [String: SavedSettings] {
      let harbor = feedId(spec("harbor").url)
      return [
        "feed:\(harbor)": SavedSettings(
          ViewSettings(hideWords: ["horoscope", "celebrity"], offTopics: ["Opinion"]),
          updatedAt: now)
      ]
    }

    private static let gardenFeed = """
      <?xml version="1.0" encoding="UTF-8"?>
      <rss version="2.0"><channel><title>Garden Plot</title>
      <link>https://garden.example.org/</link><description>Notes from a small garden</description>
      <item><title>Planting garlic before the ground freezes</title>
      <link>https://garden.example.org/2026/garlic</link>
      <guid>https://garden.example.org/2026/garlic</guid>
      <pubDate>Tue, 01 Dec 2026 08:00:00 GMT</pubDate><category>Vegetables</category>
      <description>Pointy end up, two knuckles deep, and then forget about it until spring.</description>
      </item>
      <item><title>The compost is finally warm</title>
      <link>https://garden.example.org/2026/compost</link>
      <guid>https://garden.example.org/2026/compost</guid>
      <pubDate>Sat, 28 Nov 2026 08:00:00 GMT</pubDate><category>Soil</category>
      <description>Steam on a cold morning is the best sign of all.</description></item>
      </channel></rss>
      """

    private static let searchAnswer = """
      {"results": [
      {"feedId": "feed/https://garden.example.org/feed", "title": "Garden Plot",
       "description": "Notes from a small garden.", "subscribers": 1204,
       "iconUrl": "\(DemoPictures.icon("garden"))", "website": "https://garden.example.org"},
      {"feedId": "feed/https://bakery.example.com/feed", "title": "Corner Bakery",
       "description": "Bread, pastry and the occasional disaster.", "subscribers": 389,
       "iconUrl": "\(DemoPictures.icon("bakery"))", "website": "https://bakery.example.com"}
      ]}
      """

    /// Answers the demo's fetches without the network: its feeds are unchanged, Quiet Signal
    /// fails, Garden Plot can be added, and searches find two made-up feeds.
    static let fetcher = FunctionFeedFetcher { url, _, _, _ in
      if url.contains("feedly.com") {
        return FetchOutcome(status: 200, text: searchAnswer, url: url)
      } else if url.hasPrefix("https://garden.example.org")
        || url.hasPrefix("https://bakery.example.com")
      {
        return FetchOutcome(status: 200, text: gardenFeed, url: url)
      } else if url.hasPrefix("https://signal.example.org") {
        return FetchOutcome(status: 503, url: url)
      } else if feedSpecs.contains(where: { spec in spec.url == url }) {
        return FetchOutcome(status: 304, url: url)
      } else {
        return FetchOutcome(status: 404, url: url)
      }
    }
  }
#endif
