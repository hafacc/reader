import Foundation
import Testing

@testable import ReaderCore

/// Run `work` on a thread with the stack the parsing entry points run on, and wait for it. Without
/// the depth limit, the hostile inputs overflow it.
private func onParsingStack(_ work: @escaping @Sendable () -> Void) {
  let done = DispatchSemaphore(value: 0)
  let thread = Thread {
    work()
    done.signal()
  }
  thread.stackSize = largeStackSize
  thread.start()
  done.wait()
}

/// `depth` nested `tag`s around a picture and some text, closed or not.
private func nested(_ tag: String, _ depth: Int, closed: Bool = true) -> String {
  String(repeating: "<\(tag)>", count: depth) + #"<img src="https://x.example/a.png">deep"#
    + (closed ? String(repeating: "</\(tag)>", count: depth) : "")
}

/// Markup nested far deeper than any real page, closed and not.
private func hostileInputs() -> [String] {
  ["div", "b", "blockquote", "table", "span"].flatMap { tag in
    [nested(tag, 5_000), nested(tag, 50_000), nested(tag, 50_000, closed: false)]
  }
}

/// An RSS feed and an Atom feed with the markup inside an item and its content.
private func hostileFeeds(_ html: String) -> [String] {
  [
    "<rss><channel><title>T</title><item><guid>1</guid><title>A</title>\(html)</item></channel>"
      + "</rss>",
    #"<feed xmlns="http://www.w3.org/2005/Atom"><title>T</title><entry><id>1</id><title>A</title>"#
      + #"<content type="xhtml"><div xmlns="http://www.w3.org/1999/xhtml">\#(html)</div>"#
      + "</content></entry></feed>",
  ]
}

struct DeepHtmlTest {
  @Test("deeply nested article html is cleaned without overflowing the stack")
  func sanitizes() {
    onParsingStack {
      for html in hostileInputs() {
        _ = sanitize(html, baseUrl: "https://x.example/")
      }
    }
  }

  @Test("deeply nested article html gives an excerpt without overflowing the stack")
  func excerpts() {
    onParsingStack {
      for html in hostileInputs() {
        _ = excerpt(html)
      }
    }
  }

  @Test("deeply nested article html gives its pictures without overflowing the stack")
  func pictures() {
    onParsingStack {
      for html in hostileInputs() {
        _ = showsLeadImage("https://y.example/b.png", html)
        _ = aheadPictures("https://y.example/b.png", html)
      }
    }
  }

  @Test("deeply nested feeds parse without overflowing the stack")
  func feeds() {
    onParsingStack {
      for source in hostileInputs().flatMap(hostileFeeds) {
        _ = try? parseFeed(source, feedUrl: "https://x.example/feed")
      }
    }
  }

  @Test("deeply nested OPML and policies parse without overflowing the stack")
  func opmlAndPolicies() {
    onParsingStack {
      for html in hostileInputs() {
        _ = parseOpml(
          String(repeating: "<outline text=\"f\">", count: 50_000)
            + #"<outline xmlUrl="https://x.example/feed"/>"# + html)
        _ = parsePolicy("<p>\(html)</p>")
      }
    }
  }

  @Test("markup nested deeper than the limit is read as its text alone, and a feed not at all")
  func deepMarkupAsText() {
    let html =
      String(repeating: "<div>", count: 2_000) + "a<div>b &amp; c</div>"
      + String(repeating: "</div>", count: 2_000)
    #expect(sanitize(html) == "<p>a b &amp; c</p>")
    #expect(excerpt(nested("blockquote", 2_000)) == "deep")
    for source in hostileFeeds(nested("div", 2_000)) {
      #expect(throws: NotAFeedError.self) {
        try parseFeed(source, feedUrl: "https://x.example/feed")
      }
    }
    let feeds = parseOpml(
      String(repeating: "<outline text=\"f\">", count: 2_000)
        + #"<outline text="a" xmlUrl="https://x.example/feed"/>"#)
    #expect(feeds.map(\.url) == ["https://x.example/feed"])
  }

  @Test("markup up to the limit keeps its markup")
  func keepsDepthUpToLimit() {
    // The document's html and body hold the divs, and the picture is one level below them.
    let clean = sanitize(nested("div", maxElementDepth - 3))
    #expect(clean.components(separatedBy: "<div>").count - 1 == maxElementDepth - 3)
    #expect(clean.contains(#"<img src="https://x.example/a.png" />deep</div>"#))
  }
}
