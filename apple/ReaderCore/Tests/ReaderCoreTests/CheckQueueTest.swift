import Foundation
import Synchronization
import Testing

@testable import ReaderCore

private let limits = QueueLimits(
  concurrency: 3, perHost: 2, fullTimeoutMs: 20_000, saveBatch: 4, saveIntervalMs: 5000)

private func feed(_ id: String, host: String? = nil) -> Feed {
  Feed(
    id: id, url: "https://\(host ?? "\(id).example")/feed", title: id, siteUrl: "", icon: "",
    renamed: false, folder: "", error: "")
}

private func done(_ feed: Feed) -> FinishedCheck {
  FinishedCheck(
    feed: feed, result: CheckResult(schedule: FeedSchedule(lastChecked: 1), pulled: nil),
    checkedAt: 1)
}

private struct Broken: Error {}

/// What the harness has seen, and the work it holds until the test lets it run.
private final class HarnessState: Sendable {
  struct Call {
    let feedId: String
    let timeoutMs: Int64
    var answer: CheckedContinuation<FinishedCheck?, any Error>?
  }

  struct State {
    var calls: [Call] = []
    var saves: [[String]] = []
    var busyReports: [Bool] = []
    var now: Int64 = 1_000_000
    var timers: [(at: Int64, callback: @Sendable () -> Void)] = []
    /// Work the queue launched that has not started yet.
    var pending: [@Sendable () async -> Void] = []
    /// Tasks running that have not finished or parked waiting for an answer.
    var active = 0
  }

  let state = Mutex(State())
}

/// A queue over fake fetches, saves and timers, with a clock moved by hand; mirrors the harness in
/// queue.test.ts. The work the queue launches runs one task at a time, in the order launched, and
/// only inside ``settle()``, as on Kotlin's test dispatcher, so the order of checks is fixed.
private final class Harness: Sendable {
  let recorded = HarnessState()
  let queue: CheckQueue

  init(_ feeds: [Feed], limits: QueueLimits = limits) {
    let recorded = self.recorded
    var byId: [String: Feed] = [:]
    for item in feeds {
      byId[item.id] = item
    }
    let known = byId
    queue = CheckQueue(
      clock: { recorded.state.withLock { current in current.now } },
      feedOf: { id in known[id] },
      check: { item, timeoutMs in
        try await withCheckedThrowingContinuation { continuation in
          recorded.state.withLock { current in
            current.calls.append(
              HarnessState.Call(feedId: item.id, timeoutMs: timeoutMs, answer: continuation))
            current.active -= 1
          }
        }
      },
      save: { batch in
        recorded.state.withLock { current in
          current.saves.append(batch.map { finished in finished.feed.id })
        }
      },
      limits: limits,
      setTimer: { delayMs, callback in
        recorded.state.withLock { current in
          current.timers.append((at: current.now + delayMs, callback: callback))
        }
      },
      onBusy: { busy in recorded.state.withLock { current in current.busyReports.append(busy) } },
      launch: { work in recorded.state.withLock { current in current.pending.append(work) } }
    )
  }

  var calls: [(feedId: String, timeoutMs: Int64)] {
    recorded.state.withLock { current in
      current.calls.map { call in (call.feedId, call.timeoutMs) }
    }
  }

  var callIds: [String] { calls.map(\.feedId) }

  var saves: [[String]] { recorded.state.withLock { current in current.saves } }

  var busyReports: [Bool] { recorded.state.withLock { current in current.busyReports } }

  /// Run launched work, one task at a time, until all of it has finished or waits for an answer.
  func settle() async {
    while true {
      while recorded.state.withLock({ current in current.active }) > 0 {
        await Task.yield()
      }
      let next = recorded.state.withLock { current -> (@Sendable () async -> Void)? in
        if current.pending.isEmpty {
          return nil
        } else {
          current.active += 1
          return current.pending.removeFirst()
        }
      }
      guard let next else {
        return
      }
      let recorded = self.recorded
      Task {
        await next()
        recorded.state.withLock { current in current.active -= 1 }
      }
    }
  }

  func advance(_ milliseconds: Int64) async {
    let due = recorded.state.withLock { current in
      current.now += milliseconds
      let now = current.now
      let due = current.timers.filter { timer in timer.at <= now }
      current.timers.removeAll { timer in timer.at <= now }
      return due
    }
    for timer in due {
      timer.callback()
    }
    await settle()
  }

  /// Answer the latest check of `feedId` with `result`, or with `failure` when given.
  func answer(_ feedId: String, _ result: FinishedCheck?, failure: (any Error)? = nil) async {
    let waiting = recorded.state.withLock { current in
      let index = current.calls.lastIndex { call in call.feedId == feedId }
      let answer = index.flatMap { found in current.calls[found].answer }
      if let index, answer != nil {
        current.calls[index].answer = nil
        current.active += 1
      }
      return answer
    }
    if let failure {
      waiting?.resume(throwing: failure)
    } else {
      waiting?.resume(returning: result)
    }
    await settle()
  }

  func request(
    _ item: Feed, probability: Double = 0.5, foreground: Bool = false,
    timeoutMs: Int64 = limits.fullTimeoutMs
  ) -> CheckRequest {
    CheckRequest(
      feedId: item.id, probability: probability, foreground: foreground, timeoutMs: timeoutMs)
  }
}

struct CheckQueueTest {
  // Kotlin's version also checks that a StackOverflowError reaches the scope's exception handler;
  // Swift has no such separate kind of failure, so every thrown error releases the feed alike.
  @Test("a check that throws an error still frees its place")
  func throwingCheckFreesItsPlace() async {
    let broken = feed("broken")
    let calls = Mutex<[String]>([])
    let queue = CheckQueue(
      clock: { 0 },
      feedOf: { id in id == broken.id ? broken : nil },
      check: { item, _ in
        calls.withLock { found in found.append(item.id) }
        throw Broken()
      },
      save: { _ in },
      limits: QueueLimits(
        concurrency: 1, perHost: limits.perHost, fullTimeoutMs: limits.fullTimeoutMs,
        saveBatch: limits.saveBatch, saveIntervalMs: limits.saveIntervalMs)
    )
    let request = CheckRequest(
      feedId: broken.id, probability: 0.5, foreground: true, timeoutMs: 1000)
    let checks = await queue.enqueue([request])
    await checks[0].0.stored.wait()
    #expect(checks[0].0.stored.isCompleted)
    #expect(await !queue.busy())
    let again = await queue.enqueue([request])
    await again[0].0.stored.wait()
    #expect(calls.withLock { found in found } == ["broken", "broken"])
  }

  @Test("busy is reported once when checks start and once when the last is saved")
  func busyReportedOnce() async {
    let first = feed("a")
    let second = feed("b")
    let harness = Harness([first, second])
    _ = await harness.queue.enqueue([harness.request(first), harness.request(second)])
    await harness.settle()
    #expect(harness.busyReports == [true])
    await harness.answer("a", done(first))
    #expect(harness.busyReports == [true])
    await harness.answer("b", done(second))
    #expect(harness.saves.flatMap { batch in batch } == ["a", "b"])
    #expect(harness.busyReports == [true, false])
  }

  @Test("at most the limit run at once, and at most two to one host")
  func limitsHeld() async {
    let feeds = [
      feed("a", host: "same.example"), feed("b", host: "same.example"),
      feed("c", host: "same.example"), feed("d"), feed("e"),
    ]
    let harness = Harness(feeds)
    _ = await harness.queue.enqueue(feeds.map { item in harness.request(item) })
    await harness.settle()
    #expect(harness.callIds == ["a", "b", "d"])
  }

  @Test("waited-for checks and likelier ones go first, and a joined check moves up")
  func waitedForAndLikelierFirst() async throws {
    let names = ["blocker", "low", "high", "waited", "joined"]
    var feeds: [String: Feed] = [:]
    for name in names {
      feeds[name] = feed(name)
    }
    func named(_ name: String) throws -> Feed { try #require(feeds[name]) }
    let harness = Harness(
      names.compactMap { name in feeds[name] },
      limits: QueueLimits(
        concurrency: 1, perHost: limits.perHost, fullTimeoutMs: limits.fullTimeoutMs,
        saveBatch: limits.saveBatch, saveIntervalMs: limits.saveIntervalMs))
    _ = await harness.queue.enqueue([harness.request(try named("blocker"))])
    _ = await harness.queue.enqueue([
      harness.request(try named("low"), probability: 0.1),
      harness.request(try named("high"), probability: 0.9),
      harness.request(try named("waited"), probability: 0.01, foreground: true),
      harness.request(try named("joined"), probability: 0.2),
    ])
    _ = await harness.queue.enqueue([harness.request(try named("joined"), probability: 0.95)])
    await harness.settle()
    for name in ["blocker", "waited", "joined", "high"] {
      await harness.answer(name, done(try named(name)))
    }
    #expect(harness.callIds == ["blocker", "waited", "joined", "high", "low"])
  }

  @Test("a feed asked for twice is checked once and both callers hear back")
  func askedTwiceCheckedOnce() async {
    let item = feed("a")
    let harness = Harness([item])
    let first = await harness.queue.enqueue([harness.request(item)])[0].0
    let second = await harness.queue.enqueue([harness.request(item, foreground: true)])[0].0
    await harness.settle()
    await harness.answer("a", done(item))
    await first.stored.wait()
    await second.stored.wait()
    await second.settled.wait()
    #expect(harness.calls.count == 1)
  }

  @Test("a waited-for check that runs out of time stops being waited for and is saved later")
  func outOfTimeSavedLater() async {
    let item = feed("slow")
    let harness = Harness([item])
    let handle = await harness.queue.enqueue([
      harness.request(item, foreground: true, timeoutMs: 8000)
    ])[0].0
    await harness.settle()
    await harness.answer("slow", nil)
    await handle.settled.wait()
    #expect(!handle.stored.isCompleted)
    #expect(harness.calls.map(\.timeoutMs) == [8000, 20_000])
    await harness.answer("slow", done(item))
    #expect(harness.saves.count == 1)
    #expect(handle.stored.isCompleted)
  }

  @Test("waited-for results are saved as soon as they are all done, even in a small batch")
  func waitedForSavedSoon() async {
    let fast = feed("fast")
    let background = feed("background")
    let harness = Harness([fast, background])
    _ = await harness.queue.enqueue([
      harness.request(fast, foreground: true), harness.request(background),
    ])
    await harness.settle()
    await harness.answer("fast", done(fast))
    #expect(harness.saves == [["fast"]])
  }

  @Test("background results are saved in batches, or on time while a slow check runs")
  func backgroundSavedInBatches() async throws {
    var feeds: [String: Feed] = [:]
    for name in ["a", "b", "hung", "c", "d"] {
      feeds[name] = feed(name)
    }
    func named(_ name: String) throws -> Feed { try #require(feeds[name]) }
    let harness = Harness(Array(feeds.values))
    await harness.advance(limits.saveIntervalMs)
    _ = await harness.queue.enqueue(
      try ["a", "b", "hung"].map { name in harness.request(try named(name)) })
    await harness.advance(1000)
    await harness.answer("a", done(try named("a")))
    await harness.answer("b", done(try named("b")))
    #expect(harness.saves.count == 1)
    _ = await harness.queue.enqueue(
      try ["c", "d"].map { name in harness.request(try named(name)) })
    await harness.settle()
    await harness.answer("c", done(try named("c")))
    #expect(harness.saves.count == 1)
    await harness.advance(limits.saveIntervalMs)
    #expect(harness.saves == [["a"], ["b", "c"]])
  }

  @Test("stopping saves what was found, starts no more, and drops answers that come later")
  func stopKeepsWhatWasFound() async throws {
    let feeds = ["a", "b", "c", "d", "e", "f"].map { name in feed(name) }
    let harness = Harness(feeds)
    await harness.advance(limits.saveIntervalMs)
    let queued = await harness.queue.enqueue(feeds.map { item in harness.request(item) })
    await harness.settle()
    await harness.answer("a", done(feeds[0]))
    await harness.answer("b", done(feeds[1]))
    #expect(harness.saves == [["a"]])
    let stopping = Task { await harness.queue.stopBackground() }
    while await harness.queue.busy() {
      await harness.settle()
      await Task.yield()
    }
    await stopping.value
    #expect(harness.saves == [["a"], ["b"]])
    for (check, _) in queued {
      await check.stored.wait()
    }
    await harness.answer("c", done(feeds[2]))
    #expect(harness.saves == [["a"], ["b"]])
    #expect(!harness.calls.contains { call in call.feedId == "f" })
  }

  @Test("a refresh that joins a running check stops waiting after its own time")
  func joinedRefreshStopsWaiting() async {
    let item = feed("running")
    let harness = Harness([item])
    _ = await harness.queue.enqueue([harness.request(item)])
    await harness.settle()
    let joined = await harness.queue.enqueue([
      harness.request(item, foreground: true, timeoutMs: 8000)
    ])[0].0
    await harness.advance(7999)
    #expect(!joined.settled.isCompleted)
    await harness.advance(1)
    #expect(joined.settled.isCompleted)
  }

  @Test("the queue says when it is busy and when it is done")
  func busyAndDone() async {
    let item = feed("a")
    let harness = Harness([item])
    _ = await harness.queue.enqueue([harness.request(item)])
    #expect(await harness.queue.busy())
    await harness.settle()
    await harness.answer("a", done(item))
    #expect(await !harness.queue.busy())
  }

  @Test("a check that throws releases its feed without saving")
  func throwingReleasesWithoutSaving() async {
    let item = feed("broken")
    let harness = Harness([item])
    let handle = await harness.queue.enqueue([harness.request(item)])[0].0
    await harness.settle()
    await harness.answer("broken", nil, failure: Broken())
    #expect(handle.stored.isCompleted)
    #expect(handle.settled.isCompleted)
    #expect(harness.saves == [])
    #expect(await !harness.queue.busy())
  }
}
