import Foundation
import Observation
import ReaderCore
import ReaderSync
import Synchronization
import os

/// A feed with the http problem when its address is plain http, and without it otherwise.
public func markedHttp(_ feed: Feed) -> Feed {
  var marked = feed
  if isPlainHttp(feed.url) {
    marked.error = FeedProblem.httpFeed.code
  } else if feed.error == FeedProblem.httpFeed.code {
    marked.error = ""
  }
  return marked
}

/// Time between checks of due feeds while the app is on screen, in milliseconds.
public let dueCheckMs: Int64 = 5 * 60_000

// How far past its time limit, in milliseconds, a fetch must end to show the system suspended it.
private let frozenMarginMs: Int64 = 10_000

/// Shortest time the refreshing marks stay on, so a quick check is still seen.
public let minRefreshMs: Int64 = 700

private let maxDiscoveryTries = 12

/// Whether text starts with a scheme such as `https://`.
public func hasScheme(_ text: String) -> Bool {
  if let separator = text.range(of: "://"),
    let first = text[..<separator.lowerBound].unicodeScalars.first, first.isASCII,
    first.properties.isAlphabetic
  {
    return text[..<separator.lowerBound].unicodeScalars.dropFirst().allSatisfy { scalar in
      scalar.isASCII
        && (scalar.properties.isAlphabetic || ("0"..."9").contains(scalar)
          || scalar == "+" || scalar == "." || scalar == "-")
    }
  } else {
    return false
  }
}

/// What a person typed or a file listed, as an address: https added when no scheme is given,
/// plain http kept as http (so it can be refused or tried over https), and empty when it is not a
/// web address; the same text the web app makes of it, so feed ids match.
public func normalizeUrl(_ input: String) -> String {
  let trimmed = jsTrim(input)
  return webAddress(hasScheme(trimmed) ? trimmed : "https://\(trimmed)")
}

/// Longest article body kept, in characters.
public let maxStoredBodyChars = 500_000

/// Longest article title kept, in characters.
public let maxTitleChars = 2_000

/// Longest article summary or excerpt kept, in characters.
public let maxSummaryChars = 20_000

/// An entry with its title, summary and excerpt cut to the lengths kept.
public func cappedEntry(_ entry: Entry) -> Entry {
  if entry.title.count <= maxTitleChars && entry.summary.count <= maxSummaryChars
    && entry.excerpt.count <= maxSummaryChars
  {
    return entry
  } else {
    var capped = entry
    capped.title = String(entry.title.prefix(maxTitleChars))
    capped.summary = String(entry.summary.prefix(maxSummaryChars))
    capped.excerpt = String(entry.excerpt.prefix(maxSummaryChars))
    return capped
  }
}

private func hostOf(_ address: String) -> String {
  HttpUrl(address)?.host ?? address
}

/// The device's clock, in milliseconds since the epoch.
public func systemNow() -> Int64 {
  Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
}

extension String {
  /// This text, or `fallback` when it is empty.
  fileprivate func orIfEmpty(_ fallback: @autoclosure () -> String) -> String {
    isEmpty ? fallback() : self
  }
}

private let logger = Logger(subsystem: "cc.hafa.reader", category: "reader")

/// The reader's state together with what the screens show of it.
public struct Snapshot: Sendable {
  /// Everything the reader holds.
  public var state: ReaderState
  /// What the screens show.
  public var view: ReaderView

  /// A snapshot of `state` showing `view`.
  public init(state: ReaderState, view: ReaderView) {
    self.state = state
    self.view = view
  }
}

/// Feeds by id, readable from the check queue off the main actor.
private final class FeedDirectory: Sendable {
  private let feeds = Mutex<[String: Feed]>([:])

  /// The feed with this id, as last set.
  func feed(_ id: String) -> Feed? {
    feeds.withLock { feeds in feeds[id] }
  }

  /// Replace every feed.
  func set(_ next: [Feed]) {
    let byId = Dictionary(
      next.map { feed in (feed.id, feed) }, uniquingKeysWith: { _, last in last })
    feeds.withLock { feeds in feeds = byId }
  }
}

/// Numbers busy reports from the check queue, so ones that arrive out of order are dropped.
private final class ReportOrder: Sendable {
  private let counter = Atomic<Int>(0)

  /// The next number.
  func next() -> Int {
    counter.add(1, ordering: .relaxed).newValue
  }
}

/// A fetcher that remembers the last answer it got.
private final class RecordingFetcher: FeedFetcher {
  private let inner: any FeedFetcher
  private let last = Mutex<FetchOutcome?>(nil)

  init(_ inner: any FeedFetcher) {
    self.inner = inner
  }

  /// The last answer; nil before any.
  var answer: FetchOutcome? { last.withLock { answer in answer } }

  func fetch(_ url: String, etag: String, lastModified: String, timeoutMs: Int64) async
    -> FetchOutcome
  {
    let outcome = await inner.fetch(
      url, etag: etag, lastModified: lastModified, timeoutMs: timeoutMs)
    last.withLock { answer in answer = outcome }
    return outcome
  }
}

/// What one try of a plain http feed at its https address found.
private struct Probe: Sendable {
  /// The https address found to serve the same feed; nil when none.
  var match: HttpsMatch?
  /// Whether the answer settles the question, so a failure that does not is tried again later.
  var settled: Bool
}

/// New articles a check found, before they are saved.
private struct Pulled: Sendable {
  var feedId: String
  var entries: [Entry]
  var bodies: [String: String]
}

/// A feed found from what someone pasted.
private struct Found: Sendable {
  var url: String
  var outcome: FetchOutcome
  var parsed: ParsedFeed
}

/// A save waiting its turn.
private typealias Write = @MainActor @Sendable () async throws -> Void

/// The two sides of a wait with a time limit; the first to finish ends it.
@MainActor
private final class TimedWait {
  private var continuation: CheckedContinuation<Void, Never>?
  private var work: Task<Void, Never>?
  private var timer: Task<Void, Never>?

  /// Start both sides and wait for the first to finish.
  func run(
    milliseconds: Int64, clock: any SyncClock, operation: @escaping @MainActor () async -> Void
  ) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      if Task.isCancelled {
        continuation.resume()
      } else {
        self.continuation = continuation
        work = Task { @MainActor in
          await operation()
          self.finish()
        }
        timer = Task { @MainActor in
          try? await clock.sleep(milliseconds: milliseconds)
          self.finish()
        }
      }
    }
  }

  /// End the wait, unless it has ended already.
  func finish() {
    continuation?.resume()
    continuation = nil
    work?.cancel()
    timer?.cancel()
  }
}

/// Run `operation` until it finishes, `milliseconds` pass or the task is cancelled, whichever is
/// first; an operation that ignores cancellation is left running.
@MainActor
private func waitAtMost(
  _ milliseconds: Int64, clock: any SyncClock, _ operation: @escaping @MainActor () async -> Void
) async {
  let wait = TimedWait()
  await withTaskCancellationHandler {
    await wait.run(milliseconds: milliseconds, clock: clock, operation: operation)
  } onCancel: {
    Task { @MainActor in wait.finish() }
  }
}

/// What sync reads and writes on this device, for one model; it holds the model weakly, since
/// the model holds sync.
@MainActor
private final class ModelSyncHost: SyncHost {
  weak var model: ReaderModel?

  func local() -> LocalData {
    model?.localData() ?? LocalData(feeds: [], entries: [], settings: [:], tombstones: [:])
  }

  func apply(_ change: RemoteChange) async throws {
    await model?.applyRemote(change)
  }

  func body(entryId: String) async throws -> String {
    try await model?.storedBody(entryId) ?? ""
  }

  func clear() async throws {
    try await model?.clearLocal()
  }

  func forgetRemovals() async {
    await model?.forgetRemovals()
  }

  func renewFeeds(_ ids: Set<String>) async {
    await model?.renewFeeds(ids)
  }
}

/// The reader: everything the screens show, and the actions that change it.
///
/// State changes take effect at once in ``state``, which SwiftUI observes; ``snapshot`` adds what
/// the screens show of it (``ReaderView``), worked out off the main actor. Saving changes runs one
/// write at a time in the order they were made (``awaitWrites()`` waits for them). Checking feeds
/// goes through one shared ``CheckQueue``, at most ``pullConcurrency`` at once, with conditional
/// requests. Parsing, sanitizing and filtering run off the main actor; every change to the state
/// happens on it.
///
/// Reading rules: opening an article does not mark it read, leaving it does; a read article stays
/// listed until the view changes or feeds are refreshed; marking an open article unread by hand
/// sticks when it is left. The sidebar order is worked out at load and after each refresh, and
/// held in between. Articles and feeds that arrive in the background wait for the lists to be
/// settled (see ``settle()``), even in an empty list, so nothing moves or appears under the person.
///
/// `savingData` says whether the device asks to save data (Low Data Mode); then no neighbor's body
/// is downloaded and no picture fetched ahead. `online` says whether the device has a network, so
/// opening does not wait for checks that cannot answer. `clock` gives the time now and `waits`
/// the waits (the shortest refreshing mark, the opening limit, the queue's save timer); tests
/// replace both.
///
/// ```swift
/// let model = ReaderModel(store: store, preferences: preferences, fetcher: HttpFeedFetcher())
/// let engine = SyncEngine(auth: auth, backend: backend, host: model.syncHost, preferences: syncPrefs)
/// model.sync = engine
/// try await model.openChecks()
/// model.open(model.view().visible[0].id)
/// ```
@MainActor
@Observable
public final class ReaderModel {
  /// Everything the reader holds.
  public private(set) var state = ReaderState()

  /// The latest state with what the screens show of it, worked out off the main actor; nil until
  /// first worked out.
  public private(set) var snapshot: Snapshot?

  @ObservationIgnored private let store: any ReaderStore
  @ObservationIgnored private let preferences: any ReaderPreferences
  @ObservationIgnored private let fetcher: any FeedFetcher
  @ObservationIgnored private let clock: @Sendable () -> Int64
  @ObservationIgnored private let waits: any SyncClock
  @ObservationIgnored private let minRefreshMillis: Int64
  @ObservationIgnored private let onBackgroundWork: @MainActor () -> Void
  // When a check last found the device without a network, in milliseconds since the epoch.
  @ObservationIgnored private var offlineAt: Int64 = 0
  @ObservationIgnored private let savingData: @MainActor () -> Bool
  @ObservationIgnored private let online: @MainActor () -> Bool

  @ObservationIgnored private let writes: AsyncStream<Write>.Continuation
  @ObservationIgnored private var loading: Task<Void, any Error>?
  @ObservationIgnored private var iconsTried: Set<String> = []
  // Plain http feeds tried over https since the reader started with a definite answer, or being
  // tried, by id.
  @ObservationIgnored private var httpTried: Set<String> = []
  // Tries of each plain http feed's https address that got no definite answer since the reader
  // started, by id.
  @ObservationIgnored private var httpMisses: [String: Int] = [:]
  // The last check batch being saved; each waits for the one before, so batches apply in order.
  @ObservationIgnored private var applying: Task<Void, Never>?
  @ObservationIgnored private var lastView: (state: ReaderState, view: ReaderView)?
  // Works out the snapshot; nil once it has caught up.
  @ObservationIgnored private var derivation: Task<Void, Never>?
  // Loads the open article's body, then its neighbors'; replaced on each open and close.
  @ObservationIgnored private var openTask: Task<Void, Never>?
  /// Bodies being downloaded from the account, by entry id.
  @ObservationIgnored private var bodyDownloads: [String: Task<String, Never>] = [:]
  @ObservationIgnored private var syncSink: (any SyncSink)?
  // Changes made before sync is set, handed to it then; nil once set.
  @ObservationIgnored private var earlyChanges: [LocalChange]? = []
  @ObservationIgnored private let directory = FeedDirectory()
  @ObservationIgnored private let busyOrder = ReportOrder()
  @ObservationIgnored private var lastBusyReport = 0
  @ObservationIgnored private var queue: CheckQueue!
  @ObservationIgnored private let host = ModelSyncHost()
  // Whether the stored data is to be removed before it is first read.
  @ObservationIgnored private let clearFirst: Bool
  // How many times everything here was removed, so work begun before can tell.
  @ObservationIgnored private var clears = 0

  /// What sync reads and writes on this device; hand it to ``SyncEngine``.
  public var syncHost: any SyncHost { host }

  /// A reader keeping its data in `store` and `preferences` and fetching with `fetcher`;
  /// `clearFirst` removes what is stored before anything is read, to finish a sign-out.
  public init(
    store: any ReaderStore,
    preferences: any ReaderPreferences,
    fetcher: any FeedFetcher,
    clock: @escaping @Sendable () -> Int64 = systemNow,
    waits: any SyncClock = SystemSyncClock(),
    minRefreshMillis: Int64 = minRefreshMs,
    clearFirst: Bool = false,
    onBackgroundWork: @escaping @MainActor () -> Void = {},
    savingData: @escaping @MainActor () -> Bool = { false },
    online: @escaping @MainActor () -> Bool = { true }
  ) {
    self.store = store
    self.preferences = preferences
    self.fetcher = fetcher
    self.clock = clock
    self.waits = waits
    self.minRefreshMillis = minRefreshMillis
    self.clearFirst = clearFirst
    self.onBackgroundWork = onBackgroundWork
    delayPending = preferences.delayPending
    self.savingData = savingData
    self.online = online
    let (stream, continuation) = AsyncStream.makeStream(of: Write.self)
    writes = continuation
    Task { @MainActor in
      for await write in stream {
        do {
          try await write()
        } catch {
          // One failed save must not stop the ones after it.
          logger.warning("saving failed: \(String(describing: error))")
        }
      }
    }
    let directory = self.directory
    let busyOrder = self.busyOrder
    queue = CheckQueue(
      clock: clock,
      feedOf: { id in directory.feed(id) },
      check: { [weak self] feed, timeoutMs in
        guard let self else {
          throw CancellationError()
        }
        return await self.checkFeed(feed, timeoutMs: timeoutMs)
      },
      save: { [weak self] batch in
        await self?.applyChecks(batch)
      },
      setTimer: { [weak self] delayMs, callback in
        Task { @MainActor in
          if let self, (try? await self.waits.sleep(milliseconds: delayMs)) != nil {
            callback()
          }
        }
      },
      onBusy: { [weak self] busy in
        let order = busyOrder.next()
        if let self {
          Task { @MainActor in
            self.heardBusy(busy, order: order)
          }
        }
      })
    host.model = self
    scheduleSnapshot()
  }

  /// Whether a late check probably missed articles and the person has not been told (see
  /// ``takeDelayPrompt(restricted:)``).
  public private(set) var delayPending: Bool

  /// Whether the device asks to save data, so no picture is fetched ahead.
  public func savesData() -> Bool {
    savingData()
  }

  /// Where changes made here are sent; nil until sync has started. Changes made before it is set
  /// are kept and handed to it when it is, so the signed-in account still gets them; setting nil,
  /// as when sync cannot start, drops them.
  public var sync: (any SyncSink)? {
    get { syncSink }
    set {
      syncSink = newValue
      let waiting = earlyChanges ?? []
      earlyChanges = nil
      if let newValue {
        for change in waiting {
          newValue.queue(change)
        }
      }
    }
  }

  /// Send a change made here to sync, or keep it until sync is set.
  private func sendToSync(_ change: LocalChange) {
    if let syncSink {
      syncSink.queue(change)
    } else {
      earlyChanges?.append(change)
    }
  }

  /// What is stored on this device now, as sync reads it.
  fileprivate func localData() -> LocalData {
    LocalData(
      feeds: state.feeds,
      entries: state.entries,
      settings: state.settings.reduce(into: [:]) { settings, item in
        settings[item.key] = SavedSettings(
          item.value, updatedAt: state.settingsTimes[item.key] ?? 0)
      },
      tombstones: state.tombstones)
  }

  /// An entry's stored body; empty when there is none.
  fileprivate func storedBody(_ entryId: String) async throws -> String {
    try await store.getBody(entryId: entryId)
  }

  private func heardBusy(_ busy: Bool, order: Int) {
    if order > lastBusyReport {
      lastBusyReport = order
      update { current in current.checking = busy }
    }
  }

  /// Read the stored feeds, articles and settings once; later calls do nothing, and a call made
  /// while it runs waits for it. A failed read can be tried again.
  public func load() async throws {
    if let loading {
      try await loading.value
    } else if !state.loaded {
      let task = Task { @MainActor in try await self.loadStored() }
      loading = task
      do {
        try await task.value
      } catch {
        loading = nil
        throw error
      }
    }
  }

  private func loadStored() async throws {
    if clearFirst {
      try await store.clear()
    }
    let stored = try await store.loadFeeds()
    let feeds = stored.map(markedHttp)
    let remarked = zip(feeds, stored).filter { feed, before in feed != before }.map { feed, _ in
      feed
    }
    if !remarked.isEmpty {
      persist { [store] in try await store.putFeeds(remarked) }
    }
    let entries = try await store.loadEntries()
    let saved = try await store.loadSettings()
    let settings = saved.mapValues { item in item.settings }
    let tombstones = try await store.loadTombstones()
    let rank = await Self.offMain { frozenRankOf(feeds, entries, settings) }
    let unreadOnly = preferences.unreadOnly
    update { current in
      current.feeds = feeds
      current.entries = entries
      current.settings = settings
      current.settingsTimes = saved.mapValues { item in item.updatedAt }
      current.tombstones = tombstones
      current.unreadOnly = unreadOnly
      current.frozenRank = rank
      current.loaded = true
    }
    clearViewFilters()
    select(selectionFromKey(preferences.lastView))
  }

  /// Wait until every change made so far is saved.
  public func awaitWrites() async {
    let done = Completion()
    writes.yield { done.complete() }
    await done.wait()
  }

  /// What the screens show now.
  public func view() -> ReaderView {
    viewOf(state)
  }

  /// What the screens show for `state`, worked out once per state.
  public func viewOf(_ state: ReaderState) -> ReaderView {
    if let cached = lastView, sameView(cached.state, state) {
      return cached.view
    } else {
      let derived = deriveView(state)
      lastView = (state, derived)
      return derived
    }
  }

  /// Whether two states show the same view: only the body, refresh count or busy marks differ.
  private func sameView(_ first: ReaderState, _ second: ReaderState) -> Bool {
    first.selection == second.selection && first.unreadOnly == second.unreadOnly
      && first.showFiltered == second.showFiltered && first.currentId == second.currentId
      && first.pinned == second.pinned && first.heldTopics == second.heldTopics
      && first.frozenRank == second.frozenRank && first.heldEntries == second.heldEntries
      && first.heldFeeds == second.heldFeeds && first.frozenList == second.frozenList
      && first.settings == second.settings && first.feeds == second.feeds
      && first.entries == second.entries
  }

  /// Run `work` off the main actor.
  @concurrent
  private nonisolated static func offMain<Result: Sendable>(
    _ work: @Sendable () -> Result
  ) async -> Result {
    work()
  }

  /// Work out the snapshot again off the main actor, unless that is under way; it repeats until
  /// it catches up with the state.
  private func scheduleSnapshot() {
    if derivation == nil {
      derivation = Task { @MainActor in
        while true {
          let target = state
          let derived: ReaderView
          if let cached = lastView, sameView(cached.state, target) {
            derived = cached.view
          } else {
            derived = await Self.offMain { deriveView(target) }
            lastView = (target, derived)
          }
          if sameView(target, state) {
            snapshot = Snapshot(state: state, view: derived)
            break
          } else {
            // Shown though already behind, so changes that keep coming do not hold it back.
            snapshot = Snapshot(state: target, view: derived)
          }
        }
        derivation = nil
      }
    }
  }

  /// Wait until ``snapshot`` has caught up with ``state``.
  public func awaitSnapshot() async {
    await derivation?.value
  }

  /// Show a feed, a group or one of the main lists, and remember the choice.
  public func select(_ selection: Selection) {
    let before = state
    let chosen = isValid(before, selection) ? selection : .all
    update { current in current.selection = chosen }
    if viewKey(chosen) != viewKey(before.selection) {
      if !before.currentId.isEmpty {
        close()
      }
      update { current in
        current.pinned = []
        current.heldTopics = [:]
        current.showFiltered = false
        current.heldEntries = current.heldEntries.map { _ in current.entryIds() }
        current.frozenList = nil
      }
    }
    preferences.lastView = viewKey(chosen)
  }

  /// List the articles the filters hide too, or hide them again.
  public func setShowFiltered(_ next: Bool) {
    update { current in
      current.showFiltered = next
      current.heldEntries = current.heldEntries.map { _ in current.entryIds() }
      current.frozenList = nil
    }
  }

  /// Turn the unread-only switch on or off, and remember it; turning it on closes an open article
  /// already read.
  public func setUnreadOnly(_ next: Bool) {
    update { current in
      current.unreadOnly = next
      current.pinned = []
      current.heldTopics = [:]
      current.heldEntries = current.heldEntries.map { _ in current.entryIds() }
      current.heldFeeds = current.heldFeeds.map { _ in current.feedIds() }
      current.frozenList = nil
    }
    if next && entryById(state.currentId)?.read == true {
      close()
    }
    preferences.unreadOnly = next
  }

  /// Let everything that has arrived into the lists, as when the loading screen lets the person in
  /// and after a refresh: the article list and the sidebar take in new articles and feeds, and the
  /// sidebar's order is worked out again.
  public func settle() {
    update { current in
      current = current.settled()
    }
  }

  /// Settle the lists as the loading screen lets the person in, dropping read articles: ones read
  /// elsewhere while it was up were never seen.
  public func letIn() {
    update { current in
      current = current.settled()
      current.pinned = []
      current.letIns += 1
    }
  }

  /// `next`, which adds what arrived in the background to `current`, with the lists held: the
  /// articles wait for the list to be next settled, even while it shows nothing, and a feed the
  /// sidebar does not list now stays out until then too, while a sidebar that listed nothing takes
  /// it in.
  private func heldArrival(_ current: ReaderState, _ next: ReaderState) -> ReaderState {
    let unread = unreadCounts(current.entries, current.feeds, current.settings).byFeed
    let listedNow = current.feeds.filter { feed in feedListed(current, unread, feed) }
    let sidebarEmpty = listedNow.isEmpty
    var arrived = next
    if current.heldFeeds == nil {
      arrived.heldFeeds = nil
    } else if sidebarEmpty {
      arrived.heldFeeds = next.feedIds()
    } else {
      arrived.heldFeeds = Set(listedNow.map(\.id))
    }
    if current.heldFeeds != nil && sidebarEmpty {
      arrived.frozenRank = frozenRankOf(next.feeds, next.entries, next.settings)
    }
    return arrived
  }

  /// Show what the person just added: the list takes in every article that has arrived, and the
  /// sidebar lists the feed.
  private func reveal(_ feedId: String) {
    update { current in
      current.heldEntries = current.heldEntries.map { _ in current.entryIds() }
      current.heldFeeds = current.heldFeeds.map { held in held.union([feedId]) }
    }
  }

  /// Change the current view's settings and save them.
  public func changeSettings(_ change: (ViewSettings) -> ViewSettings) {
    changeSettingsOf(viewKey(state.selection), change)
  }

  /// Change one view's settings and save them.
  private func changeSettingsOf(_ key: String, _ change: (ViewSettings) -> ViewSettings) {
    let next = change(state.settings[key] ?? defaultSettings)
    let now = clock()
    update { current in
      current.settings[key] = next
      current.settingsTimes[key] = now
    }
    persist { [store] in try await store.putSettings(key: key, settings: next, updatedAt: now) }
    forget([settingsTombstone + key])
    sendToSync(LocalChange(settings: [key: SavedSettings(next, updatedAt: now)]))
  }

  /// Turn a topic off in the feeds `ids`, or back on when it is off in all of them, in every view
  /// they appear in. From an article the list keeps its rows until the next refresh or view
  /// change; from the settings screen everything takes effect at once.
  public func toggleTopic(_ ids: [String], _ topic: String, fromArticle: Bool) {
    let turnOff = topicState(state.settings, ids, topic) != .off
    for id in ids where topicOff(feedSettings(state.settings, id), topic) != turnOff {
      changeOffTopics(id, fromArticle: fromArticle) { offTopics in
        turnOff
          ? offTopics + [topic]
          : offTopics.filter { known in known.caseInsensitiveCompare(topic) != .orderedSame }
      }
    }
  }

  /// Turn a section off in the feeds `ids`, with every section under it, or back on with every
  /// section above it when it is off in all of them; from an article the list holds as it does
  /// for a topic.
  public func toggleSection(_ ids: [String], _ place: String, fromArticle: Bool) {
    let turnOff = sectionState(state.settings, ids, place) != .off
    for id in ids where sectionOff(feedSettings(state.settings, id).offTopics, place) != turnOff {
      changeOffTopics(id, fromArticle: fromArticle) { offTopics in
        toggledSection(offTopics, place)
      }
    }
  }

  /// Add a word to each of the current view's feeds whose `list` lacks it.
  public func addWord(_ list: WordList, _ word: String) {
    for id in view().filterFeedIds {
      let words = list.of(feedSettings(state.settings, id))
      if !words.contains(where: { known in known.caseInsensitiveCompare(word) == .orderedSame }) {
        changeSettingsOf("feed:\(id)") { current in list.with(current, words + [word]) }
      }
    }
  }

  /// Remove a word from each of the current view's feeds whose `list` has it.
  public func removeWord(_ list: WordList, _ word: String) {
    for id in view().filterFeedIds {
      let words = list.of(feedSettings(state.settings, id))
      let kept = words.filter { known in known.caseInsensitiveCompare(word) != .orderedSame }
      if kept.count != words.count {
        changeSettingsOf("feed:\(id)") { current in list.with(current, kept) }
      }
    }
  }

  /// Delete the words and filters older versions stored for a group or All items, which only
  /// feeds have now.
  private func clearViewFilters() {
    for (key, saved) in state.settings
    where !key.hasPrefix("feed:")
      && (!saved.hideWords.isEmpty || !saved.onlyWords.isEmpty || !saved.offTopics.isEmpty)
    {
      changeSettingsOf(key) { current in
        var cleared = current
        cleared.hideWords = []
        cleared.onlyWords = []
        cleared.offTopics = []
        return cleared
      }
    }
  }

  private func changeOffTopics(
    _ feedId: String, fromArticle: Bool, _ change: ([String]) -> [String]
  ) {
    let key = "feed:\(feedId)"
    let before = state.settings[key] ?? defaultSettings
    update { current in
      if !fromArticle {
        current.heldTopics = [:]
      } else if current.heldTopics[key] == nil {
        current.heldTopics[key] = before.offTopics
      }
    }
    changeSettingsOf(key) { current in
      var changed = current
      changed.offTopics = change(current.offTopics)
      return changed
    }
  }

  /// Open an entry. The one that was open is marked read now, since it has been left; the new one
  /// is marked only when it is left in turn, so an article that fails to show is never counted as
  /// read.
  ///
  /// Once its body shows, the bodies and first pictures of the entries on both sides are made
  /// ready, downloaded from the account when this device lacks them and data is not being saved.
  /// What is ready, the entry just left included, is kept while it is at most ``keepDistance``
  /// away, so going back shows it at once.
  public func open(_ id: String) {
    let previousId = state.currentId == id ? "" : state.currentId
    openTask?.cancel()
    update { current in
      if !current.bodyId.isEmpty {
        current.aheadBodies[current.bodyId] = current.body
      }
      let ready = current.aheadBodies[id]
      current.currentId = id
      current.body = ready ?? ""
      current.bodyId = ready == nil ? "" : id
    }
    if !previousId.isEmpty {
      leave(previousId)
    }
    if let entry = state.entries.first(where: { candidate in candidate.id == id }) {
      openTask = Task { @MainActor in
        await self.showOpened(entry)
      }
    }
  }

  private func showOpened(_ entry: Entry) async {
    await awaitWrites()
    guard !Task.isCancelled else { return }
    let html = await bodyOf(entry, download: true)
    guard !Task.isCancelled else { return }
    if !html.isEmpty && !entry.bodyHash.isEmpty
      && bodyMayBeGone(addedAt: entry.addedAt, now: clock())
    {
      sync?.restoreBody(hash: entry.bodyHash, text: html)
    }
    let body = await shownBody(entry, html)
    guard !Task.isCancelled else { return }
    update { current in
      if current.currentId == entry.id {
        current.body = body
        current.bodyId = entry.id
      }
    }
    await prepareNeighbors(entry.id)
  }

  /// Close the open entry, marking it read.
  public func close() {
    let previousId = state.currentId
    openTask?.cancel()
    update { current in
      current.currentId = ""
      current.body = ""
      current.bodyId = ""
      current.aheadBodies = [:]
      current.aheadPictures = [:]
    }
    if !previousId.isEmpty {
      leave(previousId)
    }
  }

  /// An entry's stored body, else, when `download` is set, the one the account shares under its
  /// hash (then kept); empty when there is none.
  private func bodyOf(_ entry: Entry, download: Bool) async -> String {
    let html: String
    do {
      html = try await store.getBody(entryId: entry.id)
    } catch {
      // A body the store cannot read (such as one too large for it) falls back to the summary.
      logger.warning("reading a body failed: \(String(describing: error))")
      html = ""
    }
    if download && html.isEmpty && !entry.bodyHash.isEmpty {
      return await downloadedBody(entry)
    } else {
      return html
    }
  }

  /// The body the account shares under an entry's hash, stored; one download serves everyone asking,
  /// and goes on when they leave.
  private func downloadedBody(_ entry: Entry) async -> String {
    let entryId = entry.id
    if let download = bodyDownloads[entryId] {
      return await download.value
    } else {
      let download = Task { @MainActor in
        let shared = await self.sync?.fetchBody(hash: entry.bodyHash) ?? ""
        // its entry may have been removed meanwhile
        if !shared.isEmpty && self.entryById(entryId) != nil {
          self.persist { [store = self.store] in
            try await store.putBody(entryId: entryId, html: shared)
          }
          await self.awaitWrites()
        }
        self.bodyDownloads[entryId] = nil
        return shared
      }
      bodyDownloads[entryId] = download
      return await download.value
    }
  }

  /// An entry's body as the article shows it: sanitized, or its summary when it has none.
  private func shownBody(_ entry: Entry, _ html: String) async -> String {
    let base = entry.url.orIfEmpty(entryFeed(entry.feedId)?.url ?? "")
    return await Self.offMain {
      html.isEmpty
        ? plainBody(entry.summary.orIfEmpty(entry.excerpt)) : sanitize(html, baseUrl: base)
    }
  }

  /// Drop what is ready but out of reach of the open entry, and ready the entries on either side of
  /// it.
  private func prepareNeighbors(_ id: String) async {
    let rows = view().visible
    if let reach = withinReach(rows, id) {
      update { current in
        if current.currentId == id {
          current.aheadBodies = current.aheadBodies.filter { near in reach.contains(near.key) }
          current.aheadPictures = current.aheadPictures.filter { near in reach.contains(near.key) }
        }
      }
    }
    await withDiscardingTaskGroup { group in
      for neighbor in neighborsOf(rows, id) {
        group.addTask { await self.prepareNeighbor(neighbor, of: id) }
      }
    }
  }

  /// Ready one neighbor of the open entry `openId`: its body and, unless data is being saved, its
  /// first pictures.
  private func prepareNeighbor(_ entry: Entry, of openId: String) async {
    let saving = savingData()
    if state.aheadBodies[entry.id] == nil || !(saving || state.aheadPictures[entry.id] != nil) {
      let html = await bodyOf(entry, download: !saving)
      let shown = await shownBody(entry, html)
      let imageUrl = entry.imageUrl
      let pictures = saving ? nil : await Self.offMain { aheadPictures(imageUrl, shown) }
      update { current in
        if current.currentId == openId {
          // A summary shows ahead only when no body will replace it, so the page does not change
          // under the reader.
          if !html.isEmpty || entry.bodyHash.isEmpty || !saving {
            current.aheadBodies[entry.id] = shown
          }
          if let pictures {
            current.aheadPictures[entry.id] = pictures
          }
        }
      }
    }
  }

  /// Flip the starred mark on the open entry.
  public func toggleStar() {
    toggleStarFor(state.currentId)
  }

  /// Flip the read mark the open entry shows; see ``ReaderState/shownRead(_:)``.
  public func toggleRead() {
    if let entry = entryById(state.currentId) {
      toggleOpenRead(entry)
    }
  }

  /// Flip the starred mark on one entry.
  public func toggleStarFor(_ id: String) {
    if var changed = entryById(id) {
      changed.starred.toggle()
      changed.updatedAt = clock()
      let saved = changed
      update { current in
        current.entries = current.entries.map { item in item.id == id ? saved : item }
      }
      persist { [store] in try await store.updateEntries([saved]) }
      sendToSync(LocalChange(entries: [saved]))
    }
  }

  /// Flip the read mark on one entry.
  public func toggleReadFor(_ id: String) {
    if let entry = entryById(id) {
      if id == state.currentId {
        toggleOpenRead(entry)
      } else {
        setRead([id], !entry.read)
      }
    }
  }

  /// Mark everything in the current view as read: what it lists and what its unread count
  /// includes.
  public func markAllRead() {
    let current = state
    let view = viewOf(current)
    let shown = Set(view.visible.map(\.id))
    let marked = view.baseEntries.filter { entry in markedByMarkAllRead(current, shown, entry) }
      .map(\.id)
    if !marked.isEmpty {
      setRead(marked, true)
    }
  }

  /// Give a feed its own name; a blank name is ignored.
  public func renameFeed(_ id: String, _ name: String) {
    let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !title.isEmpty {
      changeFeeds(
        where: { feed in feed.id == id },
        change: { feed in
          feed.title = title
          feed.renamed = true
        })
    }
  }

  /// Rename a group; if the name is taken, the two groups become one.
  public func renameFolder(_ from: String, _ name: String) {
    let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !target.isEmpty && target != from {
      changeFeeds(where: { feed in feed.folder == from }, change: { feed in feed.folder = target })
      // The renamed group keeps its sidebar place until the next refresh.
      update { current in
        if let rank = current.frozenRank, let place = rank["folder:\(from)"],
          rank["folder:\(target)"] == nil
        {
          current.frozenRank?["folder:\(target)"] = place
        }
      }
      let settings = state.settings
      if let old = settings["folder:\(from)"], settings["folder:\(target)"] == nil {
        let now = clock()
        let key = "folder:\(target)"
        update { current in
          current.settings[key] = old
          current.settingsTimes[key] = now
        }
        persist { [store] in try await store.putSettings(key: key, settings: old, updatedAt: now) }
        forget([settingsTombstone + key])
        sendToSync(LocalChange(settings: [key: SavedSettings(old, updatedAt: now)]))
      }
      removeSettings("folder:\(from)")
      select(.folder(target))
    }
  }

  /// Delete a group: its feeds stay, but belong to no group.
  public func deleteFolder(_ name: String) {
    changeFeeds(where: { feed in feed.folder == name }, change: { feed in feed.folder = "" })
    removeSettings("folder:\(name)")
    select(.all)
  }

  /// Move a feed into a group; an empty name takes it out of any group.
  public func setFolder(_ id: String, _ folder: String) {
    let name = folder.trimmingCharacters(in: .whitespacesAndNewlines)
    changeFeeds(where: { feed in feed.id == id }, change: { feed in feed.folder = name })
    select(state.selection)
  }

  /// Remove a feed and everything stored for it.
  public func removeFeed(_ id: String) {
    let now = clock()
    let hadSettings = state.settings["feed:\(id)"] != nil
    dropFeed(id, removedAt: now)
    var removedSettings: [String: Int64] = [:]
    if hadSettings {
      remember([settingsTombstone + "feed:\(id)": now])
      removedSettings["feed:\(id)"] = now
    }
    sendToSync(LocalChange(removedFeeds: [id: now], removedSettings: removedSettings))
  }

  /// Remove a feed, its entries and its settings here, leaving a tombstone.
  private func dropFeed(_ id: String, removedAt: Int64) {
    update { current in
      current.settings["feed:\(id)"] = nil
      current.settingsTimes["feed:\(id)"] = nil
      current.feeds.removeAll { feed in feed.id == id }
      current.entries.removeAll { entry in entry.feedId == id }
    }
    persist { [store] in try await store.deleteFeed(feedId: id) }
    remember([feedTombstone + id: removedAt])
    select(state.selection)
  }

  /// Remove a view's settings, leaving a tombstone so the removal syncs.
  private func removeSettings(_ key: String) {
    if state.settings[key] != nil {
      let now = clock()
      update { current in
        current.settings[key] = nil
        current.settingsTimes[key] = nil
      }
      persist { [store] in try await store.deleteSettings(key: key) }
      remember([settingsTombstone + key: now])
      sendToSync(LocalChange(removedSettings: [key: now]))
    }
  }

  private func remember(_ tombstones: [String: Int64]) {
    update { current in current.tombstones.merge(tombstones) { _, new in new } }
    persist { [store] in try await store.putTombstones(tombstones) }
  }

  private func forget(_ keys: [String]) {
    let present = keys.filter { key in state.tombstones[key] != nil }
    if !present.isEmpty {
      update { current in
        for key in present {
          current.tombstones[key] = nil
        }
      }
      persist { [store] in try await store.deleteTombstones(keys: present) }
    }
  }

  /// Check feeds now whatever their schedule says. With no ids, every feed.
  ///
  /// Requests are still conditional, so unchanged feeds cost little. The list keeps the rows it
  /// shows, read ones included (see ``ReaderState/frozenList``), until the last refresh under way
  /// ends, when in one change the lists take in everything that arrived and drop read articles and
  /// held topics, the sidebar order is worked out again and the list goes back to its top. What
  /// the checks it did not wait for bring after that, even into an empty list, waits for the list
  /// to be next settled. Throws only when the stored data cannot be read.
  public func refresh(_ feedIds: [String] = []) async throws {
    try await load()
    // Held before the article below closes, so its row stays too.
    let shown = FrozenList(key: viewKey(state.selection), ids: view().visible.map(\.id))
    update { current in
      current.refreshCount += 1
      current.frozenList = current.frozenList ?? shown
    }
    let open = state
    if open.unreadOnly && open.selection != .starred && entryById(open.currentId)?.read == true {
      close()
    }
    startHttpUpgrades()
    let started = clock()
    await checkNow(feedIds)
    let remaining = minRefreshMillis - (clock() - started)
    if remaining > 0 {
      try? await waits.sleep(milliseconds: remaining)
    }
    update { current in
      let left = current.refreshCount - 1
      if left > 0 {
        current.refreshCount = left
      } else {
        current = current.settled()
        current.refreshCount = 0
        // the list goes back to its top, so read articles go with what it held
        current.pinned = []
        current.heldTopics = [:]
        current.frozenList = nil
        current.refreshesEnded = current.refreshesEnded + 1
      }
    }
  }

  private func startHttpUpgrades() {
    if state.feeds.contains(where: { feed in isPlainHttp(feed.url) && !httpTried.contains(feed.id) }
    ) {
      Task { @MainActor in await self.upgradeHttpFeeds() }
    }
  }

  /// Check feeds now (every feed when `feedIds` is empty) and wait for the first ones (see
  /// ``planRefresh(_:nowMs:scheduleOf:)``), showing nothing while they are checked.
  private func checkNow(_ feedIds: [String]) async {
    let now = clock()
    let wanted = Set(feedIds)
    // a plain http feed is never fetched; its https address is tried apart from the schedule
    let chosen = state.feeds.filter { feed in
      (wanted.isEmpty || wanted.contains(feed.id)) && !isPlainHttp(feed.url)
    }
    let requests: [CheckRequest]
    if chosen.count <= smallRefresh {
      requests = chosen.map { feed in
        CheckRequest(
          feedId: feed.id, probability: 1.0, foreground: true, timeoutMs: foregroundTimeoutMs)
      }
    } else {
      let plan = planRefresh(chosen, nowMs: now) { feed in feed.schedule }
      requests = plan.ordered.enumerated().map { index, feed in
        let waited = index < plan.foreground
        return CheckRequest(
          feedId: feed.id, probability: plan.probabilities[index], foreground: waited,
          timeoutMs: waited ? foregroundTimeoutMs : fetchTimeoutMs)
      }
    }
    let checks = await queue.enqueue(requests)
    for (check, request) in checks where request.foreground {
      await check.settled.wait()
    }
    if await queue.busy() {
      onBackgroundWork()
    }
  }

  /// Check the feeds in the current view now.
  public func refreshView() async throws {
    try await refresh(view().viewFeedIds)
  }

  /// Start the checks the app makes when it opens: load, try plain http feeds over https, and
  /// queue a check of every feed, those past their due time first and waited for, the rest after,
  /// likelier ones first.
  ///
  /// Returns once the feeds past due are saved or `waitMs` has passed, whichever is first, and at
  /// once when the device is offline. The other checks go on in the background. Nothing shows as
  /// refreshing, the list keeps its rows, or stays empty, and the sidebar keeps the order worked
  /// out at load.
  public func openChecks(waitMs: Int64 = openingWaitMs) async throws {
    try await load()
    startHttpUpgrades()
    let now = clock()
    // a plain http feed is never fetched; its https address is tried apart from the schedule
    let requests = state.feeds.filter { feed in !isPlainHttp(feed.url) }.map { feed in
      CheckRequest(
        feedId: feed.id, probability: refreshProbability(feed.schedule, nowMs: now),
        foreground: feed.schedule.nextFetch <= now, timeoutMs: fetchTimeoutMs)
    }
    let checks = await queue.enqueue(requests)
    if await queue.busy() {
      onBackgroundWork()
    }
    if online() {
      await waitAtMost(waitMs, clock: waits) {
        for (check, request) in checks where request.foreground {
          await check.stored.wait()
        }
      }
    }
  }

  /// Queue background checks of the feeds whose schedule says they are due, without waiting for
  /// them, as the extension's timer does while the web app is open; nothing before the stored
  /// data is loaded. Call it every ``dueCheckMs`` while the app is on screen.
  public func queueDue() async {
    if state.loaded {
      let now = clock()
      let due = scheduledFeeds().filter { feed in feed.schedule.nextFetch <= now }
      _ = await queue.enqueue(backgroundRequests(due, now))
      if await queue.busy() {
        onBackgroundWork()
      }
    }
  }

  /// Check the feeds whose schedule says they are due, and those that may go along with them (see
  /// `wakeBatch`), through the same queue, and wait until they are saved; for a background refresh.
  public func refreshDue() async throws {
    if clearFirst {
      try await load()
    }
    let now = clock()
    func batch(_ feeds: [Feed]) -> [Feed] {
      wakeBatch(feeds.filter { feed in !isPlainHttp(feed.url) }, nowMs: now) { feed in
        feed.schedule
      }
    }
    var due = state.loaded
    if !due {
      due = !batch(try await store.loadFeeds()).isEmpty
    }
    if due {
      try await load()
      let batch = batch(state.feeds)
      for (check, _) in await queue.enqueue(backgroundRequests(batch, now)) {
        await check.stored.wait()
      }
    }
  }

  /// The feeds on the schedule; plain http ones never are.
  private func scheduledFeeds() -> [Feed] {
    state.feeds.filter { feed in !isPlainHttp(feed.url) }
  }

  /// Whether to tell the person that the system holds back checks and articles were probably
  /// missed: once per ``delayPending``, and never while the system does not hold the app back,
  /// which `restricted` says.
  public func takeDelayPrompt(restricted: Bool) -> Bool {
    let pending = delayPending
    if pending {
      delayPending = false
      preferences.delayPending = false
    }
    return pending && restricted
  }

  /// Background checks of `feeds`, those likeliest to have lost articles first.
  private func backgroundRequests(_ feeds: [Feed], _ now: Int64) -> [CheckRequest] {
    feeds.map { feed in
      CheckRequest(
        feedId: feed.id, probability: lossProbability(feed.schedule, nowMs: now),
        foreground: false, timeoutMs: fetchTimeoutMs)
    }
  }

  /// When to ask for the next background refresh, one being asked for at `setFor` if it is (see
  /// `nextRefreshAt`); nil with no feeds.
  public func nextRefresh(setFor: Int64? = nil) async throws -> Int64? {
    try await load()
    return nextRefreshAt(scheduledFeeds().map(\.schedule), nowMs: clock(), setFor: setFor)
  }

  /// Stop the checks no screen waits for, once what they found so far is saved.
  public func stopBackgroundChecks() async {
    await queue.stopBackground()
    await awaitWrites()
  }

  /// Wait until every queued check, including those a refresh left to the background, is saved,
  /// and an empty list takes in what arrives again.
  public func awaitChecks() async {
    await queue.awaitIdle()
  }

  /// Throw when everything here was removed since there had been `count` removals.
  private func checkNotCleared(since count: Int) throws {
    if clears != count {
      throw CancellationError()
    }
  }

  /// Subscribe to a feed by address. The address may also be a web page or a profile on a service
  /// with feeds; its feed is found and used. Throws ``FeedProblemError`` with the reason on
  /// failure.
  public func addFeed(_ input: String) async throws {
    try await load()
    update { current in current.adding = true }
    defer { update { current in current.adding = false } }
    let clearsBefore = clears
    let start = normalizeUrl(input)
    if isPlainHttp(start) {
      throw FeedProblemError(.httpRefused)
    } else if HttpUrl(start)?.isHttps != true {
      throw FeedProblemError(.notWebAddress)
    }
    let found = try await discover(start)
    try checkNotCleared(since: clearsBefore)
    let id = feedId(found.url)
    let addresses = [found.url]
    let existing = followed(state.feeds, id, addresses)
    let plain = plainAddress(found.url)
    // a feed followed at the plain http form of this address moves here when it is the same
    // feed; a different one stays as it is
    let atHttp = state.feeds.first { feed in
      feed.url == plain && sameFeed(knownOf(feed), found.parsed)
    }
    if let existing {
      select(.feedView(existing.id))
    } else if let atHttp {
      await moveToHttps([
        (atHttp, HttpsMatch(url: found.url, feed: found.parsed, outcome: found.outcome))
      ])
      select(.feedView(atHttp.id))
    } else {
      var icon = found.parsed.iconUrl
      if icon.isEmpty {
        icon = await findIcon(found.parsed.siteUrl.orIfEmpty(found.url))
        try checkNotCleared(since: clearsBefore)
      }
      let feed = Feed(
        id: id, url: found.url, title: found.parsed.title.orIfEmpty(hostOf(found.url)),
        siteUrl: found.parsed.siteUrl, icon: icon, renamed: false, folder: "", error: "",
        updatedAt: clock())
      // The same feed may have come from the account while the site was being looked up.
      let added = followed(state.feeds, id, addresses) == nil
      if added {
        update { current in current.feeds.append(feed) }
        persist { [store] in try await store.putFeeds([feed]) }
        forget([feedTombstone + id])
        sendToSync(LocalChange(feeds: [feed]))
        let now = clock()
        let result = await Self.offMain {
          checkOutcome(feed.schedule, url: feed.url, outcome: found.outcome, now: now)
        }
        // the sidebar keeps its order, with the new feed last, until the next refresh
        await applyChecks([FinishedCheck(feed: feed, result: result, checkedAt: now)])
      }
      select(.feedView(followed(state.feeds, id, addresses)?.id ?? id))
    }
    if case .feedView(let shown) = state.selection {
      reveal(shown)
    }
  }

  /// Subscribe to every feed in an OPML file and start checking them: into `group` when given
  /// (empty for no group), else into the file's own folders.
  ///
  /// A plain http feed is tried over https and added there when it serves the same feed;
  /// otherwise it is left out. Returns how many feeds the file lists, how many of them were new,
  /// and how many http feeds were left out.
  public func importOpml(_ source: String, group: String? = nil) async throws -> ImportResult {
    try await load()
    update { current in current.adding = true }
    defer { update { current in current.adding = false } }
    let clearsBefore = clears
    let listed = await Self.offMain {
      parseOpml(source).compactMap { item -> OpmlFeed? in
        let url = normalizeUrl(item.url)
        if url.isEmpty {
          return nil
        } else {
          var normalized = item
          normalized.url = url
          return normalized
        }
      }
    }
    let following = Set(state.feeds.map(\.url))
    let fetcher = self.fetcher
    let resolved = await mapConcurrently(listed, limit: probeConcurrency) { item in
      let secure = upgradedAddress(item.url)
      if isPlainHttp(item.url) && !following.contains(item.url) && !following.contains(secure) {
        let probe = await Self.probe(
          KnownFeed(url: item.url, title: item.title, siteUrl: item.siteUrl), fetcher: fetcher)
        return (item, probe.match?.url ?? "")
      } else {
        return (item, secure)
      }
    }
    try checkNotCleared(since: clearsBefore)
    return importResolved(resolved, group: group)
  }

  /// Add listed feeds, each with the https address it resolved to (empty when none was found).
  private func importResolved(_ items: [(OpmlFeed, String)], group: String?) -> ImportResult {
    let usable = items.filter { _, url in HttpUrl(url)?.isHttps == true }
    let feeds = state.feeds
    var added: [Feed] = []
    for (item, url) in usable {
      let id = feedId(url)
      if followed(feeds, id, [url, item.url]) == nil
        && !added.contains(where: { feed in feed.id == id })
      {
        added.append(
          Feed(
            id: id, url: url, title: item.title.orIfEmpty(hostOf(url)),
            siteUrl: upgradedAddress(item.siteUrl), icon: faviconFor(url), renamed: false,
            folder: (group ?? item.folder).trimmingCharacters(in: .whitespacesAndNewlines),
            error: "", updatedAt: clock()))
      }
    }
    let newFeeds = added
    update { current in
      let present = Set(current.feeds.map(\.id))
      current.feeds += newFeeds.filter { feed in !present.contains(feed.id) }
    }
    persist { [store] in try await store.putFeeds(newFeeds) }
    forget(added.map { feed in feedTombstone + feed.id })
    sendToSync(LocalChange(feeds: added))
    if !added.isEmpty {
      // The loading screen holds the person until the new feeds' first check is in.
      update { current in current.importing += 1 }
      let ids = added.map(\.id)
      Task { @MainActor in
        await self.checkNow(ids)
        self.update { current in current.importing -= 1 }
      }
    }
    return ImportResult(found: items.count, added: added.count, skipped: items.count - usable.count)
  }

  /// Search Feedly for feeds about `query`; empty when nothing is found or it does not answer. A
  /// plain http result is shown at its https address only when that serves the same feed, and
  /// left out otherwise.
  public func searchFeeds(_ query: String) async -> [FeedHit] {
    update { current in current.adding = true }
    defer { update { current in current.adding = false } }
    let outcome = await fetcher.fetch(feedSearchAddress(query), etag: "", lastModified: "")
    var found: [FeedHit] = []
    if outcome.status == 200 {
      found = await Self.offMain { parseFeedSearch(outcome.text) }
    }
    let fetcher = self.fetcher
    let checked = await mapConcurrently(found, limit: probeConcurrency) { hit in
      if isPlainHttp(hit.url) {
        var upgraded = hit
        upgraded.url =
          await Self.probe(
            KnownFeed(url: hit.url, title: hit.title, siteUrl: hit.siteUrl), fetcher: fetcher
          ).match?.url ?? ""
        return upgraded
      } else {
        return hit
      }
    }
    var seen = Set<String>()
    return checked.filter { hit in !hit.url.isEmpty && seen.insert(hit.url).inserted }
  }

  /// Try a plain http feed at its https address.
  @concurrent
  private nonisolated static func probe(_ known: KnownFeed, fetcher: any FeedFetcher) async
    -> Probe
  {
    let recording = RecordingFetcher(fetcher)
    let match = await probeHttps(known, fetcher: recording)
    // an address that may not be tried never will be, so there is nothing to wait for
    return Probe(
      match: match,
      settled: match != nil || !probeAllowed(known.url) || settledAnswer(recording.answer))
  }

  /// What is known of a followed feed to tell it from another; a name the person gave is not the
  /// feed's own.
  private func knownOf(_ feed: Feed) -> KnownFeed {
    let held = state.entries.filter { entry in entry.feedId == feed.id }
    return KnownFeed(
      url: feed.url, title: feed.renamed ? "" : feed.title, siteUrl: feed.siteUrl,
      guids: held.map(\.guid), links: held.map(\.url))
  }

  /// Try each plain http feed, once while the reader runs, at its https address; one whose try
  /// got no definite answer (offline, a timeout, a failing server) is tried again on the next
  /// refresh, up to ``unsettledTries`` tries. One that serves the same feed moves there (see
  /// `moveToHttps`). One that does not, or whose https address is already followed, keeps the
  /// http problem.
  private func upgradeHttpFeeds() async {
    let waiting = state.feeds.filter { feed in
      isPlainHttp(feed.url) && httpTried.insert(feed.id).inserted
    }
    let known = waiting.map { feed in (feed, knownOf(feed)) }
    let fetcher = self.fetcher
    let probes = await mapConcurrently(known, limit: probeConcurrency) { feed, known in
      (feed, await Self.probe(known, fetcher: fetcher))
    }
    var matches: [(Feed, HttpsMatch)] = []
    for (feed, probe) in probes {
      let misses = (httpMisses[feed.id] ?? 0) + (probe.settled ? 0 : 1)
      httpMisses[feed.id] = misses
      if !probe.settled && misses < unsettledTries {
        httpTried.remove(feed.id)
      }
      if let match = probe.match {
        matches.append((feed, match))
      }
    }
    if !matches.isEmpty {
      await moveToHttps(matches)
    }
  }

  /// Move plain http feeds to the https addresses found to serve them: same id, articles, marks
  /// and group, with the new address saved and sent like a person's change, so other devices move
  /// too, and the answer taken as its first check. A feed whose address changed meanwhile, or
  /// whose https address is already followed, stays.
  private func moveToHttps(_ matches: [(Feed, HttpsMatch)]) async {
    var found: [String: (triedUrl: String, match: HttpsMatch, newId: String)] = [:]
    for (feed, match) in matches {
      found[feed.id] = (feed.url, match, feedId(match.url))
    }
    let now = clock()
    var moved: [(Feed, HttpsMatch)] = []
    update { current in
      let ids = Set(current.feeds.map(\.id))
      let idsByUrl = Dictionary(grouping: current.feeds, by: \.url).mapValues { feeds in
        feeds.map(\.id)
      }
      let feeds = current.feeds.map { feed -> Feed in
        if let candidate = found[feed.id], candidate.triedUrl == feed.url {
          let taken =
            (candidate.newId != feed.id && ids.contains(candidate.newId))
            || (idsByUrl[candidate.match.url] ?? []).contains { id in id != feed.id }
          if taken {
            return feed
          } else {
            var updated = feed
            updated.schedule.etag = ""
            updated.schedule.lastModified = ""
            updated.schedule.hash = ""
            updated.schedule.nextFetch = 0
            updated.url = candidate.match.url
            updated.error = ""
            updated.updatedAt = now
            moved.append((updated, candidate.match))
            return updated
          }
        } else {
          return feed
        }
      }
      if !moved.isEmpty {
        current.feeds = feeds
      }
    }
    if !moved.isEmpty {
      let feeds = moved.map { feed, _ in feed }
      persist { [store] in try await store.putFeeds(feeds) }
      sendToSync(LocalChange(feeds: feeds))
      let finished = moved
      let checks = await Self.offMain {
        finished.map { feed, match in
          FinishedCheck(
            feed: feed,
            result: checkOutcome(feed.schedule, url: feed.url, outcome: match.outcome, now: now),
            checkedAt: now)
        }
      }
      await applyChecks(checks)
    }
  }

  /// A feed among `feeds` with this id or one of these addresses.
  private func followed(_ feeds: [Feed], _ id: String, _ urls: [String]) -> Feed? {
    feeds.first { feed in feed.id == id || urls.contains(feed.url) }
  }

  /// A feed's picture would not load: look once for the one its site announces, and use it;
  /// nothing changes when the site names none. The new picture stays on this device, like the
  /// details a check finds.
  public func refreshIcon(_ id: String) async {
    if let feed = entryFeed(id), iconsTried.insert(id).inserted {
      let icon = await siteIcon(feed.siteUrl.orIfEmpty(feed.url))
      if let icon, icon != feed.icon {
        var changed: Feed?
        update { current in
          if let index = current.feeds.firstIndex(where: { candidate in candidate.id == id }) {
            current.feeds[index].icon = icon
            changed = current.feeds[index]
          }
        }
        if let updated = changed {
          persist { [store] in try await store.putFeeds([updated]) }
        }
      }
    }
  }

  private func entryFeed(_ id: String) -> Feed? {
    state.feeds.first { feed in feed.id == id }
  }

  private func entryById(_ id: String) -> Entry? {
    id.isEmpty ? nil : state.entries.first { entry in entry.id == id }
  }

  private func update(_ change: (inout ReaderState) -> Void) {
    let before = state
    var next = before
    change(&next)
    state = next
    if before.feeds != next.feeds {
      directory.set(next.feeds)
    }
    if let snapshot, sameView(snapshot.state, next) {
      self.snapshot = Snapshot(state: next, view: snapshot.view)
    } else {
      scheduleSnapshot()
    }
  }

  private func persist(_ write: @escaping Write) {
    writes.yield(write)
  }

  private func changeFeeds(where which: (Feed) -> Bool, change: (inout Feed) -> Void) {
    let now = clock()
    let changed = state.feeds.filter(which).map { feed in
      var edited = feed
      change(&edited)
      edited.updatedAt = now
      return edited
    }
    let byId = Dictionary(
      changed.map { feed in (feed.id, feed) }, uniquingKeysWith: { _, last in last })
    update { current in current.feeds = current.feeds.map { feed in byId[feed.id] ?? feed } }
    if !changed.isEmpty {
      persist { [store] in try await store.putFeeds(changed) }
      sendToSync(LocalChange(feeds: changed))
    }
  }

  private func isValid(_ state: ReaderState, _ selection: Selection) -> Bool {
    switch selection {
    case .feedView(let id): state.feeds.contains { feed in feed.id == id }
    case .folder(let name): foldersOf(state.feeds).contains(name)
    default: true
    }
  }

  private func leave(_ id: String) {
    if let entry = entryById(id), !(entry.read || state.keptUnread.contains(id)) {
      setRead([id], true)
    }
    keepUnread(id, false)
  }

  /// Flip the read mark the open entry shows. An unread one waiting to be marked read on leaving
  /// stops waiting and saves nothing; one that has stopped is marked read now; a read one is
  /// marked unread and stays so on leaving.
  private func toggleOpenRead(_ entry: Entry) {
    if entry.read {
      keepUnread(entry.id, true)
      setRead([entry.id], false)
    } else if state.keptUnread.contains(entry.id) {
      keepUnread(entry.id, false)
      setRead([entry.id], true)
    } else {
      keepUnread(entry.id, true)
    }
  }

  private func keepUnread(_ id: String, _ kept: Bool) {
    if state.keptUnread.contains(id) != kept {
      update { current in
        if kept {
          current.keptUnread.insert(id)
        } else {
          current.keptUnread.remove(id)
        }
      }
    }
  }

  private func setRead(_ ids: [String], _ read: Bool) {
    let wanted = Set(ids)
    let now = clock()
    let changed = state.entries.filter { entry in wanted.contains(entry.id) }.map { entry in
      var marked = entry
      marked.read = read
      marked.updatedAt = now
      return marked
    }
    let byId = Dictionary(
      changed.map { entry in (entry.id, entry) }, uniquingKeysWith: { _, last in last })
    update { current in
      current.entries = current.entries.map { entry in byId[entry.id] ?? entry }
      if read {
        current.pinned.formUnion(wanted)
      }
    }
    if !changed.isEmpty {
      persist { [store] in try await store.updateEntries(changed) }
      sendToSync(LocalChange(entries: changed))
    }
  }

  /// Store changes from the account; nothing here is sent back. New articles and feeds wait for
  /// the lists to be settled.
  fileprivate func applyRemote(_ change: RemoteChange) async {
    for (id, removedAt) in change.removedFeeds {
      dropFeed(id, removedAt: removedAt)
    }
    var forgotten: [String] = []
    if !change.feeds.isEmpty {
      let incoming = change.feeds.map(markedHttp)
      let byId = Dictionary(
        incoming.map { feed in (feed.id, feed) }, uniquingKeysWith: { _, last in last })
      update { current in
        let known = Set(current.feeds.map(\.id))
        var next = current
        next.feeds =
          current.feeds.map { feed in byId[feed.id] ?? feed }
          + incoming.filter { feed in !known.contains(feed.id) }
        current = heldArrival(current, next)
      }
      persist { [store] in try await store.putFeeds(incoming) }
      forgotten += change.feeds.map { feed in feedTombstone + feed.id }
    }
    if !change.entries.isEmpty {
      let incoming = change.entries.map(cappedEntry)
      let byId = Dictionary(
        incoming.map { entry in (entry.id, entry) }, uniquingKeysWith: { _, last in last })
      update { current in
        let known = Set(current.entries.map(\.id))
        let shown = Set(viewOf(current).visible.map(\.id))
        // An article read elsewhere stays listed until the view changes, as one read here does.
        let readElsewhere = incoming.filter { entry in entry.read && shown.contains(entry.id) }
          .map(\.id)
        var next = current
        next.entries =
          current.entries.map { entry in byId[entry.id] ?? entry }
          + incoming.filter { entry in !known.contains(entry.id) }
        next.pinned.formUnion(readElsewhere)
        current = heldArrival(current, next)
      }
      persist { [store] in try await store.updateEntries(incoming) }
    }
    for (key, saved) in change.settings {
      update { current in
        current.settings[key] = saved.settings
        current.settingsTimes[key] = saved.updatedAt
      }
      persist { [store] in
        try await store.putSettings(key: key, settings: saved.settings, updatedAt: saved.updatedAt)
      }
      forgotten.append(settingsTombstone + key)
    }
    for (key, removedAt) in change.removedSettings {
      update { current in
        current.settings[key] = nil
        current.settingsTimes[key] = nil
      }
      persist { [store] in try await store.deleteSettings(key: key) }
      remember([settingsTombstone + key: removedAt])
    }
    forget(forgotten)
    clearViewFilters()
    if !change.feeds.isEmpty {
      select(state.selection)
    }
    await awaitWrites()
  }

  /// Forget every tombstone.
  fileprivate func forgetRemovals() async {
    forget(Array(state.tombstones.keys))
    await awaitWrites()
  }

  /// Mark feeds as changed now, without sending them.
  fileprivate func renewFeeds(_ ids: Set<String>) async {
    let now = clock()
    update { current in
      for index in current.feeds.indices where ids.contains(current.feeds[index].id) {
        current.feeds[index].updatedAt = now
      }
    }
    let renewed = state.feeds.filter { feed in ids.contains(feed.id) }
    persist { [store] in try await store.putFeeds(renewed) }
    await awaitWrites()
  }

  /// Remove every feed, entry, body, setting and tombstone on this device, and drop the checks and
  /// downloads under way, so none of them saves anything after.
  fileprivate func clearLocal() async throws {
    clears += 1
    openTask?.cancel()
    bodyDownloads = [:]
    update { current in
      current.keptUnread = []
      current.feeds = []
      current.entries = []
      current.settings = [:]
      current.settingsTimes = [:]
      current.tombstones = [:]
      current.pinned = []
      current.heldTopics = [:]
      current.currentId = ""
      current.body = ""
      current.bodyId = ""
      current.aheadBodies = [:]
      current.aheadPictures = [:]
      current.frozenRank = [:]
      current.heldEntries = nil
      current.heldFeeds = nil
      current.frozenList = nil
    }
    select(.all)
    await queue.dropAll()
    await applying?.value
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      persist { [store] in
        do {
          try await store.clear()
          continuation.resume()
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  /// Fetch and judge one feed; nil when the fetch ran out of a time shorter than the full one.
  private func checkFeed(_ feed: Feed, timeoutMs: Int64) async -> FinishedCheck? {
    let startedAt = clock()
    let outcome = await fetcher.fetch(
      feed.url, etag: feed.schedule.etag, lastModified: feed.schedule.lastModified,
      timeoutMs: timeoutMs)
    if outcome.timedOut && timeoutMs < fetchTimeoutMs {
      return nil
    } else {
      let now = clock()
      let unanswered = outcome.status == 0 && !outcome.insecure
      // With no network, or suspended by the system partway, the site was not at fault, so the feed
      // stays due rather than backing off.
      let result: CheckResult
      if unanswered && !online() {
        offlineAt = now
        result = CheckResult(schedule: feed.schedule, pulled: nil)
      } else if unanswered && now - startedAt > timeoutMs + frozenMarginMs {
        result = CheckResult(schedule: feed.schedule, pulled: nil)
      } else {
        result = await Self.offMain {
          checkOutcome(feed.schedule, url: feed.url, outcome: outcome, now: now)
        }
      }
      return FinishedCheck(feed: feed, result: result, checkedAt: now)
    }
  }

  /// Save checks: each feed's schedule, any new articles, its name and picture, and its status,
  /// in one write; batches apply one at a time, in the order they came.
  private func applyChecks(_ batch: [FinishedCheck]) async {
    let previous = applying
    let task = Task { @MainActor in
      await previous?.value
      await self.applyInTurn(batch)
    }
    applying = task
    await task.value
  }

  private func applyInTurn(_ batch: [FinishedCheck]) async {
    let delayed = batch.contains { finished in
      wasDelayed(
        finished.feed.schedule, finished.result, checkedAt: finished.checkedAt,
        offlineAt: offlineAt)
    }
    if delayed {
      preferences.delayPending = true
      delayPending = true
    }
    let known = Set(state.entries.map(\.id))
    let pulled = await Self.offMain {
      batch.compactMap { finished in
        finished.result.pulled.map { parsed in
          Self.newEntries(finished.feed.id, parsed, now: finished.checkedAt, known: known)
        }
      }
    }
    var savedFeeds: [Feed] = []
    var savedEntries: [Entry] = []
    update { current in
      var ids = Set(current.entries.map(\.id))
      var byId = Dictionary(
        current.feeds.map { feed in (feed.id, feed) }, uniquingKeysWith: { _, last in last })
      for finished in batch {
        if let latest = byId[finished.feed.id], latest.url == finished.feed.url {
          for found in pulled where found.feedId == latest.id {
            savedEntries += found.entries.filter { entry in ids.insert(entry.id).inserted }
          }
          let updated = describe(latest, finished)
          byId[latest.id] = updated
          savedFeeds.append(updated)
        }
      }
      var next = current
      next.feeds = current.feeds.map { feed in byId[feed.id] ?? feed }
      if !savedEntries.isEmpty {
        next.entries = current.entries + savedEntries
        current = heldArrival(current, next)
      } else {
        current = next
      }
    }
    let bodies = pulled.reduce(into: [String: String]()) { bodies, found in
      bodies.merge(found.bodies) { _, new in new }
    }
    if !savedFeeds.isEmpty || !savedEntries.isEmpty {
      let feeds = savedFeeds
      let entries = savedEntries
      let entryBodies = Dictionary(
        entries.map { entry in (entry.id, bodies[entry.id] ?? "") },
        uniquingKeysWith: { _, last in last })
      persist { [store, weak self] in
        do {
          try await store.putChecks(feeds: feeds, entries: entries, bodies: entryBodies)
        } catch {
          self?.forgetUnsaved(feeds, entries)
          throw error
        }
      }
    }
    if !savedEntries.isEmpty {
      sendToSync(LocalChange(added: savedEntries))
    }
  }

  /// Undo a batch the store could not save: its new entries leave memory, so they are not taken as
  /// known, and its feeds are sent whole on their next check.
  private func forgetUnsaved(_ feeds: [Feed], _ entries: [Entry]) {
    let lost = Set(entries.map(\.id))
    let reset = Set(feeds.map(\.id))
    update { current in
      current.entries.removeAll { entry in lost.contains(entry.id) }
      current.feeds = current.feeds.map { feed in
        if reset.contains(feed.id) {
          var cleared = feed
          cleared.schedule.hash = ""
          cleared.schedule.nextFetch = 0
          return cleared
        } else {
          return feed
        }
      }
    }
  }

  /// A feed after a check: its schedule and status, and the name, site and picture the feed now
  /// gives. Those stay on this device: they keep `updatedAt` and are not sent, so they never
  /// outweigh a person's change on another device, and every device reads them from the feed
  /// itself.
  private func describe(_ latest: Feed, _ finished: FinishedCheck) -> Feed {
    var described = latest
    if let pulled = finished.result.pulled {
      if !latest.renamed {
        described.title = pulled.title.orIfEmpty(latest.title)
      }
      described.siteUrl = pulled.siteUrl.orIfEmpty(latest.siteUrl)
      described.icon = pulled.iconUrl.orIfEmpty(latest.icon)
    }
    described.schedule = finished.result.schedule
    described.error = shownProblem(finished.result.schedule)
    return described
  }

  /// The articles of a pulled feed not in `known`, with their bodies.
  private nonisolated static func newEntries(
    _ feedId: String, _ parsed: ParsedFeed, now: Int64, known: Set<String>
  ) -> Pulled {
    var added: [Entry] = []
    var bodies: [String: String] = [:]
    for (index, item) in parsed.entries.enumerated() {
      let id = entryId(feedId, guid: item.guid)
      if !known.contains(id) && bodies[id] == nil {
        let html = String(item.html.prefix(maxStoredBodyChars))
        added.append(
          Entry(
            id: id, feedId: feedId, guid: item.guid, title: item.title, url: item.url,
            published: item.published == 0 ? now : item.published, dated: item.published != 0,
            author: item.author, imageUrl: item.imageUrl,
            excerpt: item.summary.orIfEmpty(excerpt(item.html)), summary: item.summary,
            categories: item.categories, read: false, starred: false, addedAt: now,
            position: index, bodyHash: item.html.isEmpty ? "" : sha256Hex(html),
            // Marks never set here, so any an account already has will win.
            updatedAt: 0, categorySchemes: item.categorySchemes, sourceUrl: item.sourceUrl))
        bodies[id] = html
      }
    }
    return Pulled(feedId: feedId, entries: added.map(cappedEntry), bodies: bodies)
  }

  /// Parse a feed off the main actor; nil when the text is not a feed.
  @concurrent
  private nonisolated static func parsedFeed(_ text: String, url: String) async throws
    -> ParsedFeed?
  {
    do {
      return try parseFeed(text, feedUrl: url)
    } catch is NotAFeedError {
      return nil
    }
  }

  private func discover(_ start: String) async throws -> Found {
    var waiting = [start]
    var tried = Set<String>()
    // What went wrong with the address as given; the usual feed paths tried after it mostly
    // answer 404, which says less.
    var failure = FeedProblem.noAnswer
    while !waiting.isEmpty && tried.count < maxDiscoveryTries {
      let url = waiting.removeFirst()
      if tried.insert(url).inserted {
        let outcome = await fetcher.fetch(url, etag: "", lastModified: "")
        let base = outcome.url.orIfEmpty(url)
        if outcome.status == 200, let parsed = try await Self.parsedFeed(outcome.text, url: base) {
          return Found(url: url, outcome: outcome, parsed: parsed)
        }
        if tried.count == 1 {
          if outcome.status == 200 {
            failure = .notAFeed
          } else if outcome.insecure {
            failure = .notHttps
          } else if outcome.status != 0 {
            failure = .status(outcome.status)
          } else {
            failure = .noAnswer
          }
          let page = outcome.status == 200 ? outcome.text : ""
          waiting += await Self.offMain { feedCandidates(base, html: page) }
        }
      }
    }
    throw FeedProblemError(failure)
  }

  /// The picture a site announces, or else the usual favicon address.
  private func findIcon(_ address: String) async -> String {
    await siteIcon(address) ?? faviconFor(address)
  }

  /// The picture a site's home page announces; nil when it could not be read or names none.
  private func siteIcon(_ address: String) async -> String? {
    let outcome = await fetcher.fetch(siteAddress(address), etag: "", lastModified: "")
    if outcome.status == 200 {
      return await Self.offMain { discoverIconLinks(outcome.text, base: address).first }
    } else {
      return nil
    }
  }
}

extension ReaderState {
  /// This state with everything that has arrived let into the lists and the sidebar's order
  /// worked out again.
  fileprivate func settled() -> ReaderState {
    var settled = self
    settled.frozenRank = frozenRankOf(feeds, entries, settings)
    settled.heldEntries = entryIds()
    settled.heldFeeds = feedIds()
    return settled
  }

  fileprivate func entryIds() -> Set<String> {
    Set(entries.map(\.id))
  }

  fileprivate func feedIds() -> Set<String> {
    Set(feeds.map(\.id))
  }
}
