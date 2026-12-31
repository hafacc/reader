import Foundation
import Synchronization

/// Time a fetch gets, in milliseconds, while a refresh waits for it.
public let foregroundTimeoutMs: Int64 = 8_000

/// Fetches running at once.
public let pullConcurrency = 8

/// Fetches running at once to one host.
public let hostConcurrency = 2

/// Results kept before they are saved together.
public let saveBatch = 16

/// Longest time, in milliseconds, results wait to be saved while others are still being fetched.
public let saveIntervalMs: Int64 = 5_000

/// How hard the queue works.
public struct QueueLimits: Sendable, Hashable {
  /// Most checks running at once.
  public var concurrency: Int
  /// Most checks running at once against one host.
  public var perHost: Int
  /// Time a check gets once it has timed out as a waited-for check.
  public var fullTimeoutMs: Int64
  /// Finished checks that trigger a save.
  public var saveBatch: Int
  /// Longest time a finished check waits to be saved, in milliseconds.
  public var saveIntervalMs: Int64

  /// Limits; each defaults to the app's own.
  public init(
    concurrency: Int = pullConcurrency,
    perHost: Int = hostConcurrency,
    fullTimeoutMs: Int64 = fetchTimeoutMs,
    saveBatch: Int = ReaderCore.saveBatch,
    saveIntervalMs: Int64 = ReaderCore.saveIntervalMs
  ) {
    self.concurrency = concurrency
    self.perHost = perHost
    self.fullTimeoutMs = fullTimeoutMs
    self.saveBatch = saveBatch
    self.saveIntervalMs = saveIntervalMs
  }
}

/// A feed to check, as a refresh or the timer asks for it.
public struct CheckRequest: Sendable, Hashable {
  /// The feed.
  public var feedId: String
  /// Chance the feed holds news; higher goes first.
  public var probability: Double
  /// Whether a refresh waits for it.
  public var foreground: Bool
  /// Time the fetch gets, in milliseconds.
  public var timeoutMs: Int64

  /// A request.
  public init(feedId: String, probability: Double, foreground: Bool, timeoutMs: Int64) {
    self.feedId = feedId
    self.probability = probability
    self.foreground = foreground
    self.timeoutMs = timeoutMs
  }
}

/// One finished check, ready to save.
public struct FinishedCheck: Sendable, Hashable {
  /// The feed as it was when it was fetched.
  public var feed: Feed
  /// What the check found.
  public var result: CheckResult
  /// When it was checked.
  public var checkedAt: Int64

  /// A finished check.
  public init(feed: Feed, result: CheckResult, checkedAt: Int64) {
    self.feed = feed
    self.result = result
    self.checkedAt = checkedAt
  }
}

/// One feed waiting to be checked, being checked, or waiting to be saved.
public final class QueuedCheck: Sendable {
  /// What the queue may change of a check.
  struct Terms {
    var probability: Double
    var foreground: Bool
    var timeoutMs: Int64
    /// It timed out once, so it now gets the full time.
    var slow = false
  }

  /// The feed.
  public let feedId: String
  let host: String
  let terms: Mutex<Terms>

  /// Completes when the result is saved or the check stops being waited for.
  public let settled = Completion()

  /// Completes when the result is saved, or the check ended without one.
  public let stored = Completion()

  init(feedId: String, host: String, probability: Double, foreground: Bool, timeoutMs: Int64) {
    self.feedId = feedId
    self.host = host
    terms = Mutex(Terms(probability: probability, foreground: foreground, timeoutMs: timeoutMs))
  }

  var current: Terms { terms.withLock { terms in terms } }
}

/// How one fetch of a queued check ended.
private enum Attempt: Sendable {
  /// Checked; the result waits to be saved.
  case done(FinishedCheck)
  /// It ran out of a shorter time; it goes back in the queue with the full time.
  case retry
  /// The feed is gone, or the check broke; nothing to save.
  case gone
}

/// The one queue every check of a feed goes through, whether a refresh or the timer asks for it;
/// the same rules as `shared/src/queue.ts`.
///
/// Waited-for checks go first, then likelier ones, then the earlier queued; at most
/// ``QueueLimits/concurrency`` run at once and ``QueueLimits/perHost`` against one host. A feed
/// already queued, running or unsaved is joined rather than checked twice: the join keeps the
/// higher probability, becomes waited-for if either was, and takes the shorter timeout unless the
/// check already timed out once; a waited-for join of a running check stops being waited for
/// after its own timeout. A check that runs out of a time shorter than
/// ``QueueLimits/fullTimeoutMs`` (`check` gives nil) stops being waited for and is queued again
/// in the background with the full time. A check that throws releases its feed without saving.
/// Finished checks are saved through `save` in batches: once no waited-for check is left
/// unfinished and one is done, at ``QueueLimits/saveBatch``, ``QueueLimits/saveIntervalMs``
/// after the last save (with a timer when nothing else comes), or when nothing is left to run.
/// `onBusy` hears whether anything is queued, running or unsaved each time that changes.
///
/// Work runs in tasks started by `launch`, a new unstructured `Task` by default; tests pass their
/// own to know when the queue has settled.
public actor CheckQueue {
  private let clock: @Sendable () -> Int64
  private let feedOf: @Sendable (String) -> Feed?
  private let check: @Sendable (Feed, Int64) async throws -> FinishedCheck?
  private let save: @Sendable ([FinishedCheck]) async throws -> Void
  private let limits: QueueLimits
  private let setTimer: @Sendable (Int64, @escaping @Sendable () -> Void) -> Void
  private let onBusy: @Sendable (Bool) -> Void
  private let launch: @Sendable (@escaping @Sendable () async -> Void) -> Void

  private let saveLock = AsyncSemaphore(permits: 1)
  private var queued: [QueuedCheck] = []
  private var inFlight: [QueuedCheck] = []
  private var checking: [String: QueuedCheck] = [:]
  private var activeByHost: [String: Int] = [:]
  private var unsaved: [(QueuedCheck, FinishedCheck)] = []
  private var lastSave: Int64 = 0
  private var saveTimerArmed = false
  private var reportedBusy = false

  /// A queue checking feeds with `check` and saving what it finds with `save`.
  public init(
    clock: @escaping @Sendable () -> Int64,
    feedOf: @escaping @Sendable (String) -> Feed?,
    check: @escaping @Sendable (Feed, Int64) async throws -> FinishedCheck?,
    save: @escaping @Sendable ([FinishedCheck]) async throws -> Void,
    limits: QueueLimits = QueueLimits(),
    setTimer: (@Sendable (Int64, @escaping @Sendable () -> Void) -> Void)? = nil,
    onBusy: @escaping @Sendable (Bool) -> Void = { _ in },
    launch: (@Sendable (@escaping @Sendable () async -> Void) -> Void)? = nil
  ) {
    // Not a default argument: Swift 6.3 compiles a default's async closure into every caller with
    // a different frame size, and the linker can pair one copy's body with another's size, which
    // corrupts the task's memory (swiftlang/swift#92017).
    let launch = launch ?? { work in Task { await work() } }
    self.clock = clock
    self.feedOf = feedOf
    self.check = check
    self.save = save
    self.limits = limits
    self.setTimer =
      setTimer ?? { delayMs, callback in
        launch {
          try? await Task.sleep(for: .milliseconds(delayMs))
          callback()
        }
      }
    self.onBusy = onBusy
    self.launch = launch
  }

  /// Queue checks, joining any already under way, and return each request's check.
  public func enqueue(_ requests: [CheckRequest]) -> [(QueuedCheck, CheckRequest)] {
    let checks = requests.compactMap { request -> (QueuedCheck, CheckRequest)? in
      if let feed = feedOf(request.feedId) {
        if let known = checking[request.feedId] {
          join(known, request)
          return (known, request)
        } else {
          let created = QueuedCheck(
            feedId: request.feedId, host: HttpUrl(feed.url)?.host ?? "",
            probability: request.probability, foreground: request.foreground,
            timeoutMs: request.timeoutMs)
          checking[request.feedId] = created
          queued.append(created)
          return (created, request)
        }
      } else {
        return nil
      }
    }
    saveIfReady()
    pump()
    reportBusy()
    return checks
  }

  /// Whether any check is queued, running or unsaved.
  public func busy() -> Bool {
    !checking.isEmpty
  }

  /// Wait until every check queued so far, and any queued meanwhile, is saved.
  public func awaitIdle() async {
    var pending = Array(checking.values)
    while !pending.isEmpty {
      for item in pending {
        await item.stored.wait()
      }
      pending = Array(checking.values)
    }
  }

  /// Stop the checks no one waits for: save what they found, start no more, and drop the answers of
  /// those still running, which the app may be suspended before hearing. Their feeds stay as they
  /// were. Returns once the save is done.
  public func stopBackground() async {
    let stopped = (queued + inFlight).filter { item in !item.current.foreground }
    queued.removeAll { item in !item.current.foreground }
    stopped.forEach(release)
    let saving = checking.values.filter { item in !item.current.foreground }
    saveIfReady(now: true)
    pump()
    reportBusy()
    for item in saving {
      await item.stored.wait()
    }
  }

  /// Forget every check, saving nothing more: the answers of those still running are dropped.
  /// Whoever waits for one goes on.
  public func dropAll() {
    let dropped = Array(checking.values)
    queued = []
    unsaved = []
    dropped.forEach(release)
    reportBusy()
  }

  private func isInFlight(_ item: QueuedCheck) -> Bool {
    inFlight.contains { running in running === item }
  }

  private func join(_ known: QueuedCheck, _ request: CheckRequest) {
    known.terms.withLock { terms in
      terms.probability = max(terms.probability, request.probability)
      terms.foreground = terms.foreground || request.foreground
      if !terms.slow {
        terms.timeoutMs = min(terms.timeoutMs, request.timeoutMs)
      }
    }
    if request.foreground && isInFlight(known) {
      // The fetch already running keeps its own time limit, so the refresh stops waiting on its
      // own.
      setTimer(request.timeoutMs) { known.settled.complete() }
    }
  }

  private func ranksBefore(_ candidate: QueuedCheck.Terms, _ best: QueuedCheck.Terms) -> Bool {
    candidate.foreground == best.foreground
      ? candidate.probability > best.probability : candidate.foreground
  }

  private func takeNext() -> QueuedCheck? {
    var best: (index: Int, terms: QueuedCheck.Terms)?
    for (index, candidate) in queued.enumerated()
    where (activeByHost[candidate.host] ?? 0) < limits.perHost {
      let terms = candidate.current
      if best.map({ found in ranksBefore(terms, found.terms) }) ?? true {
        best = (index, terms)
      }
    }
    return best.map { found in queued.remove(at: found.index) }
  }

  private func pump() {
    while inFlight.count < limits.concurrency, let next = takeNext() {
      start(next)
    }
  }

  private func isStopped(_ item: QueuedCheck) -> Bool {
    checking[item.feedId] !== item
  }

  private func release(_ item: QueuedCheck) {
    if !isStopped(item) {
      checking.removeValue(forKey: item.feedId)
    }
    item.settled.complete()
    item.stored.complete()
  }

  private func start(_ item: QueuedCheck) {
    inFlight.append(item)
    activeByHost[item.host, default: 0] += 1
    let timeoutMs = item.current.timeoutMs
    let feedOf = self.feedOf
    let check = self.check
    launch {
      var attempt = Attempt.gone
      if let feed = feedOf(item.feedId) {
        do {
          attempt = try await check(feed, timeoutMs).map(Attempt.done) ?? .retry
        } catch {
          attempt = .gone
        }
      }
      await self.finish(item, attempt)
    }
  }

  private func finish(_ item: QueuedCheck, _ attempt: Attempt) {
    inFlight.removeAll { running in running === item }
    activeByHost[item.host] = (activeByHost[item.host] ?? 1) - 1
    switch isStopped(item) ? .gone : attempt {
    case .gone:
      release(item)
    case .retry:
      let fullTimeoutMs = limits.fullTimeoutMs
      item.terms.withLock { terms in
        terms.slow = true
        terms.foreground = false
        terms.timeoutMs = fullTimeoutMs
      }
      queued.append(item)
      item.settled.complete()
    case .done(let finished):
      unsaved.append((item, finished))
    }
    saveIfReady()
    pump()
    reportBusy()
  }

  private func reportBusy() {
    let busy = !checking.isEmpty
    if busy != reportedBusy {
      reportedBusy = busy
      onBusy(busy)
    }
  }

  private func released(_ batch: [QueuedCheck]) {
    for item in batch {
      release(item)
    }
    reportBusy()
  }

  private func timerFired() {
    saveTimerArmed = false
    saveIfReady()
  }

  private func saveIfReady(now: Bool = false) {
    let foregroundLeft =
      queued.contains { candidate in candidate.current.foreground }
      || inFlight.contains { candidate in candidate.current.foreground }
    let ready =
      now
      || (!foregroundLeft && unsaved.contains { candidate, _ in candidate.current.foreground })
      || unsaved.count >= limits.saveBatch
      || clock() - lastSave >= limits.saveIntervalMs
      || (queued.isEmpty && inFlight.isEmpty)
    if !unsaved.isEmpty && ready {
      let batch = unsaved
      unsaved = []
      lastSave = clock()
      let saveLock = self.saveLock
      let save = self.save
      launch {
        await saveLock.acquire()
        try? await save(batch.map { _, finished in finished })
        saveLock.release()
        await self.released(batch.map { item, _ in item })
      }
    } else if !unsaved.isEmpty && !saveTimerArmed {
      // Results finished early are saved on time even while a slow check holds the rest.
      saveTimerArmed = true
      let launch = self.launch
      setTimer(max(0, lastSave + limits.saveIntervalMs - clock())) {
        launch { await self.timerFired() }
      }
    }
  }
}
