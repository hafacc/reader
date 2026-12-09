import Testing

@testable import ReaderCore

struct CheckOutcomeTest {
  private let now = millis("2026-01-05T12:00:00Z")
  private let hour: Int64 = 60 * 60 * 1000
  private var day: Int64 { 24 * hour }
  private let feedUrl = "https://feed.example/rss"

  private func rss(_ guids: [String], built: String = "Mon, 05 Jan 2026 12:00:00 GMT") -> String {
    "<rss><channel><title>Feed</title><link>https://site.example/</link><lastBuildDate>\(built)</lastBuildDate>"
      + guids.map { guid in
        "<item><title>\(guid)</title><guid>\(guid)</guid><link>/\(guid)</link></item>"
      }
      .joined()
      + "</channel></rss>"
  }

  private func answer(
    _ text: String, status: Int = 200, etag: String = "", lastModified: String = "",
    hint: Int64 = 0, url: String = "https://feed.example/rss"
  ) -> FetchOutcome {
    FetchOutcome(
      status: status, text: text, etag: etag, lastModified: lastModified, hint: hint, url: url)
  }

  @Test("a first look hands the whole feed on")
  func firstLook() {
    let result = checkOutcome(
      FeedSchedule(), url: feedUrl, outcome: answer(rss(["a", "b"])), now: now)
    #expect(result.pulled?.entries.map(\.guid) == ["a", "b"])
    #expect(result.schedule.guids == ["a", "b"])
  }

  @Test("a changed body with nothing new is not handed on")
  func changedBodyNothingNew() {
    let first = checkOutcome(
      FeedSchedule(), url: feedUrl, outcome: answer(rss(["a", "b"])), now: now)
    let rebuilt = rss(["a", "b"], built: "Mon, 05 Jan 2026 13:00:00 GMT")
    let second = checkOutcome(
      first.schedule, url: feedUrl, outcome: answer(rebuilt), now: now + hour)
    #expect(second.pulled == nil)
    #expect(second.schedule.hash == sha256Hex(rebuilt))
    let third = checkOutcome(
      second.schedule, url: feedUrl, outcome: answer(rss(["c", "a"])), now: now + 2 * hour)
    #expect(third.pulled?.entries.count == 2)
  }

  @Test("an unchanged body still keeps the answer's new validators")
  func unchangedBodyKeepsValidators() {
    let text = rss(["a"])
    let first = checkOutcome(
      FeedSchedule(), url: feedUrl, outcome: answer(text, etag: "\"1\""), now: now)
    let second = checkOutcome(
      first.schedule, url: feedUrl,
      outcome: answer(text, etag: "\"2\"", lastModified: "Mon, 05 Jan 2026 13:00:00 GMT"),
      now: now + hour)
    #expect(second.pulled == nil)
    #expect(second.schedule.etag == "\"2\"")
    #expect(second.schedule.lastModified == "Mon, 05 Jan 2026 13:00:00 GMT")
  }

  @Test("links resolve against the address after redirects")
  func linksResolveAfterRedirects() {
    let result = checkOutcome(
      FeedSchedule(), url: "http://old.example/feed",
      outcome: answer(rss(["a"]), url: "https://new.example/rss"), now: now)
    #expect(result.pulled?.entries.first?.url == "https://new.example/a")
  }

  @Test("a window of only new items is checked again soon")
  func onlyNewItemsCheckedSoon() {
    let first = checkOutcome(
      FeedSchedule(), url: feedUrl, outcome: answer(rss(["a", "b"])), now: now)
    let outran = checkOutcome(
      first.schedule, url: feedUrl, outcome: answer(rss(["c", "d"])), now: now + day)
    #expect(outran.schedule.nextFetch == now + day + minIntervalMs)
    let partly = checkOutcome(
      first.schedule, url: feedUrl, outcome: answer(rss(["c", "a"])), now: now + day)
    #expect(partly.schedule.nextFetch > now + day + minIntervalMs)
  }

  @Test("a feed refused for not being on https says so")
  func refusedForHttp() {
    let refused = checkOutcome(
      FeedSchedule(), url: feedUrl, outcome: FetchOutcome(status: 0, insecure: true), now: now)
    #expect(refused.schedule.problem == FeedProblem.notHttps.code)
    #expect(refused.schedule.failures == 1)
  }

  @Test("a 304 is a quiet check and an unreadable body a failure")
  func quietAndUnreadable() {
    let known = FeedSchedule(lastChecked: now - hour, hash: "h", guids: ["a"])
    let quiet = checkOutcome(known, url: feedUrl, outcome: answer("", status: 304), now: now)
    #expect(quiet.pulled == nil)
    #expect(quiet.schedule.lastChecked == now)
    #expect(quiet.schedule.failures == 0)
    let broken = checkOutcome(
      known, url: feedUrl, outcome: answer("<html>nope</html>"), now: now)
    #expect(broken.pulled == nil)
    #expect(broken.schedule.failures == 1)
    #expect(broken.schedule.problem == FeedProblem.unreadable.code)
    #expect(broken.schedule.lastChecked == now - hour)
  }

  @Test("new details alone are handed on")
  func newDetailsHandedOn() {
    let first = checkOutcome(FeedSchedule(), url: feedUrl, outcome: answer(rss(["a"])), now: now)
    let renamed = rss(["a"]).replacingOccurrences(
      of: "<title>Feed</title>", with: "<title>New</title>")
    let second = checkOutcome(
      first.schedule, url: feedUrl, outcome: answer(renamed), now: now + hour)
    #expect(second.pulled?.title == "New")
  }

  @Test("a failure waits at least as long as the site asks")
  func failureWaitsForTheSite() {
    let limited = checkOutcome(
      FeedSchedule(), url: feedUrl, outcome: answer("", status: 429, hint: 3 * hour), now: now)
    #expect(limited.schedule.nextFetch == now + 3 * hour)
    #expect(limited.schedule.problem == "status:429")
    let plain = checkOutcome(
      FeedSchedule(), url: feedUrl, outcome: answer("", status: 500), now: now)
    #expect(plain.schedule.nextFetch == now + retryInterval(0))
  }
}
