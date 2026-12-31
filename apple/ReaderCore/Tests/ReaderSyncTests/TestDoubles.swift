import ReaderCore
import Synchronization

@testable import ReaderSync

/// A clock whose time moves only when a test says, firing waits in order, so tests never sleep.
@MainActor
final class VirtualClock: SyncClock {
  private struct Sleeper: Sendable {
    let id: Int
    let deadline: Int64
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct Timers: Sendable {
    var now: Int64
    var nextId = 0
    var sleepers: [Sleeper] = []
  }

  // Locked rather than isolated, so a cancelled wait can end at once from any thread.
  nonisolated private let timers: Mutex<Timers>

  /// A clock starting at `now`.
  init(now: Int64) {
    timers = Mutex(Timers(now: now))
  }

  func now() -> Int64 {
    timers.withLock { timers in timers.now }
  }

  func sleep(milliseconds: Int64) async throws {
    if milliseconds <= 0 {
      try Task.checkCancellation()
    } else {
      let sleeperId = timers.withLock { timers in
        timers.nextId += 1
        return timers.nextId
      }
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          let cancelled = timers.withLock { timers in
            if Task.isCancelled {
              return true
            } else {
              timers.sleepers.append(
                Sleeper(
                  id: sleeperId, deadline: timers.now + milliseconds, continuation: continuation))
              return false
            }
          }
          if cancelled {
            continuation.resume(throwing: CancellationError())
          }
        }
      } onCancel: {
        let sleeper = timers.withLock { timers in
          let index = timers.sleepers.firstIndex { sleeper in sleeper.id == sleeperId }
          return index.map { found in timers.sleepers.remove(at: found) }
        }
        sleeper?.continuation.resume(throwing: CancellationError())
      }
    }
  }

  /// Let every task that can go on run until it waits again.
  func runCurrent() async {
    for _ in 0..<400 {
      await Task.yield()
    }
  }

  /// Run what is ready, then move time forward by `milliseconds`, firing each wait as its time
  /// comes and running what it wakes.
  func advance(by milliseconds: Int64) async {
    let target = now() + milliseconds
    await runCurrent()
    while let due = nextDue(by: target) {
      for sleeper in due {
        sleeper.continuation.resume()
      }
      await runCurrent()
    }
    timers.withLock { timers in timers.now = target }
    await runCurrent()
  }

  /// The earliest waits ending by `target`, taken out, with the time moved to theirs.
  private func nextDue(by target: Int64) -> [Sleeper]? {
    timers.withLock { timers in
      if let earliest = timers.sleepers.map(\.deadline).min(), earliest <= target {
        timers.now = earliest
        let due = timers.sleepers.filter { sleeper in sleeper.deadline <= earliest }
        timers.sleepers.removeAll { sleeper in sleeper.deadline <= earliest }
        return due
      } else {
        return nil
      }
    }
  }
}

private struct TestFailure: Error {
  let message: String
}

/// An account in memory that behaves like Firestore for sync's purposes.
@MainActor
final class FakeAccount: AccountStore {
  var subscriptions: [String: SubscriptionDocument] = [:]
  var settings: [String: SettingsDocument] = [:]
  var entries: [String: (document: EntryDocument, syncedAt: Int64)] = [:]
  var bodies: [String: String] = [:]
  var bodyExpiries: [String: Int64?] = [:]
  var account: AccountDocument?
  // Writes that changed only an entry's expiry.
  var expiryWrites = 0
  var commits = 0
  // How many of the next commits fail, as when offline or rejected.
  var failingCommits = 0
  // Whether a new entry listener first hears only the device's cache, until `answerFromServer`.
  var cacheFirst = false
  // Entry ids whose writes the rules refuse.
  var refusedEntries: Set<String> = []
  // Bodies looked up on the server.
  var bodyLookups = 0
  // How many of the next of those fail.
  var failingBodyLookups = 0
  // Whether emptying the account fails, as when offline.
  var deleteDataFails = false
  // Told when the account is emptied, to see it in order with the sign-in's steps.
  var onEmpty: () -> Void = {}
  // How many of the next pages of a retention pass fail to read.
  var failingExpiryPages = 0
  // Whether the server cannot be reached: writes wait for it and reads of the feeds fail.
  var offline = false {
    didSet {
      if !offline {
        let waiting = unsent
        unsent = []
        for write in waiting {
          write.resume()
        }
      }
    }
  }
  private var unsent: [CheckedContinuation<Void, Never>] = []
  private var serverTime: Int64 = 1_000
  private var nextListener = 0
  private var subscriptionListeners:
    [(id: Int, listener: @MainActor @Sendable (Listing<SubscriptionDocument>) -> Void)] = []
  private var settingsListeners:
    [(id: Int, listener: @MainActor @Sendable (Listing<SettingsDocument>, AccountCopy?) -> Void)] =
      []
  private var settingsErrors: [@MainActor @Sendable (any Error) -> Void] = []
  private var entryListeners:
    [(id: Int, listener: @MainActor @Sendable ([EntryChange], Bool) -> Void)] =
      []

  private func listenerId() -> Int {
    nextListener += 1
    return nextListener
  }

  func listenSubscriptions(
    reconciled: @escaping @MainActor @Sendable () -> Bool,
    onListing: @escaping @MainActor @Sendable (Listing<SubscriptionDocument>) -> Void,
    onError: @escaping @MainActor @Sendable (any Error) -> Void
  ) -> Stop {
    let id = listenerId()
    subscriptionListeners.append((id, onListing))
    onListing(
      Listing(
        remote: subscriptions.map { key, document in (key, document) },
        present: Set(subscriptions.keys)))
    return Stop { [weak self] in
      self?.subscriptionListeners.removeAll { listener in listener.id == id }
    }
  }

  func listenSettings(
    reconciled: @escaping @MainActor @Sendable () -> Bool,
    onListing: @escaping @MainActor @Sendable (Listing<SettingsDocument>, AccountCopy?) -> Void,
    onError: @escaping @MainActor @Sendable (any Error) -> Void
  ) -> Stop {
    let id = listenerId()
    settingsListeners.append((id, onListing))
    settingsErrors.append(onError)
    onListing(
      Listing(
        remote: settings.map { key, document in (key, document) }, present: Set(settings.keys)),
      AccountCopy(document: account))
    return Stop { [weak self] in
      self?.settingsListeners.removeAll { listener in listener.id == id }
    }
  }

  func followedFeeds() async throws -> Set<String> {
    if offline {
      throw TestFailure(message: "offline")
    } else {
      return Set(subscriptions.filter { item in !item.value.deleted }.keys)
    }
  }

  func newestEntrySyncedAt() async throws -> Int64 {
    entries.values.map(\.syncedAt).max() ?? 0
  }

  func listenEntries(
    sinceMs: Int64,
    onChanges: @escaping @MainActor @Sendable ([EntryChange], Bool) -> Void,
    onError: @escaping @MainActor @Sendable (any Error) -> Void
  ) -> Stop {
    let id = listenerId()
    entryListeners.append((id, onChanges))
    let changes = entries.filter { item in item.value.syncedAt > sinceMs }.map { id, value in
      EntryChange(id: id, document: value.document, syncedAt: value.syncedAt)
    }
    onChanges(changes, !cacheFirst)
    return Stop { [weak self] in
      self?.entryListeners.removeAll { listener in listener.id == id }
    }
  }

  /// The server answers the entry listeners, with what changed since they began.
  func answerFromServer(_ changes: [EntryChange] = []) {
    cacheFirst = false
    for (_, listener) in entryListeners {
      listener(changes, true)
    }
  }

  func readEntriesPage(after: PageCursor?, limit: Int) async throws -> [(
    id: String, document: EntryDocument
  )] {
    let ordered = entries.map { id, value in (id: id, document: value.document) }
      .sorted { first, second in
        first.document.published != second.document.published
          ? first.document.published > second.document.published : first.id > second.id
      }
    let start =
      after.map { cursor in
        ordered.firstIndex { item in
          item.document.published < cursor.published
            || (item.document.published == cursor.published && item.id < cursor.id)
        } ?? ordered.count
      } ?? 0
    return Array(ordered.dropFirst(start).prefix(limit))
  }

  // Turns of the main actor a page read takes, as over a network.
  var expiryPageTurns = 0

  func readExpiryPage(after: String, limit: Int) async throws -> [ExpiryRow] {
    for _ in 0..<expiryPageTurns {
      await Task.yield()
    }
    if failingExpiryPages > 0 {
      failingExpiryPages -= 1
      throw TestFailure(message: "page read failed")
    } else {
      return entries.keys.sorted().filter { id in id > after }.prefix(limit).map { id in
        let document = entries[id]!.document
        return ExpiryRow(id: id, document: document, expireAt: document.expireAt)
      }
    }
  }

  // Runs between a page of a retention pass being read and written.
  var onExpiryPage: () -> Void = {}

  func setExpiries(
    choice: AccountDocument, _ changes: [(id: String, change: ExpiryChange)], finished: Bool
  ) async throws -> Bool {
    onExpiryPage()
    let same =
      account?.retentionDays == choice.retentionDays && account?.updatedAt == choice.updatedAt
    if same {
      stamp(changes)
      if finished {
        account?.stampedDays = choice.retentionDays
      }
    }
    return same
  }

  private func stamp(_ changes: [(id: String, change: ExpiryChange)]) {
    for (id, change) in changes {
      let stored = entries[id]!
      var document = stored.document
      switch change {
      case .at(let time):
        document.expireAt = time
      case .clear:
        document.expireAt = nil
      }
      entries[id] = (document, stored.syncedAt)
      expiryWrites += 1
    }
  }

  /// Another device chooses a retention.
  func chooseElsewhere(_ document: AccountDocument) {
    account = document
    tellSettings()
  }

  /// The settings listeners hear the account's settings as they are, or this device's saved copy of
  /// them.
  func tellSettings(fromServer: Bool = true) {
    for (_, listener) in settingsListeners {
      listener(
        Listing(remote: [], present: nil), AccountCopy(document: account, fromServer: fromServer))
    }
  }

  func entriesWithIds(_ ids: [String]) async throws -> IdLookup {
    let found = ids.filter { id in entries[id] != nil }
    return IdLookup(
      known: Set(found), documents: found.map { id in (id, entries[id]!.document) })
  }

  func commit(_ writes: [DocumentWrite]) async throws {
    if offline {
      await withCheckedContinuation { continuation in unsent.append(continuation) }
    }
    if failingCommits > 0 {
      failingCommits -= 1
      throw TestFailure(message: "write failed")
    }
    let refused = writes.contains { write in
      if case .entry(let id, _, _) = write {
        refusedEntries.contains(id)
      } else {
        false
      }
    }
    if refused {
      throw RefusedWriteError(cause: TestFailure(message: "permission denied"))
    }
    commits += 1
    var changedSubscriptions: [(key: String, document: SubscriptionDocument)] = []
    var changedSettings: [(key: String, document: SettingsDocument)] = []
    var changedEntries: [EntryChange] = []
    var accountChanged = false
    for write in writes {
      serverTime += 1
      switch write {
      case .subscription(let id, let document):
        subscriptions[id] = document
        changedSubscriptions.append((id, document))
      case .settings(let document):
        settings[document.key] = document
        changedSettings.append((document.key, document))
      case .entry(let id, let document, let merge):
        var stored = document
        if merge, let before = entries[id]?.document, document.bodyHash.isEmpty {
          stored.bodyHash = before.bodyHash
        }
        entries[id] = (stored, serverTime)
        changedEntries.append(EntryChange(id: id, document: stored, syncedAt: serverTime))
      case .account(let document):
        account = document
        accountChanged = true
      }
    }
    // own writes come back, as Firestore listeners deliver them
    if !changedSubscriptions.isEmpty {
      for (_, listener) in subscriptionListeners {
        listener(Listing(remote: changedSubscriptions, present: nil))
      }
    }
    if !changedSettings.isEmpty || accountChanged {
      for (_, listener) in settingsListeners {
        listener(Listing(remote: changedSettings, present: nil), AccountCopy(document: account))
      }
    }
    if !changedEntries.isEmpty {
      for (_, listener) in entryListeners {
        listener(changedEntries, true)
      }
    }
  }

  /// Another device changes an entry.
  func writeElsewhere(_ id: String, _ document: EntryDocument) {
    serverTime += 1
    entries[id] = (document, serverTime)
    for (_, listener) in entryListeners {
      listener([EntryChange(id: id, document: document, syncedAt: serverTime)], true)
    }
  }

  func deleteEntriesOfFeed(_ feedId: String) async throws {
    entries = entries.filter { item in item.value.document.feedId != feedId }
  }

  func bodyExists(hash: String) async throws -> Bool {
    bodyLookups += 1
    if failingBodyLookups > 0 {
      failingBodyLookups -= 1
      throw TestFailure(message: "body lookup failed")
    }
    return bodies[hash] != nil
  }

  func createBody(hash: String, text: String, expireAt: Int64?) async throws {
    bodies[hash] = text
    bodyExpiries[hash] = expireAt
  }

  func readBody(hash: String) async throws -> String {
    bodies[hash] ?? ""
  }

  /// The settings listener stops with an error, as Firestore listeners do, and is never called
  /// again.
  func breakSettingsListener() {
    let failing = settingsErrors
    settingsListeners = []
    settingsErrors = []
    for onError in failing {
      onError(TestFailure(message: "listener failed"))
    }
  }

  /// Listeners now running: subscriptions, settings and entries.
  var listenerCount: Int {
    subscriptionListeners.count + settingsListeners.count + entryListeners.count
  }

  func waitForPendingWrites() async throws {
    if !unsent.isEmpty {
      await withCheckedContinuation { continuation in unsent.append(continuation) }
    }
  }

  func deleteAccountData() async throws {
    if deleteDataFails {
      throw TestFailure(message: "could not empty the account")
    } else {
      onEmpty()
      subscriptions = [:]
      settings = [:]
      entries = [:]
    }
  }
}

@MainActor
final class FakeAuth: AccountAuth {
  let state: WatchedValue<AuthState>
  var deleted = false
  var nextUid = "alice"
  var chooserClosed = false
  var deleteFails = false
  var revokeFails = false
  var signOutFails = false
  // whether deleting wants a more recent sign-in the first time, and closing that one
  var tooOld = false
  var secondChooserClosed = false
  // what the sign-in gives, and how signing in and connecting end when not as asked
  var nextEmail: String?
  var signInEnds = SignInResult.signedIn
  var connectEnds = ConnectResult.connected
  var connectFails = false
  // sign-ins connected on another device, seen on the next refresh
  var connectedElsewhere: Set<AccountProvider> = []
  var steps: [String] = []

  init(signedIn: String? = nil) {
    state = WatchedValue(
      AuthState(
        known: true, uid: signedIn, email: signedIn.map { uid in "\(uid)@example.com" } ?? ""))
  }

  func signIn(with provider: AccountProvider) async throws -> SignInResult {
    if signInEnds == .signedIn {
      state.value = AuthState(
        known: true, uid: nextUid, email: nextEmail ?? "\(nextUid)@example.com",
        photoUrl: provider == .google
          ? "https://lh3.googleusercontent.com/a/\(nextUid)=s96-c" : "",
        providers: [provider])
    }
    return signInEnds
  }

  func connect(_ provider: AccountProvider) async throws -> ConnectResult {
    if connectFails {
      throw TestFailure(message: "could not connect")
    } else if connectEnds == .connected {
      state.value.providers.insert(provider)
    }
    return connectEnds
  }

  func refresh() async throws {
    state.value.providers.formUnion(connectedElsewhere)
  }

  func signOut() async throws {
    if signOutFails {
      throw TestFailure(message: "could not sign out")
    }
    state.value = AuthState(known: true)
  }

  /// The sign-in ends by itself, as when it expired or the account was deleted elsewhere.
  func expire() {
    state.value = AuthState(known: true)
  }

  func confirm(with provider: AccountProvider) async throws -> Bool {
    steps.append("confirm \(provider.rawValue)")
    return !chooserClosed
  }

  func revokeApple() async throws {
    steps.append("revoke")
    if revokeFails {
      throw TestFailure(message: "could not revoke")
    }
  }

  func deleteUser() async throws -> Bool {
    steps.append("delete")
    if deleteFails {
      throw TestFailure(message: "could not delete the sign-in")
    } else if tooOld {
      tooOld = false
      chooserClosed = secondChooserClosed
    } else {
      deleted = true
    }
    return deleted
  }
}

@MainActor
final class MemorySyncPreferences: SyncPreferences {
  var values: [String: String] = [:]

  func get(_ key: String) -> String? {
    values[key]
  }

  func set(_ key: String, _ value: String?) {
    values[key] = value
  }
}

@MainActor
final class FakeBackend: SyncBackend {
  let accounts: [String: FakeAccount]
  let online = WatchedValue(true)
  // Times the documents kept on this device were removed.
  var cacheClears = 0
  // How many of the next of those fail, and whether they never end.
  var failingCacheClears = 0
  var cacheClearHangs = false

  init(_ accounts: [String: FakeAccount]) {
    self.accounts = accounts
  }

  func store(for uid: String) -> any AccountStore {
    accounts[uid]!
  }

  func clearCache() async throws {
    cacheClears += 1
    if cacheClearHangs {
      try await Task.sleep(for: .seconds(3_600))
    }
    if failingCacheClears > 0 {
      failingCacheClears -= 1
      throw TestFailure(message: "clearing the cache failed")
    }
  }
}

/// The reader's side of sync, in memory: a stand-in for `ReaderModel`, which lives in ReaderState,
/// doing what it does with sync when feeds are added or checked, marks change, feeds are removed,
/// settings change and articles open.
@MainActor
final class TestReader: SyncHost {
  var feeds: [Feed] = []
  var entries: [Entry] = []
  var bodies: [String: String] = [:]
  var settings: [String: SavedSettings] = [:]
  var tombstones: [String: Int64] = [:]
  // How many of the next clears fail.
  var failingClears = 0
  // This device's clock, which only tests move.
  var now: Int64 = 1_800_000_000_000
  // Changes made before sync is set, handed to it then; nil once set.
  private var earlyChanges: [LocalChange]? = []

  /// Where changes made here are sent; changes made before it is set are handed to it when it is.
  var sync: (any SyncSink)? {
    didSet {
      let waiting = earlyChanges ?? []
      earlyChanges = nil
      for change in waiting {
        sync?.queue(change)
      }
    }
  }

  /// A reader holding nothing.
  init() {}

  /// A reader holding what `other` holds, as after the app starts again.
  init(loading other: TestReader) {
    feeds = other.feeds
    entries = other.entries
    bodies = other.bodies
    settings = other.settings
    tombstones = other.tombstones
    now = other.now
  }

  private func send(_ change: LocalChange) {
    if let sync {
      sync.queue(change)
    } else {
      earlyChanges?.append(change)
    }
  }

  /// Subscribe to a feed at `address` whose items are `items`, as adding a feed does.
  func addFeed(_ address: String, items: [String]) {
    let feed = Feed(
      id: feedId(address), url: address, title: address, siteUrl: "https://site.example/",
      icon: "", renamed: false, folder: "", error: "", updatedAt: now)
    feeds.append(feed)
    tombstones[feedTombstone + feed.id] = nil
    send(LocalChange(feeds: [feed]))
    save(feed.id, items: items)
  }

  /// Check a feed that now has `title` and `items`; its own new name is kept here only.
  func refresh(_ address: String, title: String, items: [String]) {
    let id = feedId(address)
    feeds = feeds.map { feed in feed.id == id ? changed(feed) { feed in feed.title = title } : feed
    }
    save(id, items: items)
  }

  private func save(_ feedId: String, items: [String]) {
    var added: [Entry] = []
    for (position, item) in items.enumerated() {
      let id = entryId(feedId, guid: item)
      if !entries.contains(where: { entry in entry.id == id }) {
        let html = "<p>About \(item)</p>"
        let entry = Entry(
          id: id, feedId: feedId, guid: item, title: item, url: "https://site.example/\(item)",
          published: 1_791_278_040_000, dated: true, author: "", imageUrl: "",
          excerpt: "About \(item)", summary: "About \(item)", categories: [], read: false,
          starred: false, addedAt: now, position: position, bodyHash: bodyHash(html), updatedAt: 0)
        entries.append(entry)
        bodies[id] = html
        added.append(entry)
      }
    }
    if !added.isEmpty {
      send(LocalChange(added: added))
    }
  }

  /// Flip the starred mark on one entry.
  func toggleStar(_ id: String) {
    if let index = entries.firstIndex(where: { entry in entry.id == id }) {
      entries[index].starred.toggle()
      entries[index].updatedAt = now
      send(LocalChange(entries: [entries[index]]))
    }
  }

  /// Change one view's settings.
  func changeSettings(_ key: String, _ change: (inout ViewSettings) -> Void) {
    var next = settings[key]?.settings ?? defaultSettings
    change(&next)
    settings[key] = SavedSettings(next, updatedAt: now)
    tombstones[settingsTombstone + key] = nil
    send(LocalChange(settings: [key: SavedSettings(next, updatedAt: now)]))
  }

  /// Remove a feed and everything stored for it.
  func removeFeed(_ id: String) {
    let hadSettings = settings["feed:\(id)"] != nil
    dropFeed(id, removedAt: now)
    var removedSettings: [String: Int64] = [:]
    if hadSettings {
      tombstones[settingsTombstone + "feed:\(id)"] = now
      removedSettings["feed:\(id)"] = now
    }
    send(LocalChange(removedFeeds: [id: now], removedSettings: removedSettings))
  }

  private func dropFeed(_ id: String, removedAt: Int64) {
    settings["feed:\(id)"] = nil
    feeds.removeAll { feed in feed.id == id }
    for entry in entries where entry.feedId == id {
      bodies[entry.id] = nil
    }
    entries.removeAll { entry in entry.feedId == id }
    tombstones[feedTombstone + id] = removedAt
  }

  /// Open an article: its body, downloaded from the account when this device has none, and
  /// uploaded again when the account's copy may have expired.
  func open(_ id: String) async -> String {
    if let entry = entries.first(where: { entry in entry.id == id }) {
      var html = bodies[id] ?? ""
      if html.isEmpty && !entry.bodyHash.isEmpty {
        html = await sync?.fetchBody(hash: entry.bodyHash) ?? ""
        bodies[id] = html
      }
      if !html.isEmpty && !entry.bodyHash.isEmpty
        && bodyMayBeGone(addedAt: entry.addedAt, now: now)
      {
        sync?.restoreBody(hash: entry.bodyHash, text: html)
      }
      return html
    } else {
      return ""
    }
  }

  func local() -> LocalData {
    LocalData(feeds: feeds, entries: entries, settings: settings, tombstones: tombstones)
  }

  func apply(_ change: RemoteChange) async throws {
    for (id, removedAt) in change.removedFeeds {
      dropFeed(id, removedAt: removedAt)
    }
    for feed in change.feeds {
      if let index = feeds.firstIndex(where: { known in known.id == feed.id }) {
        feeds[index] = feed
      } else {
        feeds.append(feed)
      }
      tombstones[feedTombstone + feed.id] = nil
    }
    for entry in change.entries {
      if let index = entries.firstIndex(where: { known in known.id == entry.id }) {
        entries[index] = entry
      } else {
        entries.append(entry)
      }
    }
    for (key, saved) in change.settings {
      settings[key] = saved
      tombstones[settingsTombstone + key] = nil
    }
    for (key, removedAt) in change.removedSettings {
      settings[key] = nil
      tombstones[settingsTombstone + key] = removedAt
    }
  }

  func body(entryId: String) async throws -> String {
    bodies[entryId] ?? ""
  }

  func forgetRemovals() async {
    tombstones = [:]
  }

  func renewFeeds(_ ids: Set<String>) async {
    for index in feeds.indices where ids.contains(feeds[index].id) {
      feeds[index].updatedAt = now
    }
  }

  func clear() async throws {
    if failingClears > 0 {
      failingClears -= 1
      throw TestFailure(message: "could not clear")
    }
    feeds = []
    entries = []
    bodies = [:]
    settings = [:]
    tombstones = [:]
  }
}
