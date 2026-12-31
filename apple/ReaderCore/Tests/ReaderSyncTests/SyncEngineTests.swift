import ReaderCore
import Testing

@testable import ReaderSync

private let day: Int64 = 24 * 60 * 60 * 1000
private let address = "https://a.example/feed"

// One at a time: each test runs its virtual time by yielding the main actor, which tests running
// alongside would slow many times over.
@MainActor
@Suite(.serialized)
struct SyncEngineTests {
  private let reader = TestReader()
  private let alice = FakeAccount()
  private let bob = FakeAccount()
  private let auth = FakeAuth()
  private let syncPreferences = MemorySyncPreferences()
  private let clock = VirtualClock(now: 1_800_000_000_000)
  private let timing = SyncTiming(flushDelayMs: 100, retryMs: 1000, olderPauseMs: 10, overlapMs: 0)

  private func engine(
    _ host: TestReader? = nil, auth: FakeAuth? = nil, accounts: [String: FakeAccount]? = nil,
    preferences: MemorySyncPreferences? = nil, inBackground: Bool = false
  ) -> SyncEngine {
    let target = host ?? reader
    let started = SyncEngine(
      auth: auth ?? self.auth, backend: FakeBackend(accounts ?? ["alice": alice, "bob": bob]),
      host: target, preferences: preferences ?? syncPreferences, clock: clock, timing: timing,
      inBackground: inBackground)
    target.sync = started
    return started
  }

  private func settle() async {
    await clock.advance(by: 5_000)
  }

  private func onlyEntry(_ account: FakeAccount) -> EntryDocument? {
    account.entries.count == 1 ? account.entries.values.first?.document : nil
  }

  @Test("the first sign-in uploads this device's feeds, entries, settings and bodies")
  func firstSignInUploads() async {
    let engine = engine()
    reader.addFeed(address, items: ["one", "two"])
    let id = feedId(address)
    reader.changeSettings("feed:\(id)") { settings in settings.hideWords = ["x"] }
    engine.signIn(with: .google)
    await settle()
    #expect(alice.subscriptions[id]?.url == address)
    #expect(alice.entries.count == 2)
    #expect(alice.settings["feed:\(id)"]?.hideWords == ["x"])
    #expect(alice.bodies.count == 2)
    #expect(engine.ui.value.report.status == .synced)
    #expect(engine.ui.value.report.email == "alice@example.com")
    #expect(engine.ui.value.report.photoUrl == "https://lh3.googleusercontent.com/a/alice=s96-c")
  }

  @Test("a mark made on another device arrives and is not sent back")
  func remoteMarkArrives() async throws {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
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
    #expect(reader.entries.count == 1)
    #expect(reader.entries.first?.read == true)
    #expect(reader.entries.first?.starred == true)
    #expect(alice.commits == commits)
  }

  @Test("the account is caught up only once its entries come from the server")
  func caughtUpFromServer() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    engine.signOut()
    await settle()
    alice.cacheFirst = true
    engine.signIn(with: .google)
    await settle()
    #expect(!engine.ui.value.report.caughtUp)
    alice.answerFromServer()
    await settle()
    #expect(engine.ui.value.report.caughtUp)
  }

  @Test("marks and unsubscribes made here go to the account")
  func localChangesSent() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    reader.toggleStar(reader.entries[0].id)
    await settle()
    #expect(onlyEntry(alice)?.starred == true)
    reader.removeFeed(feedId(address))
    await settle()
    #expect(alice.subscriptions.count == 1)
    #expect(alice.subscriptions.values.first?.deleted == true)
    #expect(alice.entries.isEmpty)
  }

  @Test("a new device takes the account's feeds and entries")
  func newDeviceTakesAccount() async {
    let firstEngine = engine()
    reader.addFeed(address, items: ["one"])
    firstEngine.signIn(with: .google)
    await settle()
    firstEngine.signOut()
    await settle()
    let second = TestReader()
    let secondEngine = engine(
      second, accounts: ["alice": alice], preferences: MemorySyncPreferences())
    secondEngine.signIn(with: .google)
    await settle()
    #expect(second.feeds.map(\.url) == [address])
    #expect(second.entries.count == 1)
    let body = await second.open(second.entries[0].id)
    #expect(body.contains("About one"))
  }

  /// Give `account` a feed this device does not have.
  private func follow(_ account: FakeAccount, _ url: String = "https://b.example/feed") {
    account.subscriptions[feedId(url)] = SubscriptionDocument(
      url: url, title: url, folder: "", renamed: false, icon: "", siteUrl: "", updatedAt: 1,
      deleted: false)
  }

  /// Sign in to `alice`, which follows a feed this device lacks, with one feed here.
  private func askingEngine() async -> SyncEngine {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    follow(alice)
    engine.signIn(with: .google)
    await settle()
    return engine
  }

  @Test("signing in with feeds the account lacks asks before anything is sent or removed")
  func missingFeedsAsk() async {
    let engine = await askingEngine()
    #expect(engine.ui.value.report.status == .waiting)
    #expect(engine.ui.value.missingFeeds == 1)
    reader.toggleStar(reader.entries[0].id)
    engine.flushNow()
    await settle()
    #expect(alice.commits == 0)
    #expect(alice.bodies.isEmpty)
    #expect(alice.listenerCount == 0)
    #expect(reader.feeds.map(\.url) == [address])
  }

  @Test("adding this device's feeds merges them, with what changed while asking")
  func addLocalMerges() async {
    let engine = await askingEngine()
    reader.toggleStar(reader.entries[0].id)
    engine.addLocal()
    await settle()
    #expect(alice.subscriptions.count == 2)
    #expect(onlyEntry(alice)?.starred == true)
    #expect(reader.feeds.count == 2)
    #expect(engine.ui.value.report.status == .synced)
    #expect(engine.ui.value.missingFeeds == nil)
    #expect(!engine.ui.value.joining)
  }

  @Test("adding a feed the account removed before keeps it")
  func addedFeedOutlivesRemoval() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    follow(alice)
    let id = feedId(address)
    alice.subscriptions[id] = subscriptionTombstone(reader.now + 1_000)
    reader.now += 2_000
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.missingFeeds == 1)
    engine.addLocal()
    await settle()
    #expect(reader.feeds.contains { feed in feed.id == id })
    #expect(alice.subscriptions[id]?.deleted == false)
    #expect(alice.entries.count == 1)
  }

  @Test(
    "feeds merged without a question outlive the account's old removals", arguments: [true, false])
  func mergedFeedsOutliveRemoval(_ remembersOther: Bool) async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    if remembersOther {
      auth.nextUid = "bob"
      engine.signIn(with: .google)
      await settle()
      auth.expire()
      await settle()
      auth.nextUid = "alice"
    }
    let id = feedId(address)
    alice.subscriptions[id] = subscriptionTombstone(reader.now + 1_000)
    reader.now += 2_000
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.report.status == .synced)
    #expect(reader.feeds.map(\.id) == [id])
    #expect(alice.subscriptions[id]?.deleted == false)
  }

  @Test("removals made before the account was deleted delete nothing in the next")
  func removalsForgottenAfterDelete() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    reader.removeFeed(feedId(address))
    await settle()
    #expect(!reader.tombstones.isEmpty)
    engine.deleteAccount()
    await settle()
    #expect(auth.deleted)
    #expect(reader.tombstones.isEmpty)
    follow(bob, address)
    auth.nextUid = "bob"
    engine.signIn(with: .google)
    await settle()
    #expect(bob.subscriptions[feedId(address)]?.deleted == false)
    #expect(reader.feeds.count == 1)
  }

  @Test("removals made under the last account delete nothing in another", arguments: [true, false])
  func removalsStayBehind(_ hasFeeds: Bool) async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    if hasFeeds {
      reader.addFeed("https://b.example/feed", items: [])
    }
    engine.signIn(with: .google)
    await settle()
    reader.removeFeed(feedId(address))
    await settle()
    auth.expire()
    await settle()
    #expect(!reader.tombstones.isEmpty)
    follow(bob, address)
    follow(bob)
    auth.nextUid = "bob"
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.report.status == .synced)
    #expect(bob.subscriptions[feedId(address)]?.deleted == false)
    #expect(reader.feeds.count == 2)
  }

  @Test("removals made while signed out still go to the first account")
  func ownRemovalsSent() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    reader.removeFeed(feedId(address))
    follow(alice, address)
    engine.signIn(with: .google)
    await settle()
    #expect(alice.subscriptions[feedId(address)]?.deleted == true)
  }

  @Test("a feed added or removed while asking changes what is asked")
  func questionFollowsFeeds() async {
    let engine = await askingEngine()
    reader.addFeed("https://c.example/feed", items: [])
    #expect(engine.ui.value.missingFeeds == 2)
    reader.removeFeed(feedId("https://c.example/feed"))
    reader.removeFeed(feedId(address))
    await settle()
    #expect(engine.ui.value.missingFeeds == nil)
    #expect(engine.ui.value.report.status == .synced)
  }

  @Test("article texts still to upload are remembered across a restart, and signing out asks")
  func bodiesRemembered() async {
    let engine = engine()
    reader.addFeed(address, items: ["one", "two"])
    alice.failingBodyLookups = 1_000
    engine.signIn(with: .google)
    await settle()
    #expect(alice.entries.count == 2)
    #expect(alice.bodies.isEmpty)
    engine.close()
    let restarted = self.engine(auth: FakeAuth(signedIn: "alice"))
    await settle()
    #expect(restarted.ui.value.report.status == .synced)
    restarted.signOut()
    await settle()
    #expect(restarted.ui.value.unsent)
    #expect(reader.entries.count == 2)
    restarted.staySignedIn()
    alice.failingBodyLookups = 0
    restarted.signOut()
    await settle()
    #expect(alice.bodies.count == 2)
    #expect(restarted.ui.value.report.status == .off)
    #expect(reader.entries.isEmpty)
  }

  @Test("article texts still to upload outlast a sign-in that ends by itself")
  func bodiesOutlastExpiry() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    alice.failingBodyLookups = 1_000
    engine.signIn(with: .google)
    await settle()
    auth.expire()
    await settle()
    alice.failingBodyLookups = 0
    engine.signIn(with: .google)
    await settle()
    #expect(alice.bodies.count == 1)
  }

  @Test("removing this device's feeds takes only the account's data")
  func replaceLocalTakesAccount() async {
    let engine = await askingEngine()
    engine.replaceLocal()
    await settle()
    #expect(reader.feeds.map(\.url) == ["https://b.example/feed"])
    #expect(reader.entries.isEmpty)
    #expect(alice.subscriptions.count == 1)
    #expect(alice.entries.isEmpty)
    #expect(engine.ui.value.report.status == .synced)
  }

  @Test("removing that fails asks again")
  func replaceLocalFails() async {
    let engine = await askingEngine()
    reader.failingClears = 1
    engine.replaceLocal()
    await settle()
    #expect(engine.ui.value.missingFeeds == 1)
    #expect(alice.listenerCount == 0)
    engine.replaceLocal()
    await settle()
    #expect(reader.feeds.map(\.url) == ["https://b.example/feed"])
  }

  @Test("canceling the sign-in signs out and leaves the device and the account alone")
  func cancelKeepsData() async {
    let engine = await askingEngine()
    engine.cancelSignIn()
    await settle()
    #expect(engine.ui.value.report.status == .off)
    #expect(!engine.ui.value.joining)
    #expect(auth.state.value.uid == nil)
    #expect(reader.feeds.map(\.url) == [address])
    #expect(reader.entries.count == 1)
    #expect(alice.commits == 0)
    #expect(syncPreferences.get(accountKey) == nil)
    #expect(syncPreferences.get(clearKey) == nil)
  }

  @Test("the question is asked again when the app starts again")
  func askedAgainAfterRestart() async {
    let engine = await askingEngine()
    engine.close()
    let restarted = self.engine(auth: FakeAuth(signedIn: "alice"))
    await settle()
    #expect(restarted.ui.value.missingFeeds == 1)
    #expect(alice.commits == 0)
  }

  @Test("nothing is asked when the account has every feed here, or none at all")
  func nothingToAsk() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    follow(alice)
    follow(alice, address)
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.report.status == .synced)
    #expect(alice.entries.count == 1)
    auth.expire()
    await settle()
    auth.nextUid = "bob"
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.report.status == .synced)
    #expect(bob.subscriptions.count == 2)
  }

  @Test("another account than the last asks about this device's feeds too")
  func otherAccountAsks() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    auth.expire()
    await settle()
    follow(bob)
    auth.nextUid = "bob"
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.missingFeeds == 1)
    #expect(bob.commits == 0)
  }

  @Test("an account that cannot be read is tried again, and the sign-in can be canceled meanwhile")
  func unreadAccountWaits() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    follow(alice)
    alice.offline = true
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.joining)
    #expect(engine.ui.value.missingFeeds == nil)
    #expect(engine.ui.value.report.status == .error)
    engine.cancelSignIn()
    await settle()
    #expect(engine.ui.value.report.status == .off)
    #expect(reader.feeds.count == 1)
    engine.signIn(with: .google)
    await settle()
    alice.offline = false
    await settle()
    #expect(engine.ui.value.missingFeeds == 1)
    #expect(alice.commits == 0)
  }

  @Test("signing out clears this device, its progress and the saved copy of the account")
  func signOutClears() async {
    let backend = FakeBackend(["alice": alice])
    let engine = SyncEngine(
      auth: auth, backend: backend, host: reader, preferences: syncPreferences, clock: clock,
      timing: timing)
    reader.sync = engine
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    engine.signOut()
    await settle()
    #expect(engine.ui.value.report.status == .off)
    #expect(!engine.ui.value.signingOut)
    #expect(reader.local() == LocalData(feeds: [], entries: [], settings: [:], tombstones: [:]))
    #expect(syncPreferences.values.isEmpty)
    #expect(backend.cacheClears == 1)
    #expect(alice.subscriptions.count == 1)
    #expect(alice.entries.count == 1)
  }

  @Test("changes that have not reached the account ask before signing out, and staying carries on")
  func unsentChangesAsk() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    alice.offline = true
    reader.toggleStar(reader.entries[0].id)
    engine.signOut()
    await clock.advance(by: 4_000)
    #expect(engine.ui.value.signingOut)
    #expect(!engine.ui.value.unsent)
    await settle()
    #expect(engine.ui.value.unsent)
    #expect(!engine.ui.value.signingOut)
    #expect(auth.state.value.uid == "alice")
    #expect(reader.feeds.count == 1)
    // made while the question is open
    reader.changeSettings("all") { settings in settings.hideWords = ["x"] }
    engine.staySignedIn()
    #expect(!engine.ui.value.unsent)
    alice.offline = false
    await settle()
    #expect(onlyEntry(alice)?.starred == true)
    #expect(alice.settings["all"]?.hideWords == ["x"])
    #expect(engine.ui.value.report.status == .synced)
    engine.signOut()
    await settle()
    #expect(engine.ui.value.report.status == .off)
    #expect(reader.feeds.isEmpty)
  }

  @Test("signing out anyway clears this device, and its changes reach no other account")
  func signOutAnyway() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    alice.failingCommits = 1_000
    reader.toggleStar(reader.entries[0].id)
    engine.signOut()
    await settle()
    #expect(engine.ui.value.unsent)
    engine.signOutAnyway()
    await settle()
    #expect(engine.ui.value.report.status == .off)
    #expect(!engine.ui.value.unsent)
    #expect(reader.feeds.isEmpty)
    #expect(syncPreferences.values.isEmpty)
    auth.nextUid = "bob"
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.report.status == .synced)
    #expect(bob.subscriptions.isEmpty)
    #expect(bob.entries.isEmpty)
  }

  @Test("with nothing waiting, signing out needs no network")
  func signOutOffline() async {
    let backend = FakeBackend(["alice": alice])
    let engine = SyncEngine(
      auth: auth, backend: backend, host: reader, preferences: syncPreferences, clock: clock,
      timing: timing)
    reader.sync = engine
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    backend.online.value = false
    alice.offline = true
    engine.signOut()
    await clock.runCurrent()
    #expect(engine.ui.value.report.status == .off)
    #expect(reader.feeds.isEmpty)
  }

  @Test("a first upload under way counts as not having reached the account")
  func firstUploadAsks() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    alice.failingCommits = 1_000
    engine.signIn(with: .google)
    await settle()
    engine.signOut()
    await settle()
    #expect(engine.ui.value.unsent)
    #expect(reader.entries.count == 1)
  }

  @Test("a sign-in that ends by itself keeps this device's data, even while asking")
  func expiredKeepsData() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    alice.failingCommits = 1_000
    reader.toggleStar(reader.entries[0].id)
    engine.signOut()
    await settle()
    #expect(engine.ui.value.unsent)
    auth.expire()
    await settle()
    #expect(!engine.ui.value.unsent)
    #expect(engine.ui.value.report.status == .off)
    #expect(reader.feeds.count == 1)
    #expect(syncPreferences.get(accountKey) == "alice")
    // the same account carries on without a question, and takes what changed
    follow(alice)
    alice.failingCommits = 0
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.report.status == .synced)
    #expect(onlyEntry(alice)?.starred == true)
  }

  @Test("articles found after the sign-in ended while the app was closed are uploaded later")
  func foundWhileSignedOutUploaded() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    engine.close()
    // the app starts with nobody signed in
    let restarted = self.engine()
    auth.expire()
    await settle()
    reader.refresh(address, title: address, items: ["one", "two"])
    restarted.signIn(with: .google)
    await settle()
    #expect(alice.entries.count == 2)
  }

  @Test("a sign-out that ended before clearing is finished when the app starts again")
  func clearFinishesAfterRestart() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    reader.failingClears = 1
    engine.signOut()
    await settle()
    #expect(syncPreferences.get(clearKey) == "alice")
    #expect(!reader.feeds.isEmpty)
    engine.close()
    let restarted = self.engine(auth: FakeAuth())
    await settle()
    #expect(reader.feeds.isEmpty)
    #expect(syncPreferences.values.isEmpty)
    #expect(restarted.ui.value.report.status == .off)
  }

  private func start(_ backend: FakeBackend, auth: FakeAuth) -> SyncEngine {
    let engine = SyncEngine(
      auth: auth, backend: backend, host: reader, preferences: syncPreferences, clock: clock,
      timing: timing)
    reader.sync = engine
    return engine
  }

  @Test("a saved copy of the account that could not be cleared is cleared at the next start")
  func cacheClearedAfterRestart() async {
    let backend = FakeBackend(["alice": alice])
    let engine = start(backend, auth: auth)
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    backend.failingCacheClears = 2
    engine.signOut()
    await settle()
    #expect(engine.ui.value.report.status == .off)
    #expect(reader.feeds.isEmpty)
    for (clears, due) in [(2, true), (3, false), (3, false)] {
      let restarted = start(backend, auth: FakeAuth())
      await settle()
      #expect(restarted.ui.value.report.status == .off)
      #expect(backend.cacheClears == clears)
      #expect((syncPreferences.get(cacheKey) != nil) == due)
      restarted.close()
    }
  }

  @Test("a saved copy that never clears holds up neither starting nor signing in for long")
  func hangingCacheClear() async {
    let backend = FakeBackend(["alice": alice])
    backend.cacheClearHangs = true
    syncPreferences.set(cacheKey, "alice")
    let engine = start(backend, auth: auth)
    await settle()
    #expect(engine.ui.value.report.status == .off)
    #expect(syncPreferences.get(cacheKey) != nil)
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.report.status == .synced)
    #expect(backend.cacheClears == 2)
  }

  @Test("a saved copy is left alone once someone has signed in, since it holds their changes")
  func cacheKeptForNextAccount() async {
    let backend = FakeBackend(["alice": alice])
    syncPreferences.set(cacheKey, "bob")
    let engine = start(backend, auth: FakeAuth(signedIn: "alice"))
    await settle()
    #expect(engine.ui.value.report.status == .synced)
    #expect(backend.cacheClears == 0)
    #expect(syncPreferences.get(cacheKey) == nil)
  }

  @Test("an app closed just before signing out signs out and clears when it starts again")
  func signOutFinishesAfterRestart() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    engine.close()
    syncPreferences.set(clearKey, "alice")
    let commits = alice.commits
    let signedIn = FakeAuth(signedIn: "alice")
    _ = self.engine(auth: signedIn)
    await settle()
    #expect(signedIn.state.value.uid == nil)
    #expect(reader.feeds.isEmpty)
    #expect(syncPreferences.values.isEmpty)
    #expect(alice.commits == commits)
  }

  @Test("signing in waits for a clearing that failed, so nothing goes into the next account")
  func signInFinishesClearing() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    reader.failingClears = 2
    engine.signOut()
    await settle()
    auth.nextUid = "bob"
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.signInProblem == .failed)
    #expect(auth.state.value.uid == nil)
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.report.status == .synced)
    #expect(bob.subscriptions.isEmpty)
  }

  @Test("a sign-out that fails clears nothing and carries on syncing")
  func failedSignOut() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    auth.signOutFails = true
    engine.signOut()
    await settle()
    #expect(reader.feeds.count == 1)
    #expect(syncPreferences.get(clearKey) == nil)
    reader.toggleStar(reader.entries[0].id)
    await settle()
    #expect(onlyEntry(alice)?.starred == true)
    #expect(engine.ui.value.report.status == .synced)
  }

  @Test("deleting the account empties it, deletes the sign-in and keeps this device's data")
  func deleteAccount() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    engine.deleteAccount()
    await settle()
    #expect(alice.subscriptions.isEmpty)
    #expect(alice.entries.isEmpty)
    #expect(auth.deleted)
    #expect(engine.ui.value.report.status == .off)
    #expect(!reader.feeds.isEmpty)
    #expect(!engine.ui.value.deleting)
  }

  @Test("a change made before sync has started still reaches the account")
  func earlyChangeSent() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    // the app starts again, still signed in: the reader loads before sync is ready
    let restarted = TestReader(loading: reader)
    restarted.toggleStar(restarted.entries[0].id)
    _ = self.engine(restarted, auth: FakeAuth(signedIn: "alice"), accounts: ["alice": alice])
    await settle()
    #expect(onlyEntry(alice)?.starred == true)
  }

  @Test("an account delete that fails before emptying it keeps syncing")
  func deleteFailsBeforeEmptying() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    alice.deleteDataFails = true
    engine.deleteAccount()
    reader.toggleStar(reader.entries[0].id)
    await settle()
    #expect(engine.ui.value.deleteFailed)
    #expect(!auth.deleted)
    #expect(engine.ui.value.report.status == .synced)
    #expect(engine.ui.value.report.email == "alice@example.com")
    #expect(onlyEntry(alice)?.starred == true)
  }

  @Test("an account delete that fails after emptying it signs out without uploading again")
  func deleteFailsAfterEmptying() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    auth.deleteFails = true
    engine.deleteAccount()
    await settle()
    #expect(engine.ui.value.deleteFailed)
    #expect(!auth.deleted)
    #expect(engine.ui.value.report.status == .off)
    #expect(alice.entries.isEmpty)
    #expect(alice.subscriptions.isEmpty)
    #expect(!reader.entries.isEmpty)
  }

  @Test("closing the chooser before an account delete leaves the account alone")
  func chooserClosed() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    auth.chooserClosed = true
    engine.deleteAccount()
    await settle()
    #expect(!engine.ui.value.deleteFailed)
    #expect(!engine.ui.value.deleting)
    #expect(!auth.deleted)
    #expect(alice.subscriptions.count == 1)
    #expect(alice.entries.count == 1)
    reader.toggleStar(reader.entries[0].id)
    await settle()
    #expect(engine.ui.value.report.status == .synced)
    #expect(onlyEntry(alice)?.starred == true)
  }

  @Test("a failed write is tried again")
  func failedWriteRetried() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    alice.failingCommits = 1
    reader.toggleStar(reader.entries[0].id)
    await clock.advance(by: 500)
    #expect(onlyEntry(alice)?.starred == false)
    #expect(engine.ui.value.report.status == .error)
    await settle()
    #expect(onlyEntry(alice)?.starred == true)
    #expect(engine.ui.value.report.status == .synced)
  }

  @Test("a feed's account entries stay until its unsubscribe is written")
  func entriesStayUntilUnsubscribeWritten() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    alice.failingCommits = 1
    reader.removeFeed(feedId(address))
    await clock.advance(by: 500)
    #expect(alice.subscriptions.values.first?.deleted == false)
    #expect(alice.entries.count == 1)
    await settle()
    #expect(alice.subscriptions.values.first?.deleted == true)
    #expect(alice.entries.isEmpty)
  }

  @Test("an Apple account with no email or name counts as signed in and syncs")
  func appleWithoutEmail() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    auth.nextEmail = ""
    engine.signIn(with: .apple)
    await settle()
    #expect(engine.ui.value.signedIn)
    #expect(engine.ui.value.report.signedIn)
    #expect(engine.ui.value.report.email == "")
    #expect(engine.ui.value.report.providers == [.apple])
    #expect(alice.entries.count == 1)
  }

  @Test("a closed sign-in is no problem, and one whose email is taken says so")
  func signInEnds() async {
    let engine = engine()
    auth.signInEnds = .closed
    engine.signIn(with: .apple)
    await settle()
    #expect(engine.ui.value.signInProblem == nil)
    auth.signInEnds = .emailInUse
    engine.signIn(with: .google)
    await settle()
    #expect(engine.ui.value.signInProblem == .emailInUse)
    #expect(!engine.ui.value.signedIn)
  }

  @Test("connecting the other sign-in keeps the account and its data")
  func connectKeepsAccount() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    engine.connect(.apple)
    await settle()
    #expect(engine.ui.value.report.providers == [.google, .apple])
    #expect(engine.ui.value.connectProblem == nil)
    #expect(!engine.ui.value.connecting)
    #expect(auth.state.value.uid == "alice")
    #expect(alice.entries.count == 1)
  }

  @Test("a sign-in of another account is not connected, and nothing changes in either")
  func connectInUse() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    auth.connectEnds = .inUse
    engine.connect(.apple)
    await settle()
    #expect(engine.ui.value.connectProblem == .inUse)
    #expect(auth.state.value.uid == "alice")
    #expect(engine.ui.value.report.providers == [.google])
    #expect(alice.entries.count == 1)
    #expect(bob.entries.isEmpty)
    // opening the account again starts clean
    engine.refreshAccount()
    await settle()
    #expect(engine.ui.value.connectProblem == nil)
  }

  @Test("closing the connecting sign-in is no problem, and a failed one says so")
  func connectClosedOrFailed() async {
    let engine = engine()
    engine.signIn(with: .google)
    await settle()
    auth.connectEnds = .closed
    engine.connect(.apple)
    await settle()
    #expect(engine.ui.value.connectProblem == nil)
    auth.connectFails = true
    engine.connect(.apple)
    await settle()
    #expect(engine.ui.value.connectProblem == .failed)
    #expect(!engine.ui.value.connecting)
  }

  @Test("deleting with Apple connected confirms with Apple and revokes it before deleting")
  func deleteRevokesApple() async {
    let engine = engine()
    engine.signIn(with: .google)
    await settle()
    // connected on another device since
    auth.connectedElsewhere = [.apple]
    alice.onEmpty = { [auth] in auth.steps.append("empty") }
    engine.deleteAccount()
    await settle()
    #expect(auth.steps == ["confirm apple.com", "revoke", "empty", "delete"])
    #expect(!engine.ui.value.appleStillListed)
    #expect(!engine.ui.value.signedIn)
  }

  @Test("a deletion too long after confirming signs in again and revokes that Apple sign-in too")
  func deleteConfirmsTwice() async {
    let engine = engine()
    engine.signIn(with: .apple)
    await settle()
    auth.tooOld = true
    engine.deleteAccount()
    await settle()
    #expect(
      auth.steps == [
        "confirm apple.com", "revoke", "delete", "confirm apple.com", "revoke", "delete",
      ])
    #expect(auth.deleted)
    #expect(!engine.ui.value.deleteFailed)
    #expect(!engine.ui.value.signedIn)
  }

  @Test("a deletion whose second sign-in is closed fails, said signed out without Apple's notice")
  func deleteSecondConfirmationClosed() async {
    let engine = engine()
    engine.signIn(with: .apple)
    await settle()
    auth.tooOld = true
    auth.secondChooserClosed = true
    auth.revokeFails = true
    engine.deleteAccount()
    await settle()
    #expect(!auth.deleted)
    #expect(engine.ui.value.deleteFailed)
    #expect(!engine.ui.value.appleStillListed)
    #expect(!engine.ui.value.signedIn)
    // the account still exists, so this device stays its own
    #expect(syncPreferences.get(accountKey) == "alice")
    // the next sign-in clears it
    engine.signIn(with: .apple)
    await settle()
    #expect(!engine.ui.value.deleteFailed)
  }

  @Test("a sign-in whose email is another account's is told apart from one in use")
  func connectEmailInUse() async {
    let engine = engine()
    engine.signIn(with: .google)
    await settle()
    auth.connectEnds = .emailInUse
    engine.connect(.apple)
    await settle()
    #expect(engine.ui.value.connectProblem == .emailInUse)
  }

  @Test("deleting a Google account asks Apple for nothing")
  func deleteGoogleOnly() async {
    let engine = engine()
    engine.signIn(with: .google)
    await settle()
    engine.deleteAccount()
    await settle()
    #expect(auth.steps == ["confirm google.com", "delete"])
  }

  @Test("an account is deleted even when Apple cannot be revoked, and that is said")
  func revokeFails() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .apple)
    await settle()
    auth.revokeFails = true
    engine.deleteAccount()
    await settle()
    #expect(auth.deleted)
    #expect(alice.entries.isEmpty)
    #expect(engine.ui.value.appleStillListed)
    #expect(!engine.ui.value.deleteFailed)
    #expect(!engine.ui.value.signedIn)
  }

  @Test("signing out right after a change still sends it")
  func signOutSendsChange() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    reader.toggleStar(reader.entries[0].id)
    engine.signOut()
    await settle()
    #expect(onlyEntry(alice)?.starred == true)
    #expect(engine.ui.value.report.photoUrl == "")
  }

  @Test("leaving the screen sends a change without the usual wait")
  func leavingSendsChange() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    reader.toggleStar(reader.entries[0].id)
    await engine.flushAndWait()
    #expect(onlyEntry(alice)?.starred == true)
  }

  @Test("feeds, entries and settings too long for the account stay on this device")
  func tooLongStaysHere() async throws {
    let engine = engine()
    engine.signIn(with: .google)
    await settle()
    let longUrl = "https://a.example/" + String(repeating: "x", count: 9000)
    let feed = Feed(
      id: feedId(longUrl), url: longUrl, title: "Long", siteUrl: "", icon: "", renamed: false,
      folder: "", error: "", updatedAt: 1)
    let longGuid = String(repeating: "g", count: 9000)
    try await reader.apply(RemoteChange(feeds: [feed]))
    reader.sync?.queue(
      LocalChange(
        feeds: [feed], entries: [changed(sampleEntry()) { entry in entry.guid = longGuid }]))
    reader.sync?.queue(
      LocalChange(settings: [
        "folder:" + String(repeating: "k", count: 1200): SavedSettings(
          defaultSettings, updatedAt: 1)
      ]))
    await settle()
    #expect(alice.subscriptions.isEmpty)
    #expect(alice.entries.isEmpty)
    #expect(alice.settings.isEmpty)
  }

  @Test("a feed's own new name is kept here and not sent")
  func ownNameKeptHere() async throws {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    let id = feedId(address)
    let before = try #require(reader.feeds.first)
    reader.refresh(address, title: "Renamed by the site", items: ["one", "two"])
    await settle()
    let after = try #require(reader.feeds.first)
    #expect(reader.feeds.count == 1)
    #expect(after.title == "Renamed by the site")
    #expect(after.updatedAt == before.updatedAt)
    #expect(alice.subscriptions[id]?.title == address)
    #expect(alice.entries.count == 2)
  }

  @Test("choosing a retention saves it and stamps the account's entries, starred ones excepted")
  func retentionStamped() async {
    let engine = engine()
    reader.addFeed(address, items: ["one", "two"])
    engine.signIn(with: .google)
    await settle()
    let starred = reader.entries[0]
    reader.toggleStar(starred.id)
    await settle()
    let syncedBefore = alice.entries.mapValues(\.syncedAt)
    engine.setRetention(30)
    await settle()
    #expect(alice.account?.retentionDays == 30)
    #expect(engine.ui.value.report.retention == 30)
    for entry in reader.entries {
      let expected = entry.id == starred.id ? nil : entry.addedAt + 30 * day
      #expect(alice.entries[entry.id]?.document.expireAt == expected)
    }
    #expect(alice.expiryWrites == 1)
    // only the expiry changed, so other devices download nothing again
    #expect(alice.entries.mapValues(\.syncedAt) == syncedBefore)
    #expect(parseState(syncPreferences.get(stateKey("alice"))).restamp == nil)
    engine.setRetention(nil)
    await settle()
    #expect(alice.entries.values.allSatisfy { stored in stored.document.expireAt == nil })
    #expect(alice.account?.retentionDays == 0)
  }

  @Test("starring clears an entry's expiry and unstarring sets it again")
  func starringClearsExpiry() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    engine.setRetention(90)
    await settle()
    let entry = reader.entries[0]
    let expiry = entry.addedAt + 90 * day
    #expect(alice.entries[entry.id]?.document.expireAt == expiry)
    reader.toggleStar(entry.id)
    await settle()
    #expect(alice.entries[entry.id]?.document.expireAt == nil)
    reader.toggleStar(entry.id)
    await settle()
    #expect(alice.entries[entry.id]?.document.expireAt == expiry)
  }

  @Test("a newer retention from another device is taken up, and uploads follow it")
  func remoteRetentionTaken() async {
    let engine = engine()
    engine.signIn(with: .google)
    await settle()
    alice.chooseElsewhere(AccountDocument(retentionDays: 365, updatedAt: 5, stampedDays: 365))
    await settle()
    #expect(engine.ui.value.report.retention == 365)
    reader.addFeed(address, items: ["one"])
    await settle()
    let entry = reader.entries[0]
    #expect(alice.entries[entry.id]?.document.expireAt == entry.addedAt + 365 * day)
    #expect(!alice.bodyExpiries.isEmpty)
    #expect(alice.bodyExpiries.values.allSatisfy { expiry in expiry != nil })
    // the other device made no pass of its own here
    #expect(alice.expiryWrites == 0)
  }

  @Test("an older retention in the account is replaced by this device's")
  func olderRemoteRetentionReplaced() async {
    let engine = engine()
    engine.signIn(with: .google)
    await settle()
    engine.setRetention(30)
    await settle()
    let chosen = alice.account
    alice.chooseElsewhere(AccountDocument(retentionDays: 90, updatedAt: 1, stampedDays: 90))
    await settle()
    #expect(alice.account == chosen)
    #expect(engine.ui.value.report.retention == 30)
  }

  /// Sign in, upload one article, sign in again, let its body expire from the account, then open
  /// it `age` after it was added.
  private func lookupsAfterOpening(age: Int64) async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    auth.expire()
    await settle()
    engine.signIn(with: .google)
    await settle()
    alice.bodies = [:]
    alice.bodyLookups = 0
    reader.now += age
    _ = await reader.open(reader.entries[0].id)
    await settle()
  }

  @Test("opening an article older than a body can last uploads this device's copy again")
  func oldBodyRestored() async {
    await lookupsAfterOpening(age: (365 + 7) * day + 60_000)
    #expect(alice.bodyLookups == 1)
    #expect(alice.bodies.count == 1)
  }

  @Test("a newer article's body cannot have expired, so nothing is looked up")
  func newBodyNotLookedUp() async {
    await lookupsAfterOpening(age: (365 + 7) * day - 60_000)
    #expect(alice.bodyLookups == 0)
    #expect(alice.bodies.isEmpty)
  }

  @Test("a retention pass cut short by the sign-in ending finishes after signing in again")
  func restampResumes() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    alice.failingExpiryPages = 1
    engine.setRetention(30)
    await clock.runCurrent()
    auth.expire()
    await settle()
    let chosen = alice.account?.updatedAt ?? 0
    #expect(
      parseState(syncPreferences.get(stateKey("alice"))).restamp
        == Restamp(retentionDays: 30, chosenAt: chosen, after: ""))
    #expect(alice.entries.values.allSatisfy { stored in stored.document.expireAt == nil })
    engine.signIn(with: .google)
    await settle()
    let entry = reader.entries[0]
    #expect(alice.entries[entry.id]?.document.expireAt == entry.addedAt + 30 * day)
    #expect(parseState(syncPreferences.get(stateKey("alice"))).restamp == nil)
  }

  @Test("a device finishes a pass another device left, and records it in the account")
  func unfinishedPassFinished() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    #expect(alice.expiryWrites == 0)
    // another device chose 90 days and stopped before stamping this entry
    alice.chooseElsewhere(AccountDocument(retentionDays: 90, updatedAt: 5, stampedDays: 0))
    await settle()
    let entry = reader.entries[0]
    #expect(alice.entries[entry.id]?.document.expireAt == entry.addedAt + 90 * day)
    #expect(alice.account?.stampedDays == 90)
    #expect(parseState(syncPreferences.get(stateKey("alice"))).restamp == nil)
  }

  @Test("a pass saved before the account's choice changed gives no entry an expiry")
  func stalePassDropped() async throws {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    alice.failingExpiryPages = 1
    engine.setRetention(30)
    await clock.runCurrent()
    // the app closes here, which leaves more behind than the sign-in ending
    let left = syncPreferences.get(stateKey("alice"))
    auth.expire()
    await settle()
    syncPreferences.set(stateKey("alice"), left)
    // meanwhile another device finished that pass, then chose forever and finished that too
    let chosen = try #require(alice.account)
    alice.account = AccountDocument(
      retentionDays: 0, updatedAt: chosen.updatedAt + 1, stampedDays: 0)
    // the choice arrives while the pass reads its first page
    alice.expiryPageTurns = 100
    engine.signIn(with: .google)
    await settle()
    #expect(alice.entries.values.allSatisfy { stored in stored.document.expireAt == nil })
    #expect(engine.ui.value.report.retention == nil)
    #expect(parseState(syncPreferences.get(stateKey("alice"))).restamp == nil)
  }

  @Test("an entry a stale pass stamped is put right once the account's choice is known")
  func staleStampPutRight() async throws {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    alice.failingExpiryPages = 1
    engine.setRetention(30)
    await clock.runCurrent()
    // the app closes here, which leaves more behind than the sign-in ending
    let left = syncPreferences.get(stateKey("alice"))
    auth.expire()
    await settle()
    syncPreferences.set(stateKey("alice"), left)
    let id = try #require(alice.entries.keys.first)
    alice.entries[id]?.document.expireAt = 1
    let chosen = try #require(alice.account)
    alice.account = AccountDocument(
      retentionDays: 0, updatedAt: chosen.updatedAt + 1, stampedDays: 0)
    engine.signIn(with: .google)
    await settle()
    #expect(alice.entries[id]?.document.expireAt == nil)
  }

  @Test("a page read before the choice changed elsewhere is not written")
  func pageOfOldChoiceNotWritten() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    let alice = alice
    alice.onExpiryPage = {
      let chosen = alice.account?.updatedAt ?? 0
      alice.account = AccountDocument(retentionDays: 0, updatedAt: chosen + 1, stampedDays: 0)
    }
    engine.setRetention(30)
    await settle()
    #expect(alice.expiryWrites == 0)
    alice.onExpiryPage = {}
    alice.tellSettings(fromServer: false)
    await settle()
    #expect(alice.expiryWrites == 0)
    alice.tellSettings()
    await settle()
    #expect(alice.expiryWrites == 0)
    #expect(parseState(syncPreferences.get(stateKey("alice"))).restamp == nil)
  }

  @Test("a choice taken back before its pass ended is still due for every device")
  func choiceTakenBack() async {
    let engine = engine()
    engine.signIn(with: .google)
    await settle()
    alice.failingExpiryPages = 2
    engine.setRetention(30)
    await clock.runCurrent()
    engine.setRetention(nil)
    await clock.runCurrent()
    #expect(alice.account?.retentionDays == 0)
    #expect(alice.account?.stampedDays == 30)
    await settle()
    #expect(alice.account?.stampedDays == 0)
  }

  @Test("an account whose entries carry its retention runs no pass")
  func stampedAccountNoPass() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    alice.account = AccountDocument(retentionDays: 30, updatedAt: 5, stampedDays: 30)
    engine.signIn(with: .google)
    await settle()
    #expect(alice.expiryWrites == 0)
  }

  @Test("signing out sends a change whose write failed, without waiting for its retry")
  func signOutSendsFailedChange() async {
    let engine = engine()
    reader.addFeed(address, items: ["one"])
    engine.signIn(with: .google)
    await settle()
    alice.failingCommits = 1
    reader.toggleStar(reader.entries[0].id)
    await clock.advance(by: timing.flushDelayMs + 1)
    #expect(onlyEntry(alice)?.starred == false)
    engine.signOut()
    await clock.runCurrent()
    #expect(onlyEntry(alice)?.starred == true)
  }

  @Test("entries found here are uploaded again after a failed try")
  func foundEntriesRetried() async {
    let engine = engine()
    engine.signIn(with: .google)
    await settle()
    alice.failingCommits = 1
    reader.addFeed(address, items: ["one"])
    await settle()
    #expect(alice.entries.count == 1)
  }

  @Test("a listener that fails and comes back leaves no error behind")
  func listenerComesBack() async {
    let engine = engine()
    engine.signIn(with: .google)
    await settle()
    alice.breakSettingsListener()
    await clock.runCurrent()
    #expect(engine.ui.value.report.status == .error)
    await settle()
    #expect(engine.ui.value.report.status == .synced)
  }

  @Test("in the background only changes are sent, until the app is on screen")
  func backgroundSendsOnly() async {
    let engine = engine(inBackground: true)
    engine.signIn(with: .google)
    await settle()
    reader.addFeed(address, items: ["one"])
    await settle()
    #expect(alice.entries.count == 1)
    #expect(alice.listenerCount == 0)
    #expect(!engine.ui.value.report.feedsKnown)
    engine.enterForeground()
    await settle()
    #expect(alice.listenerCount == 3)
    #expect(engine.ui.value.report.feedsKnown)
  }

  @Test("a write the rules refuse is dropped and the rest of its batch still lands")
  func refusedWriteDropped() async {
    let engine = engine()
    reader.addFeed(address, items: ["one", "two"])
    engine.signIn(with: .google)
    await settle()
    let refused = reader.entries[0]
    let kept = reader.entries[1]
    alice.refusedEntries.insert(refused.id)
    reader.toggleStar(refused.id)
    reader.toggleStar(kept.id)
    await settle()
    #expect(alice.entries[kept.id]?.document.starred == true)
    #expect(alice.entries[refused.id]?.document.starred == false)
    #expect(engine.ui.value.report.status == .synced)
    let commits = alice.commits
    await settle()
    #expect(alice.commits == commits)
  }
}
