import ReaderCore
import Testing

@testable import ReaderState
@testable import ReaderSync

private let address = "https://a.example/feed"

/// The real reader with sync, as Android's `SyncEngineTest` drives it; the sync rules themselves
/// are tested in ReaderSyncTests against a stand-in reader.
@MainActor
@Suite(.serialized)
struct SyncIntegrationTests {
  private let store = MemoryStore()
  private let fetcher = FakeFetcher()
  private let alice = FakeAccount()
  private let bob = FakeAccount()
  private let auth = FakeAuth()
  private let syncPreferences = MemorySyncPreferences()
  private let clock = VirtualClock(now: 1_800_000_000_000)
  private let time = TestTime(1_800_000_000_000)
  private let timing = SyncTiming(flushDelayMs: 100, retryMs: 1000, olderPauseMs: 10, overlapMs: 0)

  private func reader(_ store: MemoryStore? = nil) -> ReaderModel {
    let time = self.time
    return ReaderModel(
      store: store ?? self.store, preferences: MemoryPreferences(), fetcher: fetcher,
      clock: { time.now }, waits: clock, minRefreshMillis: 0)
  }

  private func engine(
    _ model: ReaderModel, auth: FakeAuth? = nil, accounts: [String: FakeAccount]? = nil,
    preferences: MemorySyncPreferences? = nil
  ) -> SyncEngine {
    let started = SyncEngine(
      auth: auth ?? self.auth, backend: FakeBackend(accounts ?? ["alice": alice, "bob": bob]),
      host: model.syncHost, preferences: preferences ?? syncPreferences, clock: clock,
      timing: timing)
    model.sync = started
    return started
  }

  private func settle() async {
    await runCurrent()
    await clock.advance(by: 5_000)
    await runCurrent()
  }

  private func add(_ model: ReaderModel, _ items: String...) async throws {
    fetcher.answers[address] = FetchOutcome(status: 200, text: rss(address, items: items))
    try await model.addFeed(address)
  }

  @Test("the first sign-in uploads this device's feeds, entries, settings and bodies")
  func firstSignInUploads() async throws {
    let model = reader()
    let engine = engine(model)
    try await add(model, "one", "two")
    model.changeSettings { settings in changed(settings) { settings in settings.hideWords = ["x"] }
    }
    await model.awaitWrites()
    engine.signIn(with: .google)
    await settle()
    let id = feedId(address)
    #expect(alice.subscriptions[id]?.url == address)
    #expect(alice.entries.count == 2)
    #expect(alice.settings["feed:\(id)"]?.hideWords == ["x"])
    #expect(alice.bodies.count == 2)
    #expect(engine.ui.value.report.status == .synced)
  }

  @Test("a mark made on another device arrives and is not sent back")
  func remoteMarkArrives() async throws {
    let model = reader()
    let engine = engine(model)
    try await add(model, "one")
    engine.signIn(with: .google)
    await settle()
    let (id, stored) = try #require(alice.entries.first)
    let commits = alice.commits
    alice.writeElsewhere(
      id,
      changed(stored.document) { document in
        document.read = true
        document.starred = true
        document.updatedAt += 1_000_000
      })
    await settle()
    let entry = try #require(model.state.entries.first)
    #expect(entry.read)
    #expect(entry.starred)
    #expect(alice.commits == commits)
  }

  @Test("marks and unsubscribes made here go to the account")
  func localChangesSent() async throws {
    let model = reader()
    let engine = engine(model)
    try await add(model, "one")
    engine.signIn(with: .google)
    await settle()
    model.toggleStarFor(try #require(model.state.entries.first).id)
    await settle()
    #expect(alice.entries.values.first?.document.starred == true)
    model.removeFeed(feedId(address))
    await settle()
    #expect(alice.subscriptions.values.first?.deleted == true)
    #expect(alice.entries.isEmpty)
  }

  @Test("a new device takes the account's feeds and entries")
  func newDeviceTakesAccount() async throws {
    let first = reader()
    let firstEngine = engine(first)
    try await add(first, "one")
    firstEngine.signIn(with: .google)
    await settle()
    firstEngine.signOut()
    await settle()
    let second = reader(MemoryStore())
    try await second.load()
    engine(second, accounts: ["alice": alice], preferences: MemorySyncPreferences()).signIn(
      with: .google)
    await settle()
    #expect(second.state.feeds.map(\.url) == [address])
    #expect(second.state.entries.count == 1)
    second.open(try #require(second.state.entries.first).id)
    await settle()
    #expect(second.state.body.contains("About one"))
  }

  @Test("feeds the account lacks wait for a choice, and removing takes only the account's data")
  func replacingTakesAccount() async throws {
    let model = reader()
    let engine = engine(model)
    try await add(model, "one")
    alice.subscriptions["other"] = SubscriptionDocument(
      url: "https://b.example/feed", title: "Other", folder: "", renamed: false, icon: "",
      siteUrl: "", updatedAt: 1, deleted: false)
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.report.status == .waiting)
    #expect(alice.commits == 0)
    engine.replaceLocal()
    await settle()
    #expect(model.state.feeds.map(\.id) == ["other"])
    #expect(alice.subscriptions.count == 1)
    #expect(model.state.selection == .all)
    #expect(engine.ui.value.report.status == .synced)
  }

  @Test("the reader forgets removals and renews feeds, stored too")
  func removalsForgottenFeedsRenewed() async throws {
    let model = reader()
    try await add(model, "one")
    let feed = try #require(model.state.feeds.first)
    try await model.syncHost.apply(RemoteChange(removedFeeds: ["gone": 5]))
    #expect(!store.tombstones.isEmpty)
    time.now += 1_000
    await model.syncHost.forgetRemovals()
    await model.syncHost.renewFeeds([feed.id])
    #expect(model.state.tombstones.isEmpty)
    #expect(store.tombstones.isEmpty)
    #expect(model.state.feeds.first?.updatedAt == time.now)
    #expect(store.feeds[feed.id]?.updatedAt == time.now)
  }

  @Test("signing out clears the reader and what it stored")
  func signOutClears() async throws {
    let model = reader()
    let engine = engine(model)
    try await add(model, "one")
    engine.signIn(with: .google)
    await settle()
    engine.signOut()
    await settle()
    #expect(model.state.feeds.isEmpty)
    #expect(model.state.entries.isEmpty)
    #expect(store.feeds.isEmpty)
    #expect(store.entries.isEmpty)
    #expect(store.bodies.isEmpty)
    #expect(try await model.nextRefresh() == nil)
    #expect(alice.entries.count == 1)
  }

  @Test("a change made before sync has started still reaches the account")
  func earlyChangeReachesAccount() async throws {
    let model = reader()
    let engine = engine(model)
    try await add(model, "one")
    engine.signIn(with: .google)
    await settle()
    // the app starts again, still signed in: the reader loads before sync is ready
    let restarted = reader()
    try await restarted.load()
    restarted.toggleStarFor(try #require(restarted.state.entries.first).id)
    _ = self.engine(restarted, auth: FakeAuth(signedIn: "alice"), accounts: ["alice": alice])
    await settle()
    #expect(alice.entries.values.first?.document.starred == true)
  }

  /// Sign in, upload one article, sign in again, let its body expire from the account, then open
  /// it `age` after it was added.
  private func lookupsAfterOpening(_ age: Int64) async throws {
    let model = reader()
    let engine = engine(model)
    try await add(model, "one")
    engine.signIn(with: .google)
    await settle()
    auth.expire()
    await settle()
    engine.signIn(with: .google)
    await settle()
    alice.bodies = [:]
    alice.bodyLookups = 0
    time.now += age
    model.open(try #require(model.state.entries.first).id)
    await settle()
  }

  @Test("opening an article older than a body can last uploads this device's copy again")
  func oldArticleRestoresBody() async throws {
    try await lookupsAfterOpening((365 + 7) * 24 * 60 * 60 * 1000 + 60_000)
    #expect(alice.bodyLookups == 1)
    #expect(alice.bodies.count == 1)
  }

  @Test("a newer article's body cannot have expired, so nothing is looked up")
  func newArticleLooksNothingUp() async throws {
    try await lookupsAfterOpening((365 + 7) * 24 * 60 * 60 * 1000 - 60_000)
    #expect(alice.bodyLookups == 0)
    #expect(alice.bodies.isEmpty)
  }
}
