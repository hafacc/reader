import Foundation
import Testing

@testable import ReaderCore

/// A header lookup over `fields`, ignoring the case of names as HTTP does.
private func headers(_ fields: [String: String] = [:]) -> (String) -> String? {
  { name in
    fields.first { key, _ in key.caseInsensitiveCompare(name) == .orderedSame }?.value
  }
}

private func close(_ first: Double, _ second: Double, _ tolerance: Double) -> Bool {
  abs(first - second) <= tolerance
}

private func average(_ values: [Double]) -> Double {
  values.reduce(0, +) / Double(values.count)
}

struct ScheduleTest {
  private let day: Int64 = 24 * 60 * 60 * 1000
  private let hour: Int64 = 60 * 60 * 1000

  // Monday 5 January 2026, 00:00 UTC.
  private let monday = utc(2026, 1, 5)

  private func poissonTail(_ mean: Double, _ capacity: Int) -> Double {
    var term = exp(-mean)
    var covered = term
    for count in 1...capacity {
      term *= mean / Double(count)
      covered += term
    }
    return 1 - covered
  }

  private func model(_ alpha: Double, _ beta: Double, _ capacity: Int) -> FeedModel {
    FeedModel(alpha: alpha, beta: beta, capacity: capacity)
  }

  private var usable: Int { Int(floor(20 * burstMargin)) }

  @Test("a firmly known rate matches the exact Poisson tail")
  func poissonTailMatches() {
    let model = model(2e6, 1e6, 20)
    for days in [1.0, 3.0, 5.0] {
      #expect(
        close(poissonTail(2 * days, 10), missProbability(model, days: days, capacity: 10), 5e-5))
    }
  }

  @Test("the chosen wait keeps the chance of a miss under the limit")
  func chosenWaitUnderLimit() {
    let model = model(2e6, 1e6, 20)
    let interval = chooseInterval(model, nowMs: monday)
    #expect(
      missProbability(model, days: interval / Double(day), capacity: usable)
        <= missProbabilityLimit * 1.01)
    #expect(
      missProbability(model, days: interval * 1.1 / Double(day), capacity: usable)
        > missProbabilityLimit)
  }

  @Test("busier feeds are checked sooner, larger windows later")
  func busierSooner() {
    let quiet = model(1e4, 1e4, 20)
    let busy = model(1e4, 1e3, 20)
    #expect(chooseInterval(busy, nowMs: monday) < chooseInterval(quiet, nowMs: monday))
    var wide = quiet
    wide.capacity = 100
    #expect(chooseInterval(wide, nowMs: monday) > chooseInterval(quiet, nowMs: monday))
  }

  @Test("waits stay within the bounds")
  func waitsWithinBounds() {
    #expect(chooseInterval(model(1e6, 1.0, 10), nowMs: monday) == Double(minIntervalMs))
    #expect(chooseInterval(model(1.0, 1e6, 500), nowMs: monday) == Double(maxIntervalMs))
  }

  @Test("the first look uses the dates on the items")
  func firstLookUsesDates() {
    let model = observeWindow(prior, published: [day, 3 * day, 5 * day, 7 * day])
    #expect(model.alpha == prior.alpha + 3)
    #expect(model.beta == prior.beta + 6)
    #expect(model.capacity == 4)
    #expect(observeWindow(prior, published: [5, 5]).alpha == prior.alpha)
  }

  @Test("the first look skips undated items but counts them in the window")
  func firstLookSkipsUndated() {
    let dated = [day, 3 * day, 5 * day, 7 * day]
    let withUndated = observeWindow(prior, published: dated + [0])
    let datedOnly = observeWindow(prior, published: dated)
    #expect(withUndated.alpha == datedOnly.alpha)
    #expect(withUndated.beta == datedOnly.beta)
    #expect(withUndated.capacity == 5)
  }

  @Test("checks add what they saw and fade old evidence")
  func checksFade() {
    let first = observe(prior, newItems: 3, fromMs: monday, toMs: monday + 2 * day, windowSize: 10)
    #expect(first.alpha == prior.alpha + 3)
    #expect(close(first.beta, prior.beta + 2, 1e-9))
    let later = observe(
      model(11.0, 11.0, 10), newItems: 0, fromMs: monday, toMs: monday + 60 * day, windowSize: 10)
    #expect(close(later.alpha, 1 + 10 / 2.0, 1e-6))
    #expect(close(later.beta, 1 + 10 / 2.0 + 60, 1e-6))
  }

  @Test("failures back off and reads waits from headers")
  func failuresBackOff() {
    #expect(retryInterval(0) == minIntervalMs)
    #expect(retryInterval(2) == minIntervalMs * 4)
    #expect(retryInterval(50) == maxRetryMs)
    #expect(maxRetryMs == 24 * 60 * 60 * 1000)
    #expect(hintFromHeaders(headers(["Cache-Control": "public, max-age=600"])) == 600_000)
    #expect(hintFromHeaders(headers(["Retry-After": "120"])) == 120_000)
    #expect(hintFromHeaders(headers()) == 0)
  }

  private func httpDate(_ timeMs: Int64) -> String {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = .gmt
    format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    return format.string(from: Date(timeIntervalSince1970: Double(timeMs) / 1000))
  }

  @Test("a Retry-After date is read as the wait until then")
  func retryAfterDate() {
    let now = utc(2026, 1, 5, 12)
    #expect(
      hintFromHeaders(headers(["Retry-After": httpDate(now + 3_600_000)]), nowMs: now) == 3_600_000)
    #expect(hintFromHeaders(headers(["Retry-After": httpDate(now - 3_600_000)]), nowMs: now) == 0)
    #expect(hintFromHeaders(headers(["Retry-After": "soon"]), nowMs: now) == 0)
  }

  @Test("Retry-After is whole seconds or an HTTP date, and nothing else")
  func retryAfterForms() {
    let now = utc(2026, 1, 5, 12)
    #expect(hintFromHeaders(headers(["Retry-After": "1.5"]), nowMs: now) == 0)
    #expect(hintFromHeaders(headers(["Retry-After": "-30"]), nowMs: now) == 0)
    #expect(
      hintFromHeaders(headers(["Retry-After": "Monday, 05-Jan-26 13:00:00 GMT"]), nowMs: now) == 0)
    #expect(
      hintFromHeaders(headers(["Retry-After": "Mon, 05 Jan 2026 13:00:00 GMT"]), nowMs: now)
        == 3_600_000)
  }

  @Test("the window is the one last seen, and quiet checks keep it")
  func windowLastSeen() {
    let model = model(5.0, 5.0, 20)
    #expect(
      observe(model, newItems: 1, fromMs: monday, toMs: monday + day, windowSize: 8).capacity == 8)
    #expect(
      observe(model, newItems: 0, fromMs: monday, toMs: monday + day, windowSize: 0).capacity == 20)
    #expect(observeWindow(model, published: [day, 2 * day, 3 * day]).capacity == 3)
    #expect(observeWindow(model, published: []).capacity == 20)
  }

  @Test("a date without a time of day teaches the day but not the hour")
  func dateWithoutTime() {
    let pattern = updatePattern(nil, published: [monday, monday + 9 * hour], elapsedMs: 0)
    #expect(pattern.hourOfDay[0] == 0.0)
    #expect(pattern.hourOfDay[9] == 1.0)
    #expect(pattern.dayOfWeek[0] == 2.0)
    #expect(pattern.dayOfMonth[4] == 2.0)
  }

  @Test("no time means no chance of a miss")
  func noTimeNoMiss() {
    #expect(missProbability(model(1e6, 1.0, 10), days: 0.0, capacity: 1) == 0.0)
    #expect(missProbability(model(1e6, 1.0, 10), days: -1.0, capacity: 1) == 0.0)
  }

  @Test("a very long requested wait is capped at the longest wait")
  func longWaitCapped() {
    #expect(hintFromHeaders(headers(["Cache-Control": "max-age=31536000"])) == maxIntervalMs)
  }

  private func mondayFeed() -> FeedModel {
    learnPattern(
      model(13.0, 91.0, 4),
      published: (0..<104).map { week in monday - Int64(week) * 7 * day + 9 * hour })
  }

  @Test("bins are UTC hours, days of the week from Monday and dates from the 1st")
  func bins() {
    #expect(hourOfDay(monday + 9 * hour + 59_000) == 9)
    #expect(hourOfDay(monday - hour) == 23)
    #expect(dayOfWeek(monday) == 0)
    #expect(dayOfWeek(monday - hour) == 6)
    #expect(dayOfWeek(0) == 3)
    #expect(dayOfMonth(utc(2026, 1, 1, 23)) == 0)
    #expect(dayOfMonth(utc(2026, 1, 31)) == daysPerMonth - 1)
  }

  // a model watched long enough for every habit to count
  private let watched = FeedModel(alpha: 1, beta: 100, capacity: 0)

  @Test("the factors learn daily, weekly and monthly habits and each average one")
  func factorsLearnHabits() throws {
    let daily = (0..<60).map { index in monday + Int64(index) * day + 14 * hour }
    let weekly = (0..<20).map { week in monday + Int64(week) * 7 * day + 3 * day }
    let monthly = (1...12).map { month in utc(2025, month, 1, 6) }
    let dailyFactors = patternFactors(learnPattern(watched, published: daily))
    let weeklyFactors = patternFactors(learnPattern(watched, published: weekly))
    let monthlyFactors = patternFactors(learnPattern(watched, published: monthly))
    #expect(dailyFactors.hourOfDay[14] > 20)
    #expect(dailyFactors.hourOfDay[3] < 0.05)
    #expect(try #require(dailyFactors.dayOfWeek.max()) < 1.2)
    #expect(weeklyFactors.dayOfWeek[3] > 6)
    #expect(weeklyFactors.dayOfWeek[0] < 0.05)
    #expect(monthlyFactors.dayOfMonth[0] > 8)
    for factors in [dailyFactors, weeklyFactors, monthlyFactors] {
      #expect(close(average(factors.hourOfDay), 1.0, 1e-9))
      #expect(close(average(factors.dayOfWeek), 1.0, 1e-9))
      #expect(close(average(factors.dayOfMonth), 1.0, 1e-9))
    }
  }

  @Test("the day-of-month factor stays near flat with few posts")
  func dayOfMonthNearFlat() throws {
    let weekly = (0..<8).map { week in monday - Int64(week) * 7 * day + 9 * hour }
    let factors = patternFactors(learnPattern(watched, published: weekly))
    #expect(try #require(factors.dayOfMonth.min()) > 0.75)
    #expect(try #require(factors.dayOfMonth.max()) < 1.6)
  }

  @Test("the pattern fades and skips undated posts")
  func patternFades() {
    let pattern = updatePattern(nil, published: [monday + hour, 0, monday + hour], elapsedMs: 0)
    #expect(pattern.hourOfDay[1] == 2.0)
    #expect(pattern.dayOfWeek[0] == 2.0)
    #expect(pattern.dayOfMonth[4] == 2.0)
    let faded = updatePattern(pattern, published: [monday + 2 * hour], elapsedMs: 60 * day)
    #expect(close(faded.hourOfDay[1], 1.0, 1e-9))
    #expect(faded.hourOfDay[2] == 1.0)
  }

  @Test("a flat model's activity is elapsed days, also past the stepped span")
  func flatActivity() {
    #expect(
      close(
        expectedActivity(prior, fromMs: monday, toMs: monday + Int64(3.5 * Double(day))), 3.5, 1e-9)
    )
    #expect(
      close(
        expectedActivity(
          prior, fromMs: monday + Int64(0.3 * Double(hour)), toMs: monday + 50 * day),
        50 - 0.3 / 24, 1e-9))
    #expect(expectedActivity(prior, fromMs: monday, toMs: monday - day) == 0.0)
  }

  @Test("a flat model chooses the same wait as the plain rate")
  func flatSameWait() {
    let model = model(40.0, 20.0, 20)
    let flat = learnPattern(model, published: [])
    let interval = chooseInterval(model, nowMs: monday + 5 * hour)
    #expect(close(chooseInterval(flat, nowMs: monday + 5 * hour), interval, 500.0))
    #expect(
      missProbability(model, days: interval / Double(day), capacity: usable)
        <= missProbabilityLimit * 1.01)
    #expect(close(chooseInterval(model, nowMs: monday + 13 * day), interval, 500.0))
  }

  @Test("a Monday feed sleeps after Monday and is checked soon before the next")
  func mondayFeedSleeps() {
    let model = mondayFeed()
    var flat = model
    flat.pattern = nil
    let afterMonday = chooseInterval(model, nowMs: monday + 12 * hour)
    let beforeMonday = chooseInterval(model, nowMs: monday + 6 * day + 12 * hour)
    let flatAfter = chooseInterval(flat, nowMs: monday + 12 * hour)
    #expect(afterMonday > Double(5 * day))
    #expect(beforeMonday < Double(day))
    #expect(afterMonday > flatAfter)
  }

  @Test("a Monday feed is unlikely on Tuesday and likely the next Monday")
  func mondayFeedLikelihood() {
    let model = mondayFeed()
    var flat = model
    flat.pattern = nil
    let lastChecked = monday + 12 * hour
    let tuesday = newProbability(model, lastCheckedMs: lastChecked, nowMs: lastChecked + day)
    let nextMonday = newProbability(
      model, lastCheckedMs: lastChecked, nowMs: monday + 7 * day + 12 * hour)
    let flatTuesday = newProbability(flat, lastCheckedMs: lastChecked, nowMs: lastChecked + day)
    #expect(tuesday < 0.1, "tuesday \(tuesday)")
    #expect(tuesday < flatTuesday / 2)
    #expect(nextMonday > 0.5, "next Monday \(nextMonday)")
  }

  @Test("the chance of news grows with time and starts at one for new feeds")
  func chanceGrows() {
    let model = model(3.0, 6.0, 10)
    var previous = 0.0
    for days in [0.1, 0.5, 1.0, 3.0, 10.0] {
      let probability = newProbability(
        model, lastCheckedMs: monday, nowMs: monday + Int64(days * Double(day)))
      #expect(probability > previous)
      #expect(probability < 1)
      previous = probability
    }
    #expect(newProbability(model, lastCheckedMs: monday, nowMs: monday) == 0.0)
    #expect(newProbability(model, lastCheckedMs: 0, nowMs: monday) == 1.0)
  }

  private struct TestFeed {
    let id: String
    let schedule: FeedSchedule
  }

  private func feed(
    _ id: String, _ model: FeedModel, _ lastChecked: Int64, failures: Int = 0, nextFetch: Int64 = 0
  ) -> TestFeed {
    TestFeed(
      id: id,
      schedule: FeedSchedule(
        model: model, nextFetch: nextFetch, lastChecked: lastChecked, failures: failures))
  }

  @Test("a refresh waits for likely feeds and leaves unlikely ones")
  func refreshWaitsForLikely() {
    let now = monday + 30 * day
    let daily = model(30.0, 30.0, 10)
    let rare = model(1.0, 200.0, 10)
    let plan = planRefresh(
      (0..<20).map { index in feed("rare\(index)", rare, now - hour) } + [
        feed("daily", daily, now - 2 * day),
        feed("new", daily, 0),
        feed("failing due", daily, now - day, failures: 2, nextFetch: now - 1),
        feed("failing later", daily, now - day, failures: 2, nextFetch: now + hour),
        feed("fresh daily", daily, now - hour),
      ],
      nowMs: now
    ) { item in item.schedule }
    #expect(plan.ordered.prefix(3).map(\.id) == ["new", "daily", "failing due"])
    #expect(plan.ordered.last?.id == "failing later")
    for (first, second) in zip(plan.probabilities, plan.probabilities.dropFirst()) {
      #expect(second <= first)
    }
    let allowance = max(0.5, 0.02 * plan.probabilities.reduce(0, +))
    #expect(plan.probabilities.dropFirst(plan.foreground).reduce(0, +) <= allowance)
    #expect(plan.foreground >= 3)
    #expect(plan.foreground < plan.ordered.count)
    #expect(
      plan.foreground == 3
        || plan.probabilities.dropFirst(plan.foreground - 1).reduce(0, +) > allowance)
  }

  @Test("many middling feeds are all waited for")
  func manyMiddling() {
    let model = model(1.0, 5.0, 10)
    let plan = planRefresh(
      (0..<40).map { index in feed("\(index)", model, monday - day) }, nowMs: monday
    ) { item in item.schedule }
    #expect(plan.foreground > 30)
  }

  @Test("ties keep their given order")
  func tiesKeepOrder() {
    let model = model(1.0, 5.0, 10)
    let plan = planRefresh((0..<6).map { index in feed("\(index)", model, 0) }, nowMs: monday) {
      item in item.schedule
    }
    #expect(plan.ordered.map(\.id) == ["0", "1", "2", "3", "4", "5"])
    #expect(plan.foreground == 6)
  }

  @Test("every check fades the pattern")
  func everyCheckFades() throws {
    let model = learnPattern(prior, published: [monday + hour])
    let faded = observe(model, newItems: 0, fromMs: monday, toMs: monday + 60 * day, windowSize: 10)
    let pattern = try #require(faded.pattern)
    #expect(close(pattern.hourOfDay[1], 0.5, 1e-9))
    #expect(close(pattern.dayOfWeek[0], 0.5, 1e-9))
    #expect(
      observe(prior, newItems: 0, fromMs: monday, toMs: monday + day, windowSize: 10).pattern
        == nil)
  }

  @Test("a refresh ranks a Monday feed by its pattern")
  func refreshRanksMondayFeed() {
    let mondayModel = mondayFeed()
    let flat = model(13.0, 91.0, 4)
    let lastChecked = monday + 7 * day - 2 * day
    func ids(_ nowMs: Int64) -> [String] {
      planRefresh(
        [feed("monday", mondayModel, lastChecked), feed("flat", flat, lastChecked)], nowMs: nowMs
      ) { item in item.schedule }
      .ordered.map(\.id)
    }
    #expect(ids(monday + 7 * day - hour) == ["flat", "monday"])
    #expect(ids(monday + 7 * day + 11 * hour) == ["monday", "flat"])
  }

  @Test("feeds become overdue a while after their earliest next check")
  func overdue() {
    #expect(overdueAt([monday + day, monday, monday + 2 * day]) == monday + overdueMs)
    #expect(overdueAt([0]) == overdueMs)
    #expect(overdueAt([]) == Int64.max)
    #expect(overdueMs == 2 * minIntervalMs)
  }

  @Test("a refresh is suggested only while nothing is checking feeds")
  func refreshSuggested() {
    let feeds = [
      Feed(
        id: "late", url: "https://late.example/feed", title: "Late", siteUrl: "", icon: "",
        renamed: false, folder: "", error: "", schedule: FeedSchedule(nextFetch: monday))
    ]
    #expect(refreshSuggestedAt(ReaderState(feeds: feeds)) == monday + overdueMs)
    #expect(refreshSuggestedAt(ReaderState(feeds: feeds, checking: true)) == Int64.max)
    #expect(refreshSuggestedAt(ReaderState(feeds: feeds, refreshCount: 1)) == Int64.max)
    #expect(refreshSuggestedAt(ReaderState()) == Int64.max)
  }

  @Test("a plain http feed, never checked, is never overdue")
  func plainHttpNeverOverdue() {
    let plain = Feed(
      id: "plain", url: "http://plain.example/feed", title: "Plain", siteUrl: "", icon: "",
      renamed: false, folder: "", error: "", schedule: FeedSchedule(nextFetch: 0))
    #expect(refreshSuggestedAt(ReaderState(feeds: [plain])) == Int64.max)
  }
}
