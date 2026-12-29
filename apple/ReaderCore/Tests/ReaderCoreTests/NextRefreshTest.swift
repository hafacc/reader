import Testing

@testable import ReaderCore

struct NextRefreshTest {
  private let now: Int64 = 1_767_571_200_000
  private let minute: Int64 = 60_000
  private let hour: Int64 = 60 * 60_000
  private let day: Int64 = 24 * 60 * 60_000
  private let steady = FeedModel(alpha: 400, beta: 400, capacity: 20)
  private let quick = FeedModel(alpha: 80_000, beta: 400, capacity: 20)

  /// A feed that waits as long as its model asks, due `dueIn` from now.
  private func waiting(_ model: FeedModel, dueIn: Int64) -> FeedSchedule {
    var lastChecked = now
    for _ in 0..<30 {
      lastChecked = now + dueIn - Int64(chooseInterval(model, nowMs: lastChecked))
    }
    let wait = Int64(chooseInterval(model, nowMs: lastChecked).rounded(.up))
    return FeedSchedule(model: model, nextFetch: lastChecked + wait, lastChecked: lastChecked)
  }

  @Test("a refresh is asked for before a feed is due, when it can already be checked")
  func askedForEarly() throws {
    for rate in [0.01, 1, 5, 20, 40, 200] {
      let model = FeedModel(alpha: 400 * rate, beta: 400, capacity: 20)
      let whole = chooseInterval(model, nowMs: now)
      for share in [0.02, 0.3, 0.6, 1] {
        let schedule = waiting(model, dueIn: Int64(whole * share))
        let next = try #require(nextRefreshAt([schedule], nowMs: now))
        #expect(next <= max(schedule.nextFetch, now + minIntervalMs))
        #expect(next >= now + minRefreshWaitMs)
        #expect(wakeBatch([schedule], nowMs: next) { feed in feed }.count == 1)
      }
    }
  }

  @Test("a feed that may not be checked early gets its due time")
  func heldFeedsAtDueTime() throws {
    let slow = waiting(steady, dueIn: 10 * hour)
    let early = try #require(nextRefreshAt([slow], nowMs: now))
    #expect(abs(early - now - 9 * hour) <= 2)
    var failing = slow
    failing.failures = 1
    #expect(nextRefreshAt([failing], nowMs: now) == failing.nextFetch)
    var asked = slow
    asked.nextFetch += day
    #expect(nextRefreshAt([asked], nowMs: now) == asked.nextFetch)
  }

  @Test("at launch the refresh keeps its time, or comes soon once that has passed")
  func restoredAtLaunch() {
    #expect(restoredRefreshAt(nil, nowMs: now) == nil)
    #expect(restoredRefreshAt(now + hour, nowMs: now) == now + hour)
    #expect(restoredRefreshAt(now - hour, nowMs: now) == now + soonMs)
    let due = FeedSchedule(nextFetch: now - hour, lastChecked: now - day)
    #expect(nextRefreshAt([due], nowMs: now, setFor: now - hour) == now + soonMs)
  }

  @Test("asking again never moves the refresh later for the same feeds")
  func neverLater() throws {
    let overdue = FeedSchedule(nextFetch: now - hour, lastChecked: now - day)
    for schedule in [
      waiting(steady, dueIn: 10 * hour), waiting(quick, dueIn: 20 * minute), overdue,
    ] {
      let first = try #require(nextRefreshAt([schedule], nowMs: now))
      var set = first
      for later in Int64(1)...20 {
        let time = now + (first - now) * later / 25
        set = try #require(nextRefreshAt([schedule], nowMs: time, setFor: set))
        #expect(set <= first)
      }
    }
  }

  @Test("a refresh that would find nothing moves on, and a sooner feed brings it forward")
  func movesWhenItShould() {
    let slow = waiting(steady, dueIn: 10 * hour)
    let fresh = nextRefreshAt([slow], nowMs: now)
    #expect(nextRefreshAt([slow], nowMs: now, setFor: now + hour) == fresh)
    #expect(nextRefreshAt([slow], nowMs: now, setFor: now - hour) == fresh)
    let failing = FeedSchedule(nextFetch: now + 2 * hour, lastChecked: now - hour, failures: 2)
    #expect(nextRefreshAt([slow, failing], nowMs: now, setFor: now + 9 * hour) == now + 2 * hour)
    #expect(nextRefreshAt([], nowMs: now, setFor: now + hour) == nil)
  }

  @Test("feeds likeliest to have lost articles go first and failing ones last")
  func likeliestLossFirst() {
    let never = FeedSchedule()
    let late = FeedSchedule(
      model: FeedModel(alpha: 16_000, beta: 400, capacity: 20), lastChecked: now - 12 * hour)
    let calm = FeedSchedule(model: steady, lastChecked: now - 12 * hour)
    var failing = late
    failing.failures = 1
    let ordered = [failing, calm, late, never].sorted { left, right in
      lossProbability(left, nowMs: now) > lossProbability(right, nowMs: now)
    }
    #expect(ordered == [never, late, calm, failing])
  }
}
