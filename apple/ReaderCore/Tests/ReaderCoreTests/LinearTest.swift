import Foundation
import Testing

@testable import ReaderCore

private let smallLength = 4000
private let growthFactor = 8
// growing with the square would take 64 times as long
private let mostGrowth = 28.0

/// Processor time of a call in seconds, which other work does not add to; the least of a few.
private func cost(_ tries: Int, _ run: () -> Void) -> Double {
  func now() -> Double {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
  }
  return (0..<tries).map { _ in
    let before = now()
    run()
    return now() - before
  }.min() ?? 0
}

/// How many times as long `run` takes with `growthFactor` times the text.
private func growth(_ run: (_ length: Int) -> Void) -> Double {
  let small = max(0.0005, cost(5) { run(smallLength) })
  return cost(2) { run(smallLength * growthFactor) } / small
}

/// Reading a hostile feed or page takes time in proportion to its length.
@Suite(.serialized)
struct LinearTest {
  @Test(
    "a description of the same markup over and over is read in time",
    arguments: [
      "<", "<img ", "<img src=\"", "<img src='", "<img width=\"1\" ", "<img srcset='a,,", "&#1",
      "&#x", "&a", "a  ", "<b>", "</b>", "\r",
    ])
  func description(part: String) {
    #expect(
      growth { length in
        let body = "<![CDATA[a\(String(repeating: part, count: length))b]]>"
        _ = try? parseFeed(
          "<rss><channel><item><guid>1</guid><description>\(body)</description></item></channel></rss>",
          feedUrl: "https://a.example/feed")
      } < mostGrowth)
  }

  @Test(
    "an entry of the same tag over and over is read in time",
    arguments: ["<content type='xhtml'>", "<content ", "<title>", "</title>", "<", "<b> </b>"])
  func entry(part: String) {
    #expect(
      growth { length in
        _ = try? parseFeed(
          "<feed><entry><id>1</id>\(String(repeating: part, count: length))</entry></feed>",
          feedUrl: "https://a.example/feed")
      } < mostGrowth)
  }

  @Test(
    "a page of the same markup over and over is read in time",
    arguments: ["<link ", "<link rel='", "a", "a="])
  func page(part: String) {
    #expect(
      growth { length in
        let markup = "<link \(String(repeating: part, count: length))"
        _ = discoverFeedLinks(markup, base: "https://a.example/")
        _ = discoverIconLinks(markup + ">", base: "https://a.example/")
      } < mostGrowth)
  }

  @Test(
    "an article of the same markup over and over is cleaned and shortened in time",
    arguments: ["<", "<img ", "<img alt='", "<b>", "</b>", "<p>", "a  ", "<a href=x>"])
  func article(part: String) {
    #expect(
      growth { length in
        let html = "a\(String(repeating: part, count: length))b"
        _ = sanitize(html, baseUrl: "https://a.example/")
        _ = excerpt(html)
      } < mostGrowth)
  }
}
