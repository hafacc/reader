import ReaderCore
import os

/// How long sync waits, in milliseconds; tests shorten them.
public struct SyncTiming: Sendable, Equatable {
  /// Wait after a local change before writing, so bursts go in one batch.
  public var flushDelayMs: Int64
  /// Wait before trying the account again after a failed read.
  public var retryMs: Int64
  /// Pause between pages of entries older than the recent window.
  public var olderPauseMs: Int64
  /// The entry listener starts this far before the newest change seen, in case of clock skew.
  public var overlapMs: Int64

  /// Waits as given; the app's own by default.
  public init(
    flushDelayMs: Int64 = 1500,
    retryMs: Int64 = 30_000,
    olderPauseMs: Int64 = 2000,
    overlapMs: Int64 = 10 * 60 * 1000
  ) {
    self.flushDelayMs = flushDelayMs
    self.retryMs = retryMs
    self.olderPauseMs = olderPauseMs
    self.overlapMs = overlapMs
  }
}

// Time between looks at whether everything has been sent.
private let landedCheckMs: Int64 = 50

// Uploaded bodies between saves of which are left, since a long list takes time to save.
private let bodySaveEvery = 20

// Longest wait between upload tries, as a power of two times the retry wait.
private let maxBackoffShift = 3

/// Where sync logs.
let syncLogger = Logger(subsystem: "cc.hafa.reader", category: "sync")

/// One snapshot handled after the ones before it.
private typealias SerialTask = @MainActor @Sendable () async throws -> Void

/// The entry listener while it is being set up, so stopping it meanwhile still stops it.
@MainActor
private final class PendingListener {
  var cancelled = false
  var listener: Stop?
}

extension Array {
  /// The elements in consecutive groups of at most `size`.
  fileprivate func chunks(of size: Int) -> [[Element]] {
    stride(from: 0, to: count, by: size).map { start in
      Array(self[start..<Swift.min(start + size, count)])
    }
  }
}

/// Sync for one signed-in account; the same steps as the web's session in
/// `web/src/lib/sync/firebase.ts`.
///
/// It listens to the account's subscriptions, settings and entries, merges them with what is here
/// by last write wins, and writes local changes in batches shortly after they happen. The first
/// pass reads every account entry newest first, the last 90 days straight away and older pages
/// after, uploading this device's entries the account lacks; progress is saved so a restart
/// carries on. Nothing that came from the account is sent back.
///
/// ```swift
/// let session = Session(
///   store: store, uid: uid, host: host, preferences: preferences, online: online,
///   clock: SystemSyncClock(), onStatus: { report() })
/// session.start()
/// session.queue(LocalChange(entries: [starred]))
/// session.stop()
/// ```
///
/// `SyncEngine` makes and drives sessions; the app needs it rather than this.
@MainActor
public final class Session {
  private let store: any AccountStore
  private let uid: String
  private let host: any SyncHost
  private let preferences: any SyncPreferences
  private let online: WatchedValue<Bool>
  private let clock: any SyncClock
  private let onStatus: @MainActor () -> Void
  private let timing: SyncTiming
  private let tasks = TaskSet()
  private let serialTasks: AsyncStream<SerialTask>
  private let serialQueue: AsyncStream<SerialTask>.Continuation
  // The last body upload, which the next waits for, so they go one at a time.
  private var lastBodyUpload: Task<Void, Never>?
  // Entries whose body is to upload, by its hash, and the hashes known to be in the account.
  private var bodyEntries: [String: Set<String>] = [:]
  private var sharedBodies: Set<String> = []
  // Unsubscribed feeds whose entries in the account are still to be deleted.
  private var dropping = 0
  // Whether the first pass had finished before this session, so its settings are in the account.
  private let joinedBefore: Bool
  // Whether the server had every write at the last look, those of earlier sessions included.
  private var serverHasAll = false
  private var stops: [Stop] = []
  private var outbox = Outbox()
  private var flushRetrying = false
  private var checkedBodies: Set<String> = []
  private var broken: Set<String> = []
  private let subscriptionsReady = WatchedValue(false)
  private var outstanding = 0
  private var state: SyncState
  private var cursorHeld = false
  private var flushJob: Task<Void, Never>?
  private var creating: Task<Void, Never>?
  private var subscriptionsReconciled = false
  private var settingsReconciled = false
  private var stopped = false
  private var merging = false
  private var writeFailed = false
  // Whether the pass applying a retention to the account's entries is running.
  private var restamping = false
  /// Whether the choice of retention here is the one the server has; a pass runs only then.
  private var retentionConfirmed = false
  private var uploading = false
  private var listening = false
  // Failed tries in a row at uploading the entries found here, which sets the wait before the next.
  private var createFailures = 0

  /// Whether entries older than the recent window are still loading.
  public private(set) var loadingOlder = false

  /// Whether the account's feeds have come from the server and are stored here.
  public private(set) var feedsKnown = false

  // Whether the account's settings from the server, the entry listener's first changes from the
  // server, and the recent window of entries are stored here.
  private var settingsIn = false
  private var entriesIn = false
  private var recentIn = false

  /// Sync for the account `uid`, whose documents are in `store`; `onStatus` is called whenever
  /// what the status shows may have changed.
  public init(
    store: any AccountStore,
    uid: String,
    host: any SyncHost,
    preferences: any SyncPreferences,
    online: WatchedValue<Bool>,
    clock: any SyncClock,
    onStatus: @escaping @MainActor () -> Void,
    timing: SyncTiming = SyncTiming()
  ) {
    self.store = store
    self.uid = uid
    self.host = host
    self.preferences = preferences
    self.online = online
    self.clock = clock
    self.onStatus = onStatus
    self.timing = timing
    (serialTasks, serialQueue) = AsyncStream.makeStream(of: SerialTask.self)
    state = parseState(preferences.get(stateKey(uid)))
    joinedBefore = state.merged
  }

  /// Whether what the account had when this session began is stored here: its feeds and settings
  /// from the server, the entry listener's first changes from the server, and the recent window of
  /// entries; older ones may still be loading.
  public var caughtUp: Bool {
    feedsKnown && settingsIn && entriesIn && (recentIn || state.merged)
  }

  /// Whether something failed: a write, or a listener that has not come back yet.
  public var failed: Bool {
    writeFailed || !broken.isEmpty
  }

  /// Whether anything is being read or written.
  public var busy: Bool {
    merging || restamping || outstanding > 0 || flushJob != nil || creating != nil
  }

  /// How long the account keeps entries, as known here.
  public var retention: RetentionDays {
    retentionFromDays(state.account.retentionDays)
  }

  /// Listen for account changes, then load and upload what is missing.
  public func start() {
    startUploads()
    startListening()
  }

  /// Only send this device's changes and upload the entries it found, with no listeners and no
  /// pass over the account, as for a process started to check feeds in the background;
  /// `startListening()` adds the rest.
  public func startUploads() {
    if !uploading {
      uploading = true
      let serialTasks = serialTasks
      tasks.launch {
        for await task in serialTasks {
          do {
            try await task()
          } catch is CancellationError {
            return
          } catch {
            self.fail(error)
          }
        }
      }
      retryCreates()
      retryBodies()
    }
  }

  /// Listen for account changes, read the account's entries once and carry on any retention pass;
  /// once per session.
  public func startListening() {
    startUploads()
    if !listening {
      listening = true
      listenSubscriptions()
      listenSettings()
      listenEntries()
      tasks.launch {
        do {
          try await self.mergeAll()
        } catch is CancellationError {
        } catch {
          self.fail(error)
        }
      }
    }
  }

  /// Choose how long the account keeps entries: saved to the account for every device, then
  /// applied to the entries already there by a pass this device runs once the server has the choice.
  public func setRetention(_ retention: RetentionDays) {
    let days = retentionDays(retention)
    if days != state.account.retentionDays && !stopped {
      // stamped with the choice before, so should this device stop, another sees the pass is still
      // due
      let account = AccountDocument(
        retentionDays: days, updatedAt: clock.now(), stampedDays: state.account.retentionDays)
      updateState { current in
        current.account = account
        current.restamp = dueRestamp(nil, under: account)
      }
      retentionConfirmed = false
      writeAccount()
      onStatus()
    }
  }

  private func writeAccount() {
    let document = state.account
    tasks.launch {
      do {
        try await self.commit([.account(document)])
      } catch is CancellationError {
      } catch {
        self.fail(error)
      }
    }
  }

  /// Take up the account's retention when it changed elsewhere, or send this device's newer one;
  /// once the server has the choice held here, carry on the pass due under it.
  private func onAccount(_ copy: AccountCopy?) {
    if let copy {
      let mine = accountWinner(state.account, copy.document) == .local
      updateState { current in
        if let remote = copy.document, !mine {
          // the same choice may carry a newer record of what was stamped
          current.account = remote
        }
        current.restamp = dueRestamp(current.restamp, under: current.account)
      }
      retentionConfirmed = copy.fromServer && !mine
      if mine {
        writeAccount()
      }
      onStatus()
      resumeRestamp()
    }
  }

  private var restampReady: Bool {
    retentionConfirmed && state.restamp != nil && !stopped
  }

  private func resumeRestamp() {
    if restampReady && !restamping {
      restamping = true
      onStatus()
      tasks.launch {
        do {
          try await self.retrying { try await self.restampAll() }
        } catch is CancellationError {
        } catch {
          self.fail(error)
        }
        self.restamping = false
        self.onStatus()
      }
    }
  }

  /// Set the expiry of each of the account's entries to its retention, a page at a time in id
  /// order, carrying on from where the pass stopped.
  ///
  /// Each entry is read once; only those that change are written, and only while the account's
  /// choice is still the pass's.
  private func restampAll() async throws {
    while restampReady, let pass = state.restamp {
      let account = state.account
      let rows = try await store.readExpiryPage(after: pass.after, limit: batchLimit)
      let retention = retentionFromDays(pass.retentionDays)
      let changes = rows.compactMap { row -> (id: String, change: ExpiryChange)? in
        row.document
          .flatMap { document in
            restampedExpiry(document, current: row.expireAt, retention: retention)
          }
          .map { change in (row.id, change) }
      }
      let last = rows.last
      let finished = last == nil || rows.count < batchLimit
      let stamped = try await store.setExpiries(choice: account, changes, finished: finished)
      // another choice heard meanwhile has started its own pass
      if state.restamp == pass {
        if !stamped {
          // the server's choice is on its way here, and starts the pass again
          retentionConfirmed = false
        } else if let last, !finished {
          updateState { saved in saved.restamp?.after = last.id }
        } else {
          updateState { saved in
            saved.restamp = nil
            saved.account.stampedDays = pass.retentionDays
          }
        }
      }
    }
  }

  /// Stop listening and forget this account's progress on this device.
  public func stop() {
    stopped = true
    cancelWork()
    forgetProgress(preferences, uid: uid)
  }

  /// Stop listening and cancel every task, keeping this account's progress, as when the engine is
  /// discarded.
  func cancelWork() {
    for listener in stops {
      listener.stop()
    }
    stops = []
    flushJob?.cancel()
    flushJob = nil
    tasks.cancelAll()
  }

  /// Write queued changes now rather than after the usual wait, as when the app goes to the
  /// background or signs out.
  public func flushNow() {
    flushJob?.cancel()
    flushJob = nil
    // also what a failed flush put back, which otherwise waits for its retry
    if outbox.hasQueued {
      flush()
    }
  }

  /// Whether nothing made or found here still has to be sent, as far as this session knows; false
  /// until the first pass over the account has uploaded what it lacks.
  var nothingWaits: Bool {
    state.merged && (joinedBefore || settingsIn) && state.pending.isEmpty && state.bodies.isEmpty
      && !outbox.hasQueued && flushJob == nil && outstanding == 0 && dropping == 0
      && creating == nil && !writeFailed
  }

  /// Write queued changes now and wait, at most `milliseconds`, for everything made here to reach
  /// the server; returns whether it has. Sync carries on either way.
  func land(within milliseconds: Int64) async -> Bool {
    serverHasAll = false
    flushNow()
    retryCreates()
    retryBodies()
    try? await untilTimeout(milliseconds: milliseconds, clock: clock) {
      while !self.serverHasAll {
        while !self.nothingWaits {
          try await self.clock.sleep(milliseconds: landedCheckMs)
        }
        try await self.store.waitForPendingWrites()
        try Task.checkCancellation()
        self.serverHasAll = self.nothingWaits
      }
    }
    return serverHasAll && nothingWaits
  }

  /// Take local changes; writes go out shortly in batches.
  public func queue(_ change: LocalChange) {
    outbox.add(change)
    let added = addPending(change.added)
    if added || outbox.hasQueued {
      scheduleFlush()
    }
  }

  private func addPending(_ added: [Entry]) -> Bool {
    if !added.isEmpty {
      updateState { current in
        for entry in added where !current.pending.contains(entry.id) {
          current.pending.append(entry.id)
        }
      }
    }
    return !added.isEmpty
  }

  /// Try again to upload entries found here, as when back online.
  public func retryCreates() {
    if creating == nil && !state.pending.isEmpty && !stopped {
      creating = tasks.launch {
        do {
          try await self.createPending()
          self.createFailures = 0
        } catch is CancellationError {
        } catch {
          syncLogger.debug("upload waits for the next try: \(error)")
          self.retryCreatesLater()
        }
        self.creating = nil
        self.onStatus()
      }
    }
  }

  /// Try the upload again after a wait that doubles with each failure in a row, up to eight times
  /// the retry wait: the network can be back before Firestore has reconnected.
  private func retryCreatesLater() {
    createFailures += 1
    let failures = createFailures
    tasks.launch {
      do {
        try await self.retryLater()
        let factor = Int64((1 << Swift.min(failures - 1, maxBackoffShift)) - 1)
        try await self.clock.sleep(milliseconds: self.timing.retryMs * factor)
      } catch {
        return
      }
      // the slot taken by the failed try is free once it has finished
      await self.creating?.value
      self.retryCreates()
    }
  }

  /// Change the saved progress and save it, one change at a time.
  private func updateState(_ change: (inout SyncState) -> Void) {
    change(&state)
    // a stopped session's late work must not overwrite or revive its progress
    if !stopped {
      preferences.set(stateKey(uid), state.toText())
    }
  }

  private func fail(_ failure: any Error) {
    if !stopped {
      syncLogger.warning("sync failed: \(failure)")
      writeFailed = true
      onStatus()
    }
  }

  /// Handle a snapshot after the ones before it; a failure is reported and the rest still run.
  private func serially(_ task: @escaping SerialTask) {
    serialQueue.yield(task)
  }

  /// Keep a listener running: one that stops with an error is reported and started again after a
  /// wait.
  private func listen(
    _ name: String,
    _ subscribe:
      @escaping @MainActor @Sendable (
        _ onError: @escaping @MainActor @Sendable (any Error) -> Void
      ) -> Stop
  ) {
    if !stopped {
      let listener = subscribe { failure in
        // a listener's failure shows until it is heard again, not as a failed write
        if !self.stopped {
          syncLogger.warning("listener \(name) stopped: \(failure)")
          self.broken.insert(name)
          self.onStatus()
        }
        self.tasks.launch {
          if (try? await self.clock.sleep(milliseconds: self.timing.retryMs)) != nil {
            self.listen(name, subscribe)
          }
        }
      }
      stops.append(listener)
    }
  }

  /// Note that a listener is working again.
  private func heard(_ name: String) {
    if broken.remove(name) != nil {
      onStatus()
    }
  }

  private func scheduleFlush() {
    if flushJob == nil && !stopped {
      flushJob = tasks.launch {
        if (try? await self.clock.sleep(milliseconds: self.timing.flushDelayMs)) != nil {
          self.flushJob = nil
          self.flush()
          self.retryCreates()
        }
      }
      onStatus()
    }
  }

  private func listenSubscriptions() {
    listen("subscriptions") { onError in
      self.store.listenSubscriptions(
        reconciled: { self.subscriptionsReconciled },
        onListing: { listing in
          self.heard("subscriptions")
          self.serially { try await self.onSubscriptions(listing) }
        },
        onError: onError)
    }
  }

  private func onSubscriptions(_ listing: Listing<SubscriptionDocument>) async throws {
    subscriptionsReconciled = subscriptionsReconciled || listing.present != nil
    let local = host.local()
    let localFeeds = Dictionary(
      local.feeds.map { feed in (feed.id, feed) }, uniquingKeysWith: { _, last in last })
    let tombstones = tombstonesOf(local.tombstones, prefix: feedTombstone)
    let merged = mergeRecords(
      localFeeds, timeOf: \.updatedAt, tombstones: tombstones, remote: listing.remote,
      present: listing.present)
    var removed = unknownRemovals(Set(localFeeds.keys), tombstones, listing.remote)
    var pulledFeeds: [Feed] = []
    for (id, copy) in merged.pull {
      if copy.deleted {
        removed[id] = copy.updatedAt
      } else {
        pulledFeeds.append(feedFromDocument(id, copy, local: localFeeds[id]))
      }
    }
    try await applyRemote(RemoteChange(feeds: pulledFeeds, removedFeeds: removed))
    queue(
      LocalChange(
        feeds: merged.push.map(\.value),
        removedFeeds: Dictionary(
          merged.pushRemoved.map { removal in (removal.key, removal.removedAt) },
          uniquingKeysWith: { _, last in last })))
    if subscriptionsReconciled {
      subscriptionsReady.value = true
      if !feedsKnown {
        feedsKnown = true
        onStatus()
      }
    }
  }

  private func listenSettings() {
    listen("settings") { onError in
      self.store.listenSettings(
        reconciled: { self.settingsReconciled },
        onListing: { listing, account in
          self.heard("settings")
          self.serially {
            self.onAccount(account)
            try await self.onSettings(listing)
          }
        },
        onError: onError)
    }
  }

  private func onSettings(_ listing: Listing<SettingsDocument>) async throws {
    settingsReconciled = settingsReconciled || listing.present != nil
    let local = host.local()
    let merged = mergeRecords(
      local.settings, timeOf: \.updatedAt,
      tombstones: tombstonesOf(local.tombstones, prefix: settingsTombstone),
      remote: listing.remote, present: listing.present)
    var pulled: [String: SavedSettings] = [:]
    var removed: [String: Int64] = [:]
    for (key, copy) in merged.pull {
      if copy.deleted {
        removed[key] = copy.updatedAt
      } else {
        pulled[key] = settingsFromDocument(copy)
      }
    }
    try await applyRemote(RemoteChange(settings: pulled, removedSettings: removed))
    queue(
      LocalChange(
        settings: Dictionary(
          merged.push.map { push in (push.key, push.value) },
          uniquingKeysWith: { _, last in last }),
        removedSettings: Dictionary(
          merged.pushRemoved.map { removal in (removal.key, removal.removedAt) },
          uniquingKeysWith: { _, last in last })))
    if settingsReconciled && !settingsIn {
      settingsIn = true
      onStatus()
    }
  }

  private func listenEntries() {
    listen("entries") { onError in
      let pending = PendingListener()
      self.tasks.launch {
        do {
          let since = try await self.entriesStart()
          if !pending.cancelled {
            pending.listener = self.store.listenEntries(
              sinceMs: since,
              onChanges: { changes, fromServer in
                self.heard("entries")
                self.serially {
                  do {
                    try await self.onEntries(changes)
                    if !self.entriesIn && fromServer {
                      self.entriesIn = true
                      self.onStatus()
                    }
                  } catch {
                    self.cursorHeld = true
                    throw error
                  }
                }
              },
              onError: onError)
          }
        } catch is CancellationError {
        } catch {
          onError(error)
        }
      }
      return Stop {
        pending.cancelled = true
        pending.listener?.stop()
        pending.listener = nil
      }
    }
  }

  /// When the entry listener starts: the saved cursor less an overlap.
  ///
  /// With no cursor yet, the newest server write time in the account is read and saved first, so a
  /// device's wrong clock cannot hide changes.
  private func entriesStart() async throws -> Int64 {
    if state.cursor == 0 {
      try await retrying {
        let newest = try await store.newestEntrySyncedAt()
        updateState { current in current.cursor = newest }
      }
    }
    return listenFrom(state.cursor, overlap: timing.overlapMs)
  }

  private func onEntries(_ changes: [EntryChange]) async throws {
    let remote = changes.compactMap { change -> (id: String, document: EntryDocument)? in
      change.document.map { document in (change.id, document) }
    }
    let newest = changes.map(\.syncedAt).max() ?? 0
    if !remote.isEmpty {
      try await mergeRemote(remote)
    }
    if !cursorHeld {
      updateState { current in current.cursor = Swift.max(current.cursor, newest) }
    }
  }

  /// Store account entries that are newer here, and queue local ones that are newer there.
  private func mergeRemote(_ remote: [(id: String, document: EntryDocument)]) async throws {
    if !remote.isEmpty {
      let local = host.local()
      let merged = mergeEntries(
        Dictionary(
          local.entries.map { entry in (entry.id, entry) }, uniquingKeysWith: { _, last in last }),
        remote, droppedFeeds: droppedFeedIds(local.tombstones.keys))
      try await applyRemote(RemoteChange(entries: merged.pull))
      if !merged.push.isEmpty {
        queue(LocalChange(entries: merged.push))
      }
    }
  }

  private func applyRemote(_ change: RemoteChange) async throws {
    if change.hasChanges && !stopped {
      try await host.apply(change)
    }
  }

  /// Read every account entry, newest first, merging each page and uploading this device's
  /// entries in the span it settles.
  ///
  /// The first 90 days come straight away; older pages follow with a pause between them. Progress
  /// is saved, so a restart carries on where it stopped.
  private func mergeAll() async throws {
    let cutoff = recentCutoff(clock.now())
    let upper = state.page?.published
    merging = !state.merged
    onStatus()
    defer {
      merging = false
      loadingOlder = false
      onStatus()
    }
    try await mergePages(cutoff: cutoff, start: upper)
  }

  private func mergePages(cutoff: Int64, start: Int64?) async throws {
    var seen: Set<String> = []
    var upper = start
    if !state.merged {
      for await ready in subscriptionsReady.updates() where ready {
        break
      }
      try Task.checkCancellation()
    }
    while !(state.merged || stopped) {
      let page = try await readPage(after: state.page)
      for item in page {
        seen.insert(item.id)
      }
      try await mergeRemote(page)
      let range = settledRange(upper, page.map(\.document.published), pageSize: pageSize)
      try await retrying {
        try await create(unlisted(host.local().entries, seen: seen, range: range))
      }
      let last = page.last
      if stopped {
        // the page may not be stored or its entries uploaded; nothing is recorded
      } else if let last, range.low != nil {
        updateState { current in
          current.page = PageCursor(published: last.document.published, id: last.id)
        }
        upper = range.low
      } else {
        updateState { current in
          current.merged = true
          current.page = nil
        }
      }
      if !state.merged, let reached = upper, reached < cutoff {
        recentIn = true
        loadingOlder = true
        onStatus()
        try await clock.sleep(milliseconds: timing.olderPauseMs)
      }
    }
  }

  /// One page of account entries after a cursor, retrying until it is read or sync stops.
  private func readPage(after: PageCursor?) async throws -> [(id: String, document: EntryDocument)]
  {
    var page: [(id: String, document: EntryDocument)]?
    while page == nil && !stopped {
      do {
        page = try await store.readEntriesPage(after: after, limit: pageSize)
      } catch let cancelled as CancellationError {
        throw cancelled
      } catch {
        syncLogger.debug("page read failed, retrying: \(error)")
        try await retryLater()
      }
    }
    return page ?? []
  }

  /// Wait until the network is back, or the retry wait passes.
  private func retryLater() async throws {
    try await waitToRetry(online: online, milliseconds: timing.retryMs, clock: clock)
  }

  /// Run a task until it succeeds or sync stops, waiting between tries.
  private func retrying(_ task: () async throws -> Void) async throws {
    var done = false
    while !(done || stopped) {
      do {
        try await task()
        done = true
      } catch let cancelled as CancellationError {
        throw cancelled
      } catch {
        syncLogger.debug("retrying: \(error)")
        try await retryLater()
      }
    }
  }

  private func createPending() async throws {
    let ids = Set(state.pending)
    try await create(host.local().entries.filter { entry in ids.contains(entry.id) })
    updateState { current in current.pending.removeAll { id in ids.contains(id) } }
  }

  /// Upload entries the account may lack.
  ///
  /// Each is looked up first, by id, so an entry another device already added is merged instead
  /// of overwritten.
  private func create(_ found: [Entry]) async throws {
    let local = host.local()
    let wanted = subscribedEntries(
      found, feedIds: Set(local.feeds.map(\.id)), tombstones: local.tombstones
    )
    .filter(storableEntry)
    var missing: [Entry] = []
    var remote: [(id: String, document: EntryDocument)] = []
    for group in wanted.chunks(of: inLimit) {
      let lookup = try await store.entriesWithIds(group.map(\.id))
      remote.append(contentsOf: lookup.documents)
      missing.append(contentsOf: group.filter { entry in !lookup.known.contains(entry.id) })
    }
    try await mergeRemote(remote)
    for group in missing.chunks(of: batchLimit) {
      try await commit(
        group.map { entry in
          .entry(id: entry.id, document: entryDocument(entry, retention: retention), merge: false)
        })
      shareBodies(group)
    }
  }

  /// Upload entries' bodies the account does not have yet, each remembered until it is there.
  private func shareBodies(_ entries: [Entry]) {
    let known = Set(state.bodies)
    let added = entries.filter { entry in
      !entry.bodyHash.isEmpty && !sharedBodies.contains(entry.bodyHash) && !known.contains(entry.id)
    }
    if !added.isEmpty {
      updateState { current in current.bodies += added.map(\.id) }
      retryBodies()
    }
  }

  /// Try again to upload the bodies still to do, as when back online.
  public func retryBodies() {
    if !state.bodies.isEmpty && !stopped {
      let hashes = Dictionary(
        host.local().entries.map { entry in (entry.id, entry.bodyHash) },
        uniquingKeysWith: { _, last in last })
      let done = state.bodies.filter { id in
        let hash = hashes[id] ?? ""
        return hash.isEmpty || sharedBodies.contains(hash)
      }
      if !done.isEmpty {
        let ids = Set(done)
        updateState { current in current.bodies.removeAll { id in ids.contains(id) } }
      }
      for id in state.bodies {
        if let hash = hashes[id] {
          bodyEntries[hash, default: []].insert(id)
          uploadIfMissing(hash) { try await self.host.body(entryId: id) }
        }
      }
    }
  }

  /// Note that nothing is left to upload of the body `hash`.
  private func bodyDone(_ hash: String) {
    sharedBodies.insert(hash)
    if let ids = bodyEntries.removeValue(forKey: hash) {
      state.bodies.removeAll { id in ids.contains(id) }
      // one saved as still to do is only looked up again
      if state.bodies.count.isMultiple(of: bodySaveEvery) {
        updateState { _ in }
      }
    }
  }

  /// Upload a body this device holds if the account no longer has it, as after it expired there.
  public func restoreBody(hash: String, text: String) {
    uploadIfMissing(hash) { text }
  }

  /// Note a body just downloaded, so it is not looked up again this session.
  public func bodyPresent(_ hash: String) {
    checkedBodies.insert(hash)
    bodyDone(hash)
  }

  /// Look a body up by hash and upload this device's text when the account lacks it; one at a
  /// time, once a session per hash.
  private func uploadIfMissing(
    _ hash: String, body: @escaping @MainActor () async throws -> String
  ) {
    if !hash.isEmpty && checkedBodies.insert(hash).inserted {
      let previous = lastBodyUpload
      lastBodyUpload = tasks.launch {
        await previous?.value
        do {
          if try await !self.store.bodyExists(hash: hash) {
            let text = try await body()
            if shareable(text) && matches(hash: hash, body: text) {
              try await self.store.createBody(
                hash: hash, text: text,
                expireAt: bodyExpiry(self.retention, now: self.clock.now()))
            }
          }
          self.bodyDone(hash)
        } catch is CancellationError {
        } catch let refused as RefusedWriteError {
          syncLogger.warning("body refused, dropped: \(refused.cause)")
          self.bodyDone(hash)
        } catch {
          self.checkedBodies.remove(hash)
          syncLogger.debug("body upload failed: \(error)")
        }
      }
    }
  }

  /// Write everything queued, in batches; never waits for the server.
  ///
  /// A failed write puts its changes back, to be tried again later; a feed's account entries are
  /// removed only once its unsubscribe is written.
  private func flush() {
    if !stopped {
      // an entry still waiting to be uploaded keeps its mark change for a later flush
      let taken = outbox.take(held: Set(state.pending))
      var writes: [DocumentWrite] = []
      for feed in taken.feeds.values where storableFeed(feed) {
        writes.append(.subscription(id: feed.id, document: subscriptionDocument(feed)))
      }
      for (id, removedAt) in taken.removedFeeds {
        writes.append(.subscription(id: id, document: subscriptionTombstone(removedAt)))
      }
      for (key, saved) in taken.settings where storableKey(key) {
        writes.append(.settings(settingsDocument(key, saved, updatedAt: saved.updatedAt)))
      }
      for (key, removedAt) in taken.removedSettings where storableKey(key) {
        writes.append(.settings(settingsDocument(key, nil, updatedAt: removedAt)))
      }
      for entry in taken.entries.values where storableEntry(entry) {
        writes.append(
          .entry(id: entry.id, document: entryDocument(entry, retention: retention), merge: true))
      }
      // Handed to the store before this returns, and outlives the session, so a sign-out that
      // waits for the store's pending writes still sends what was queued.
      Task.immediate { @MainActor in
        do {
          try await self.commit(writes)
          for feedId in taken.removedFeeds.keys {
            self.dropRemoteEntries(feedId)
          }
        } catch is CancellationError {
        } catch {
          self.outbox.restore(taken)
          self.fail(error)
          self.retryFlush()
        }
      }
      onStatus()
    }
  }

  /// Write what a failed flush put back once the network is back or after a wait.
  private func retryFlush() {
    if !stopped && !flushRetrying {
      flushRetrying = true
      tasks.launch {
        let waited = (try? await self.retryLater()) != nil
        self.flushRetrying = false
        if waited && self.outbox.hasQueued {
          self.scheduleFlush()
        }
      }
    }
  }

  /// Commit writes in batches of at most `batchLimit`, each stamped with the server time.
  ///
  /// When the rules or the data refuse a batch, which no retry fixes, each write is tried on its
  /// own and the refused ones are dropped, so the valid changes still land.
  private func commit(_ writes: [DocumentWrite]) async throws {
    for group in writes.chunks(of: batchLimit) {
      outstanding += 1
      onStatus()
      defer {
        outstanding -= 1
        onStatus()
      }
      do {
        try await store.commit(group)
      } catch let refused as RefusedWriteError {
        try await commitEach(group, refusal: refused)
      }
      writeFailed = false
    }
  }

  /// Commit refused writes one at a time, dropping each the rules or the data refuse.
  private func commitEach(_ group: [DocumentWrite], refusal: RefusedWriteError) async throws {
    if group.count == 1 {
      syncLogger.warning("write refused, dropped: \(refusal.cause)")
    } else {
      for write in group {
        do {
          try await store.commit([write])
        } catch let refused as RefusedWriteError {
          syncLogger.warning("write refused, dropped: \(refused.cause)")
        }
      }
    }
  }

  /// Delete the account's entries of an unsubscribed feed.
  private func dropRemoteEntries(_ feedId: String) {
    dropping += 1
    tasks.launch {
      defer { self.dropping -= 1 }
      try? await self.retrying {
        // subscribed again meanwhile: its entries are wanted after all
        if self.host.local().tombstones[feedTombstone + feedId] != nil {
          try await self.store.deleteEntriesOfFeed(feedId)
        }
      }
    }
  }
}
