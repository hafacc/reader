import Foundation

private let hourMs: Int64 = 60 * 60 * 1000
private let dayMs = 24.0 * 60 * 60 * 1000

/// Bins of the hour-of-day factor: one per UTC hour.
public let hoursPerDay = 24

/// Bins of the day-of-week factor: one per UTC day, Monday first.
public let daysPerWeek = 7

/// Bins of the day-of-month factor: one per UTC date, the 1st first.
public let daysPerMonth = 31

/// Pseudo-posts added to every bin when reading a pattern, so an unseen feed is flat and a sparse
/// one stays close to flat.
public let patternSmoothing = 0.1

/// Pseudo-posts added to every bin of the day-of-month factor instead, so that a few posts spread
/// over the dates do not make it lumpy.
public let dayOfMonthSmoothing = 1.0

/// Longest span stepped hour by hour; beyond it each day counts as one.
public let activityStepLimitMs: Int64 = 35 * 24 * 60 * 60 * 1000

/// Refreshes of at most this many feeds fetch them all before returning.
public let smallRefresh = 5

/// Feeds at least this likely to hold news are always waited for.
public let likelyProbability = 0.5

/// Chance of news given to a failing feed that is due again.
public let failingProbability = 0.5

/// Expected feeds with news a refresh may leave to the background, at least.
public let leftOverFeeds = 0.5

/// Share of all expected feeds with news a refresh may leave to the background.
public let leftOverShare = 0.02

// The epoch fell on a Thursday, three days into a week that starts on Monday.
private let epochDayOfWeek: Int64 = 3
private let dayMsWhole: Int64 = 24 * 60 * 60 * 1000

/// Shortest wait between checks of one feed, in milliseconds.
public let minIntervalMs: Int64 = 15 * 60 * 1000

/// Longest wait between checks of one feed, in milliseconds.
public let maxIntervalMs: Int64 = 7 * 24 * 60 * 60 * 1000

/// Chance, per wait, that more items appear than the feed can show.
public let missProbabilityLimit = 1e-4

/// Share of a feed's window counted as usable, since real posts come in clumps rather than
/// evenly.
public let burstMargin = 0.5

/// Window size assumed before any feed has been seen.
private let unknownCapacity = 10

/// Days after which old observations count half as much.
private let halfLifeDays = 60.0

private let maxCapacity = 500
private let searchSteps = 40
private let lanczos = [
  676.5203681218851, -1259.1392167224028, 771.3234287776531,
  -176.6150291621406, 12.507343278686905, -0.13857109526572012,
  9.984369578019572e-6, 1.5056327351493116e-7,
]

/// What is known about how often one feed posts.
///
/// Posts are modeled as a Poisson process whose rate at time `t`, per day, is
/// `rate * hourOfDay(t) * dayOfWeek(t) * dayOfMonth(t)`: `rate` has a Gamma distribution with
/// shape ``alpha`` and rate ``beta``, and each factor is learned from when posts appear and
/// averages one over its period. Each check adds the new items seen and the expected activity of
/// the time they took to appear.
public struct FeedModel: Sendable, Hashable {
  /// Gamma shape: posts seen, plus the prior's.
  public var alpha: Double
  /// Days of observation behind ``alpha``, in expected activity.
  public var beta: Double
  /// Most items the feed has been seen to show at once; zero if unknown.
  public var capacity: Int
  /// Faded post counts by hour of day, day of week and day of month; nil means flat.
  public var pattern: PostingPattern?

  /// A model.
  public init(alpha: Double, beta: Double, capacity: Int, pattern: PostingPattern? = nil) {
    self.alpha = alpha
    self.beta = beta
    self.capacity = capacity
    self.pattern = pattern
  }
}

/// Faded counts of posts in each bin of the three periodic factors, all in UTC.
public struct PostingPattern: Sendable, Hashable {
  /// ``hoursPerDay`` counts, hour 0 first.
  public var hourOfDay: [Double]
  /// ``daysPerWeek`` counts, Monday first.
  public var dayOfWeek: [Double]
  /// ``daysPerMonth`` counts, the 1st first.
  public var dayOfMonth: [Double]

  /// A pattern.
  public init(hourOfDay: [Double], dayOfWeek: [Double], dayOfMonth: [Double]) {
    self.hourOfDay = hourOfDay
    self.dayOfWeek = dayOfWeek
    self.dayOfMonth = dayOfMonth
  }
}

/// Belief before a feed has been seen: about one post a day, weakly held.
public let prior = FeedModel(alpha: 1.0, beta: 1.0, capacity: 0)

private func logGamma(_ value: Double) -> Double {
  if value < 0.5 {
    return log(Double.pi / sin(Double.pi * value)) - logGamma(1 - value)
  } else {
    let shifted = value - 1
    var sum = 0.99999999999980993
    for (index, coefficient) in lanczos.enumerated() {
      sum += coefficient / (shifted + Double(index) + 1)
    }
    let base = shifted + Double(lanczos.count) - 0.5
    return 0.5 * log(2 * Double.pi) + (shifted + 0.5) * log(base) - base + log(sum)
  }
}

/// Fold in a check that found `newItems` between `fromMs` and `toMs`, in a window of
/// `windowSize` (zero for a check that saw no new body, which keeps the window known). Old
/// evidence fades by the elapsed days, `beta` grows by the expected activity in between, and the
/// pattern fades too; its new posts are added with ``learnPattern(_:published:)``.
public func observe(
  _ model: FeedModel, newItems: Int, fromMs: Int64, toMs: Int64, windowSize: Int
) -> FeedModel {
  let elapsedMs = max(0, toMs - fromMs)
  let keep = pow(0.5, Double(elapsedMs) / dayMs / halfLifeDays)
  return FeedModel(
    alpha: prior.alpha + (model.alpha - prior.alpha) * keep + Double(newItems),
    beta: prior.beta + (model.beta - prior.beta) * keep
      + expectedActivity(model, fromMs: fromMs, toMs: toMs),
    capacity: windowSize > 0 ? windowSize : model.capacity,
    pattern: model.pattern.map { pattern in
      updatePattern(pattern, published: [], elapsedMs: elapsedMs)
    }
  )
}

/// Fold in the first look at a feed, using the dates of the items it shows. `published` are
/// millisecond timestamps.
public func observeWindow(_ model: FeedModel, published: [Int64]) -> FeedModel {
  let sorted = published.filter { time in time > 0 }.sorted()
  let span = sorted.last.map { last in last - (sorted.first ?? last) } ?? 0
  let capacity = published.isEmpty ? model.capacity : published.count
  var updated = model
  updated.capacity = capacity
  if span > 0 {
    updated.alpha = model.alpha + Double(sorted.count) - 1
    updated.beta = model.beta + Double(span) / dayMs
  }
  return updated
}

/// Chance that more new items appear within `days` than a window of `capacity` can show, so that
/// some are never seen.
public func missProbability(_ model: FeedModel, days: Double, capacity: Int) -> Double {
  days > 0 ? missProbabilityOver(model, days, capacity) : 0.0
}

private func missProbabilityOver(_ model: FeedModel, _ days: Double, _ capacity: Int) -> Double {
  let stay = model.beta / (model.beta + days)
  let logStay = log(stay)
  let logGo = log(1 - stay)
  let base = logGamma(model.alpha)
  var covered = 0.0
  for count in 0...max(0, capacity) {
    covered += exp(
      logGamma(Double(count) + model.alpha) - base - logGamma(Double(count) + 1.0)
        + model.alpha * logStay + Double(count) * logGo)
  }
  return max(0.0, 1 - covered)
}

/// Longest wait, in milliseconds, from `nowMs` within the minimum and maximum waits for which the
/// chance of missing an item, over the expected activity of that wait, stays under
/// ``missProbabilityLimit``.
public func chooseInterval(_ model: FeedModel, nowMs: Int64) -> Double {
  let known = model.capacity > 0 ? model.capacity : unknownCapacity
  let usable = max(1, Int((Double(min(known, maxCapacity)) * burstMargin).rounded(.down)))
  let factors = patternFactors(model)
  func isSafe(_ waitMs: Double) -> Bool {
    missProbability(
      model, days: activityBetween(factors, Double(nowMs), Double(nowMs) + waitMs),
      capacity: usable) <= missProbabilityLimit
  }
  if !isSafe(Double(minIntervalMs)) {
    return Double(minIntervalMs)
  } else if isSafe(Double(maxIntervalMs)) {
    return Double(maxIntervalMs)
  } else {
    var low = Double(minIntervalMs)
    var high = Double(maxIntervalMs)
    for _ in 0..<searchSteps {
      let middle = (low + high) / 2
      if isSafe(middle) {
        low = middle
      } else {
        high = middle
      }
    }
    return low
  }
}

/// How late a feed's scheduled check may run before a refresh is suggested, in milliseconds. The
/// background refresh is asked for before a feed is due (see ``nextRefreshAt(_:nowMs:setFor:)``),
/// and an open screen checks due feeds every few minutes, so normally only a feed they missed, as
/// when the phone slept, counts.
public let overdueMs = 2 * minIntervalMs

/// Most a background refresh is asked for ahead of a feed's due time, in milliseconds.
public let earlyRefreshMs: Int64 = 60 * 60 * 1000

/// Shortest wait before the next background refresh, in milliseconds.
public let minRefreshWaitMs: Int64 = 9 * 60 * 1000

/// Wait, in milliseconds, before a background refresh whose time has already passed.
public let soonMs: Int64 = 60 * 1000

// A refresh is expected late by up to this share of its wait, up to earlyRefreshMs.
private let refreshLateShare = 0.75

/// How soon a feed must fall due, in milliseconds, for a wake to check it along with the due ones.
public let takeAlongMs: Int64 = 60 * 60 * 1000

/// Share of its wait a feed must have gone before a wake checks it early.
public let takeAlongShare = 0.5

// How far, in milliseconds, a stored next check may be from the model's own wait and still be its
// choice.
private let ownWaitToleranceMs = 1000.0

/// Whether a feed waits as long as its model asks, neither failing nor held to another wait such as
/// the site's, so it may be checked early. The stored model is the one that chose the wait, so the
/// choice can be worked out again.
private func waitsByModel(_ schedule: FeedSchedule) -> Bool {
  let wait = Double(schedule.nextFetch - schedule.lastChecked)
  return schedule.failures == 0
    && schedule.lastChecked > 0
    && abs(wait - chooseInterval(schedule.model, nowMs: schedule.lastChecked))
      <= ownWaitToleranceMs
}

/// Whether a wake may check a feed before it is due: due within ``takeAlongMs``, at least
/// ``takeAlongShare`` of its wait gone, and waiting as long as its model asks.
private func canTakeAlong(_ schedule: FeedSchedule, _ nowMs: Int64) -> Bool {
  let wait = Double(schedule.nextFetch - schedule.lastChecked)
  return schedule.nextFetch <= nowMs + takeAlongMs
    && Double(nowMs - schedule.lastChecked) >= wait * takeAlongShare
    && waitsByModel(schedule)
}

/// The feeds one wake of the background timer checks, in the order given: every due feed and those
/// that may go along with them, so feeds falling due close together take one wake.
public func wakeBatch<Item>(
  _ feeds: [Item], nowMs: Int64, scheduleOf: (Item) -> FeedSchedule
) -> [Item] {
  feeds.filter { feed in
    scheduleOf(feed).nextFetch <= nowMs || canTakeAlong(scheduleOf(feed), nowMs)
  }
}

/// When to ask for the next background refresh, in milliseconds since the epoch; nil with no feeds.
///
/// iOS starts one no sooner than asked, and later as it sees fit, so it is asked for early by the
/// same rule as Android's alarm: by three quarters of the wait, at most ``earlyRefreshMs``, and
/// ``wakeBatch(_:nowMs:scheduleOf:)`` then takes that feed early. A feed that may not be checked
/// early gets its due time itself. A feed counts as due no sooner than ``minIntervalMs`` from now,
/// and no refresh is asked for sooner than ``minRefreshWaitMs``.
///
/// `setFor` is when a refresh is already asked for, if it is: that time stays (see
/// ``restoredRefreshAt(_:nowMs:)``) while it is sooner and a feed could be checked then, so asking
/// again never moves it later for the same feeds.
public func nextRefreshAt(_ schedules: [FeedSchedule], nowMs: Int64, setFor: Int64? = nil) -> Int64?
{
  let wanted = freshRefreshAt(schedules, nowMs)
  if let wanted, let kept = restoredRefreshAt(setFor, nowMs: nowMs), kept < wanted,
    !wakeBatch(schedules, nowMs: kept, scheduleOf: { schedule in schedule }).isEmpty
  {
    return kept
  } else {
    return wanted
  }
}

/// When to ask for a refresh at launch, before any feed is loaded: when it was `setFor`, or
/// ``soonMs`` from now if that has passed; nil if none was asked for.
public func restoredRefreshAt(_ setFor: Int64?, nowMs: Int64) -> Int64? {
  setFor.map { time in max(time, nowMs + soonMs) }
}

private func freshRefreshAt(_ schedules: [FeedSchedule], _ nowMs: Int64) -> Int64? {
  schedules.map { schedule in
    let wait = max(schedule.nextFetch - nowMs, minIntervalMs)
    let asked =
      waitsByModel(schedule)
      ? max(Int64((Double(wait) / (1 + refreshLateShare)).rounded(.up)), wait - earlyRefreshMs)
      : wait
    return nowMs + max(asked, minRefreshWaitMs)
  }.min()
}

/// Chance that a feed has lost items since its last check, having posted more than it can show;
/// zero while it fails, so feeds that may not answer go last.
public func lossProbability(_ schedule: FeedSchedule, nowMs: Int64) -> Double {
  if schedule.failures > 0 {
    return 0
  } else if schedule.lastChecked <= 0 {
    return 1
  } else {
    let model = schedule.model
    return missProbability(
      model, days: expectedActivity(model, fromMs: schedule.lastChecked, toMs: nowMs),
      capacity: model.capacity > 0 ? model.capacity : unknownCapacity)
  }
}

/// When the first of these feeds becomes overdue: the earliest next check plus ``overdueMs``;
/// `Int64.max` when there are none. One pass over the next checks, so the caller can work it out
/// on every change and wait once for it.
public func overdueAt(_ nextChecks: some Sequence<Int64>) -> Int64 {
  nextChecks.min().map { earliest in earliest + overdueMs } ?? Int64.max
}

/// Longest wait after failures, in milliseconds.
public let maxRetryMs: Int64 = 24 * 60 * 60 * 1000

/// Wait after the given number of failures in a row, doubling each time.
public func retryInterval(_ failures: Int) -> Int64 {
  Int64(min(Double(maxRetryMs), Double(minIntervalMs) * pow(2.0, Double(failures))))
}

private let cacheSecondsPattern = Pattern(
  "max-age[ \\t\\n\\u000B\\f\\r]*=[ \\t\\n\\u000B\\f\\r]*([0-9]+)", ignoreCase: true)
private let delaySecondsPattern = Pattern("^[0-9]+$")
private let httpDatePattern = Pattern(
  "^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), [0-9]{2} (?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)"
    + " [0-9]{4} [0-9]{2}:[0-9]{2}:[0-9]{2} GMT$")

/// Seconds a `Retry-After` value asks for: whole decimal seconds, or an HTTP-date
/// (`Sun, 06 Nov 1994 08:49:37 GMT`) from now; zero for anything else.
private func retryAfterSeconds(_ value: String, _ nowMs: Int64) -> Double {
  if delaySecondsPattern.matches(value) {
    return Double(value) ?? 0.0
  } else if httpDatePattern.matches(value) {
    let date = parseFeedDate(value, zone: .gmt)
    return date == 0 ? 0.0 : Double(date - nowMs) / 1000.0
  } else {
    return 0.0
  }
}

/// The time now, in milliseconds since the epoch.
public func currentTimeMillis() -> Int64 {
  Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
}

/// Milliseconds a site asked us to wait, from `Retry-After` (seconds or a date) or
/// `Cache-Control`, given a header lookup; never below zero.
public func hintFromHeaders(_ header: (String) -> String?, nowMs: Int64 = currentTimeMillis())
  -> Int64
{
  let retry = retryAfterSeconds(
    header("Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", nowMs)
  let cache =
    cacheSecondsPattern.firstMatch(in: header("Cache-Control") ?? "")
    .flatMap { match in Double(match.group(1)) } ?? 0.0
  let seconds = max(0.0, retry, cache)
  return Int64(min(Double(maxIntervalMs), seconds * 1000).rounded(.up))
}

/// UTC hour of day, 0 to 23, of a millisecond timestamp.
public func hourOfDay(_ timeMs: Int64) -> Int {
  Int(floorMod(floorDiv(timeMs, hourMs), Int64(hoursPerDay)))
}

/// UTC day of the week, Monday being zero, of a millisecond timestamp.
public func dayOfWeek(_ timeMs: Int64) -> Int {
  Int(floorMod(floorDiv(timeMs, dayMsWhole) + epochDayOfWeek, Int64(daysPerWeek)))
}

/// UTC day of the month, the 1st being zero, of a millisecond timestamp.
public func dayOfMonth(_ timeMs: Int64) -> Int {
  Int(civilFromDays(floorDiv(timeMs, dayMsWhole)).day) - 1
}

/// The quotient rounded toward negative infinity, as Java's `Math.floorDiv` gives it.
func floorDiv(_ dividend: Int64, _ divisor: Int64) -> Int64 {
  let quotient = dividend / divisor
  return (dividend % divisor != 0) && ((dividend < 0) != (divisor < 0)) ? quotient - 1 : quotient
}

/// The remainder with the divisor's sign, as Java's `Math.floorMod` gives it.
func floorMod(_ dividend: Int64, _ divisor: Int64) -> Int64 {
  dividend - floorDiv(dividend, divisor) * divisor
}

private func counts(_ values: [Double]?, _ length: Int) -> [Double] {
  if let values, values.count == length {
    values
  } else {
    [Double](repeating: 0.0, count: length)
  }
}

/// Fade a pattern over `elapsedMs` with the model's half-life and add one post to each factor's
/// bin for each `published` timestamp; unknown dates (zero) are skipped. A missing pattern starts
/// empty.
public func updatePattern(_ pattern: PostingPattern?, published: [Int64], elapsedMs: Int64)
  -> PostingPattern
{
  let keep = pow(0.5, max(0.0, Double(elapsedMs) / dayMs) / halfLifeDays)
  var hours = counts(pattern?.hourOfDay, hoursPerDay).map { count in count * keep }
  var days = counts(pattern?.dayOfWeek, daysPerWeek).map { count in count * keep }
  var dates = counts(pattern?.dayOfMonth, daysPerMonth).map { count in count * keep }
  for time in published where time > 0 {
    // A time of exactly midnight is most likely a date with no time, so it says nothing about the
    // hour.
    if time % dayMsWhole != 0 {
      hours[hourOfDay(time)] += 1.0
    }
    days[dayOfWeek(time)] += 1.0
    dates[dayOfMonth(time)] += 1.0
  }
  return PostingPattern(hourOfDay: hours, dayOfWeek: days, dayOfMonth: dates)
}

/// The model with the posts at `published` added to its pattern, without fading.
public func learnPattern(_ model: FeedModel, published: [Int64]) -> FeedModel {
  var learned = model
  learned.pattern = updatePattern(model.pattern, published: published, elapsedMs: 0)
  return learned
}

/// Relative intensity of each bin of each factor, averaging one per factor.
public struct PatternFactors: Sendable, Hashable {
  /// Per UTC hour.
  public var hourOfDay: [Double]
  /// Per UTC day of the week, Monday first.
  public var dayOfWeek: [Double]
  /// Per UTC date, the 1st first.
  public var dayOfMonth: [Double]

  /// Factors.
  public init(hourOfDay: [Double], dayOfWeek: [Double], dayOfMonth: [Double]) {
    self.hourOfDay = hourOfDay
    self.dayOfWeek = dayOfWeek
    self.dayOfMonth = dayOfMonth
  }
}

private func normalized(_ values: [Double]?, _ length: Int, _ smoothing: Double) -> [Double] {
  let smoothed = counts(values, length).map { count in max(0.0, count) + smoothing }
  let mean = smoothed.reduce(0, +) / Double(length)
  return smoothed.map { count in count / mean }
}

// Days a feed must have been watched, as its model's faded count has them, before its hour, weekday
// and date habits are used; until then each is flat, since a busy feed whose items all fall on one
// day would seem to post on no other. Watching for 3, 14 and 62 days, two or three of each cycle,
// leaves a count of 3, 13 and 44; it settles near 87.
private let hourHabitDays = 3.0
private let weekdayHabitDays = 13.0
private let dateHabitDays = 44.0

/// The factors a model's pattern gives, each bin smoothed and each factor averaging one; a factor
/// is flat until the feed was watched long enough to have learned it.
public func patternFactors(_ model: FeedModel) -> PatternFactors {
  let pattern = model.pattern
  let watchedDays = model.beta - prior.beta
  return PatternFactors(
    hourOfDay: normalized(
      watchedDays >= hourHabitDays ? pattern?.hourOfDay : nil, hoursPerDay, patternSmoothing),
    dayOfWeek: normalized(
      watchedDays >= weekdayHabitDays ? pattern?.dayOfWeek : nil, daysPerWeek, patternSmoothing),
    dayOfMonth: normalized(
      watchedDays >= dateHabitDays ? pattern?.dayOfMonth : nil, daysPerMonth, dayOfMonthSmoothing)
  )
}

private func intensityAt(_ factors: PatternFactors, _ timeMs: Int64) -> Double {
  factors.hourOfDay[hourOfDay(timeMs)] * factors.dayOfWeek[dayOfWeek(timeMs)]
    * factors.dayOfMonth[dayOfMonth(timeMs)]
}

private func activityBetween(_ factors: PatternFactors, _ fromMs: Double, _ toMs: Double)
  -> Double
{
  let hour = Double(hourMs)
  let stepEnd = min(toMs, fromMs + Double(activityStepLimitMs))
  var days = 0.0
  var cursor = fromMs
  while cursor < stepEnd {
    let hourEnd = ((cursor / hour).rounded(.down) + 1) * hour
    let end = min(hourEnd, stepEnd)
    days += (end - cursor) / dayMs * intensityAt(factors, Int64(cursor.rounded(.down)))
    cursor = end
  }
  return days + max(0.0, toMs - stepEnd) / dayMs
}

/// Expected activity from `fromMs` to `toMs`, in days: the integral of the feed's relative posting
/// intensity, stepped hour by hour along UTC hours for up to ``activityStepLimitMs``, each later
/// day counting as one. A flat model gives elapsed days; a backward span gives zero.
public func expectedActivity(_ model: FeedModel, fromMs: Int64, toMs: Int64) -> Double {
  activityBetween(patternFactors(model), Double(fromMs), Double(toMs))
}

/// Chance that a feed has posted at least once since it was last checked:
/// `1 - (beta / (beta + activity))^alpha` over the expected activity in between. A feed never
/// checked (`lastCheckedMs` zero) gets one.
public func newProbability(_ model: FeedModel, lastCheckedMs: Int64, nowMs: Int64) -> Double {
  if lastCheckedMs <= 0 {
    1.0
  } else {
    1
      - pow(
        model.beta
          / (model.beta + expectedActivity(model, fromMs: lastCheckedMs, toMs: nowMs)),
        model.alpha)
  }
}

/// Chance a feed holds news, as a refresh counts it.
public func refreshProbability(_ schedule: FeedSchedule, nowMs: Int64) -> Double {
  if schedule.failures > 0 {
    schedule.nextFetch <= nowMs ? failingProbability : 0.0
  } else {
    newProbability(schedule.model, lastCheckedMs: schedule.lastChecked, nowMs: nowMs)
  }
}

/// Feeds in the order a refresh fetches them.
public struct RefreshPlan<Item> {
  /// Feeds, most likely to hold news first.
  public var ordered: [Item]
  /// Chance each feed in ``ordered`` holds news.
  public var probabilities: [Double]
  /// How many of the first ``ordered`` feeds the refresh waits for.
  public var foreground: Int

  /// A plan.
  public init(ordered: [Item], probabilities: [Double], foreground: Int) {
    self.ordered = ordered
    self.probabilities = probabilities
    self.foreground = foreground
  }
}

extension RefreshPlan: Sendable where Item: Sendable {}
extension RefreshPlan: Equatable where Item: Equatable {}

/// Order feeds for a refresh, most likely to hold news first, and choose how many to wait for.
///
/// The refresh waits for the shortest prefix after which the feeds left hold, in expectation, at
/// most ``leftOverFeeds`` or ``leftOverShare`` of all the expected feeds with news, whichever is
/// more; it always waits for every feed at least ``likelyProbability`` likely. A failing feed
/// counts as ``failingProbability`` when due and zero otherwise. The rest are fetched afterwards.
public func planRefresh<Item>(
  _ feeds: [Item], nowMs: Int64, scheduleOf: (Item) -> FeedSchedule
) -> RefreshPlan<Item> {
  let ranked =
    feeds
    .map { feed in (feed, refreshProbability(scheduleOf(feed), nowMs: nowMs)) }
    .stableSorted { first, second in first.1 > second.1 }
  let probabilities = ranked.map { _, probability in probability }
  let allowance = max(leftOverFeeds, leftOverShare * probabilities.reduce(0, +))
  var foreground = probabilities.count { probability in probability >= likelyProbability }
  var leftOver = probabilities.dropFirst(foreground).reduce(0, +)
  while leftOver > allowance && foreground < probabilities.count {
    leftOver -= probabilities[foreground]
    foreground += 1
  }
  return RefreshPlan(
    ordered: ranked.map { feed, _ in feed }, probabilities: probabilities, foreground: foreground)
}
