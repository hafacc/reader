import Foundation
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

  /// A feed of `count` items that has long posted about once a day, last checked `elapsed` ago.
  private func steady(_ count: Int, elapsed: Int64) -> FeedSchedule {
    FeedSchedule(
      model: FeedModel(alpha: 100, beta: 100, capacity: count), lastChecked: now - elapsed,
      hash: "h", guids: (0..<count).map { index in "old-\(index)" })
  }

  /// Check a `steady` feed that now shows its first `kept` items after `added` new ones.
  private func move(_ schedule: FeedSchedule, added: Int, kept: Int, hint: Int64 = 0)
    -> CheckResult
  {
    let guids =
      (0..<added).map { index in "new-\(index)" } + (0..<kept).map { index in "old-\(index)" }
    return checkOutcome(
      schedule, url: feedUrl, outcome: answer(rss(guids), hint: hint), now: now)
  }

  @Test("a check with under half of the last one left halves the wait")
  func thinOverlapHalvesWait() {
    let thin = move(steady(20, elapsed: 4 * hour), added: 11, kept: 9)
    #expect(thin.gap)
    #expect(thin.schedule.nextFetch == now + 2 * hour)
    let asked = move(steady(20, elapsed: 4 * hour), added: 11, kept: 9, hint: 3 * hour)
    #expect(asked.schedule.nextFetch == now + 3 * hour)
    let soon = move(steady(20, elapsed: hour / 3), added: 11, kept: 9)
    #expect(soon.schedule.nextFetch == now + minIntervalMs)
  }

  @Test("a check with enough of the last one left keeps the schedule's wait")
  func enoughOverlapKeepsWait() {
    let checks = [
      move(steady(20, elapsed: 4 * hour), added: 10, kept: 10),
      // showing fewer items is no sign of missing any
      move(steady(20, elapsed: 4 * hour), added: 1, kept: 7),
      move(steady(20, elapsed: 4 * hour), added: 0, kept: 3),
      move(steady(2, elapsed: 4 * hour), added: 1, kept: 1),
    ]
    for check in checks {
      let wait = Int64(chooseInterval(check.schedule.model, nowMs: now))
      #expect(check.schedule.nextFetch == now + wait)
      #expect(!check.gap)
    }
  }

  @Test("only a late check that left a gap probably missed articles")
  func lateWithGap() {
    let schedule = FeedSchedule(nextFetch: now - hour, lastChecked: now - day)
    let gap = CheckResult(schedule: schedule, pulled: nil, gap: true)
    let whole = CheckResult(schedule: schedule, pulled: nil)
    #expect(wasDelayed(schedule, gap, checkedAt: now, offlineAt: 0))
    #expect(!wasDelayed(schedule, gap, checkedAt: now - hour + overdueMs, offlineAt: 0))
    #expect(!wasDelayed(schedule, whole, checkedAt: now, offlineAt: 0))
    #expect(!wasDelayed(schedule, gap, checkedAt: now, offlineAt: now - hour / 2))
    #expect(wasDelayed(schedule, gap, checkedAt: now, offlineAt: now - 2 * hour))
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

  @Test("a check that shares nothing with the last one learns the feed afresh")
  func lostTrackLearnsAfresh() {
    let lost = move(steady(20, elapsed: 7 * day), added: 20, kept: 0)
    let first = move(FeedSchedule(), added: 20, kept: 0)
    #expect(lost.schedule.model == first.schedule.model)
    // a feed that only ever shows one item would never learn anything
    #expect(move(steady(1, elapsed: 7 * day), added: 1, kept: 0).schedule.model.beta > 90)
  }

  /// Post times of a feed that posts 40 times a day, less from 3:00 to 11:00 UTC, over `days` from
  /// `start`.
  private func busyPosts(_ start: Int64, days: Int64) -> [Int64] {
    (0..<days * 48).filter { index in
      index % 2 == 0 || !(3..<11).contains(hourOfDay(start + index * hour / 2))
    }.map { index in start + index * hour / 2 }
  }

  @Test("a busy feed loses no articles whichever weekday it is added on", arguments: 0..<7)
  func newBusyFeedLosesNothing(weekday: Int) {
    let format = Date.VerbatimFormatStyle(
      format: """
        \(weekday: .abbreviated), \(day: .twoDigits) \(month: .abbreviated) \(year: .defaultDigits) \
        \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):00 GMT
        """,
      locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt,
      calendar: Calendar(identifier: .gregorian))
    let start = millis("2026-01-05T00:00:00Z") + Int64(weekday) * (day + 5 * hour)
    let end = start + 20 * day
    let posts = busyPosts(start - day, days: 21)
    var seen: Set<String> = []
    var schedule = FeedSchedule()
    var time = start
    while time < end {
      let items = posts.filter { posted in posted <= time }.suffix(20).map { posted in
        let date = Date(timeIntervalSince1970: Double(posted) / 1000).formatted(format)
        return "<item><title>t</title><guid>\(posted)</guid><pubDate>\(date)</pubDate></item>"
      }
      let body = "<rss><channel><title>F</title>\(items.joined())</channel></rss>"
      schedule = checkOutcome(schedule, url: feedUrl, outcome: answer(body), now: time).schedule
      seen.formUnion(schedule.guids)
      time = schedule.nextFetch
    }
    let missed = posts.filter { posted in
      posted > start && posted < end - day && !seen.contains(String(posted))
    }
    #expect(missed == [])
  }
}
