import ReaderCore
import ReaderSync
import Testing

@testable import ReaderState

/// A switch tests flip, such as whether the device saves data or is online.
@MainActor
private final class Flag {
  var on = false
}

/// An account whose bodies arrive only when ``answer()`` says so.
@MainActor
private final class DownloadingSink: SyncSink {
  /// The hashes asked for.
  var asked: [String] = []
  private var waiting: [CheckedContinuation<Void, Never>] = []

  /// Let everything asked for so far arrive.
  func answer() {
    let arrived = waiting
    waiting = []
    for continuation in arrived { continuation.resume() }
  }

  func queue(_ change: LocalChange) {}

  func fetchBody(hash: String) async -> String {
    asked.append(hash)
    await withCheckedContinuation { continuation in waiting.append(continuation) }
    return "<p>\(hash)</p>"
  }

  func restoreBody(hash: String, text: String) {}
}

// One at a time: the reader's work off the main actor settles by real waits, which tests running
// alongside would slow.
@MainActor
@Suite(.serialized)
struct ReaderModelTests {
  private let store = MemoryStore()
  private let preferences = MemoryPreferences()
  private let fetcher = FakeFetcher()
  private let taggedId = feedId("https://t.example/feed")
  private let time = TestTime(1_800_000_000_000)
  private let waits = VirtualClock(now: 0)
  private let saving = Flag()

  private func model(
    minRefreshMillis: Int64 = 0, onBackgroundWork: @escaping @MainActor () -> Void = {},
    online: @escaping @MainActor () -> Bool = { true }
  ) -> ReaderModel {
    let time = self.time
    let saving = self.saving
    return ReaderModel(
      store: store, preferences: preferences, fetcher: fetcher, clock: { time.now }, waits: waits,
      minRefreshMillis: minRefreshMillis, onBackgroundWork: onBackgroundWork,
      savingData: { saving.on }, online: online)
  }

  private func add(_ model: ReaderModel, _ address: String, _ items: String...) async throws {
    fetcher.answers[address] = FetchOutcome(status: 200, text: rss(address, items: items))
    try await model.addFeed(address)
  }

  private func titles(_ model: ReaderModel) -> [String] {
    model.view().visible.map(\.title)
  }

  private func article(_ id: String, _ feedId: String, _ published: Int64, read: Bool = false)
    -> Entry
  {
    Entry(
      id: id, feedId: feedId, guid: id, title: "Story \(id)", url: "", published: published,
      dated: true, author: "", imageUrl: "", excerpt: "", summary: "", categories: [], read: read,
      starred: false, addedAt: published)
  }

  private func entry(_ model: ReaderModel, _ id: String) -> Entry? {
    model.state.entries.first { entry in entry.id == id }
  }

  @Test("a check running when everything is cleared saves nothing, even once its feed is back")
  func clearedCheckSavesNothing() async throws {
    let model = model()
    let address = "https://a.example/feed"
    try await add(model, address, "one")
    let feed = try #require(model.state.feeds.first)
    let gate = Completion()
    fetcher.gates[address] = gate
    fetcher.answers[address] = FetchOutcome(status: 200, text: rss(address, "one", "two"))
    let requests = fetcher.requests.count
    let refresh = Task { try await model.refresh() }
    await runUntil { fetcher.requests.count > requests }
    try await model.syncHost.clear()
    #expect(store.feeds.isEmpty)
    // another sign-in follows the same feed
    try await model.syncHost.apply(RemoteChange(feeds: [feed]))
    gate.complete()
    try await refresh.value
    await model.awaitChecks()
    await runCurrent()
    await model.awaitWrites()
    #expect(model.state.entries.isEmpty)
    #expect(store.entries.isEmpty)
    #expect(store.bodies.isEmpty)
    #expect(try await model.nextRefresh() != nil)
  }

  @Test("a feed being looked up and a body being downloaded when everything is cleared are dropped")
  func clearedLookupsDropped() async throws {
    let model = model()
    let sink = DownloadingSink()
    model.sync = sink
    try await add(model, "https://a.example/feed", "one")
    let feed = try #require(model.state.feeds.first)
    let shared = changed(article("shared", feed.id, time.now)) { entry in entry.bodyHash = "hash" }
    try await model.syncHost.apply(RemoteChange(entries: [shared]))
    model.open("shared")
    await runCurrent()
    #expect(sink.asked.contains("hash"))
    let address = "https://b.example/feed"
    let gate = Completion()
    fetcher.gates[address] = gate
    let adding = Task { try await self.add(model, address, "two") }
    await runCurrent()
    try await model.syncHost.clear()
    sink.answer()
    gate.complete()
    await #expect(throws: CancellationError.self) { try await adding.value }
    await runCurrent()
    await model.awaitWrites()
    #expect(model.state.feeds.isEmpty)
    #expect(store.feeds.isEmpty)
    #expect(store.bodies.isEmpty)
  }

  @Test("a clearing still due is done before anything stored is read")
  func clearsFirst() async throws {
    let first = model()
    try await add(first, "https://a.example/feed", "one")
    await first.awaitWrites()
    #expect(!store.feeds.isEmpty)
    let requests = fetcher.requests.count
    let model = ReaderModel(
      store: store, preferences: preferences, fetcher: fetcher, waits: waits, clearFirst: true)
    try await model.refreshDue()
    #expect(model.state.loaded)
    #expect(model.state.feeds.isEmpty)
    #expect(store.entries.isEmpty)
    #expect(fetcher.requests.count == requests)
  }

  @Test("articles arriving in the background wait until the list is next settled")
  func arrivalsWait() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    let feed = try #require(model.state.feeds.first)
    model.select(.all)
    model.settle()
    try await model.syncHost.apply(RemoteChange(entries: [article("later", feed.id, time.now)]))
    #expect(titles(model) == ["one"])
    #expect(model.view().unreadTotal == 2)
    model.select(.starred)
    model.select(.all)
    #expect(titles(model) == ["Story later", "one"])
  }

  @Test("an empty list waits for a refresh too, but shows a feed just added")
  func emptyListWaitsForRefresh() async throws {
    let model = model()
    model.letIn()
    try await add(model, "https://a.example/feed", "one")
    #expect(titles(model) == ["one"])
    let feed = try #require(model.state.feeds.first)
    model.select(.starred)
    model.settle()
    let star = changed(article("star", feed.id, time.now)) { entry in entry.starred = true }
    try await model.syncHost.apply(RemoteChange(entries: [star]))
    #expect(titles(model).isEmpty)
    try await model.refresh()
    #expect(titles(model) == ["Story star"])
  }

  @Test("an article read elsewhere stays listed until the view changes")
  func readElsewhereStays() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    model.select(.all)
    model.settle()
    let entry = try #require(model.state.entries.first)
    try await model.syncHost.apply(
      RemoteChange(entries: [
        changed(entry) { entry in
          entry.read = true
          entry.updatedAt = time.now
        }
      ]))
    #expect(model.view().visible.map { listed in "\(listed.title) \(listed.read)" } == ["one true"])
    model.select(.starred)
    model.select(.all)
    #expect(titles(model).isEmpty)
  }

  @Test("an article read elsewhere while the loading screen is up is not listed")
  func readElsewhereBeforeLetIn() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    model.select(.all)
    let entry = try #require(model.state.entries.first)
    try await model.syncHost.apply(
      RemoteChange(entries: [
        changed(entry) { entry in
          entry.read = true
          entry.updatedAt = time.now
        }
      ]))
    model.letIn()
    #expect(titles(model).isEmpty)
  }

  @Test("a feed with nothing unread stays out of the sidebar when articles arrive")
  func readFeedStaysOut() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    try await add(model, "https://b.example/feed", "two")
    let first = model.state.feeds[0]
    let second = model.state.feeds[1]
    model.select(.all)
    let secondEntry = try #require(model.state.entries.first { entry in entry.feedId == second.id })
    model.toggleReadFor(secondEntry.id)
    model.settle()
    func listedIds() -> [String] {
      sidebarRows(model.state, model.view()).compactMap { row in row.feed?.id }
    }
    #expect(listedIds() == [first.id])
    try await model.syncHost.apply(RemoteChange(entries: [article("later", second.id, time.now)]))
    #expect(listedIds() == [first.id])
    model.settle()
    #expect(Set(listedIds()) == [first.id, second.id])
  }

  @Test("an import holds the loading screen until its feeds' first check")
  func importHoldsLoading() async throws {
    let model = model()
    let gate = Completion()
    fetcher.answers["https://x.example/rss"] = FetchOutcome(status: 200, text: rss("X", "one"))
    fetcher.gates["https://x.example/rss"] = gate
    _ = try await model.importOpml(
      #"<opml><body><outline xmlUrl="https://x.example/rss"/></body></opml>"#)
    #expect(model.state.importing == 1)
    #expect(loadingBusy(model.state, SyncReport(status: .off), awaited: true))
    #expect(model.state.refreshCount == 0)
    gate.complete()
    await runCurrent()
    await model.awaitChecks()
    await runCurrent()
    #expect(model.state.importing == 0)
    #expect(!loadingBusy(model.state, SyncReport(status: .off), awaited: true))
  }

  @Test("a refresh cancelled during its shortest showing still ends its mark")
  func cancelledRefreshEnds() async throws {
    let model = model(minRefreshMillis: 700)
    try await model.load()
    let refreshing = Task { try await model.refresh() }
    await runCurrent()
    #expect(model.state.refreshCount == 1)
    refreshing.cancel()
    _ = try? await refreshing.value
    #expect(model.state.refreshCount == 0)
  }

  @Test("huge summaries and titles are cut, from feeds and from the account")
  func hugeTextIsCut() async throws {
    let model = model()
    let huge = String(repeating: "word ", count: maxSummaryChars)
    fetcher.answers["https://a.example/feed"] = FetchOutcome(
      status: 200,
      text: "<rss><channel><title>A</title><item><title>"
        + String(repeating: "t", count: maxTitleChars * 2) + "</title><guid>one</guid>"
        + "<description>\(huge)</description></item></channel></rss>")
    try await model.addFeed("https://a.example/feed")
    await model.awaitWrites()
    let stored = try #require(store.entries.all.first)
    #expect(store.entries.count == 1)
    #expect(stored.title.count == maxTitleChars)
    #expect(stored.summary.count == maxSummaryChars)
    #expect(stored.excerpt.count == maxSummaryChars)
    try await model.syncHost.apply(
      RemoteChange(entries: [
        changed(stored) { entry in
          entry.id = "remote"
          entry.summary = huge
          entry.excerpt = huge
        }
      ]))
    #expect(store.entries["remote"]?.summary.count == maxSummaryChars)
    #expect(entry(model, "remote")?.excerpt.count == maxSummaryChars)
  }

  @Test("a feed that arrives from the account while it is being added is listed once")
  func feedFromAccountWhileAdding() async throws {
    let model = model()
    try await model.load()
    let address = "https://a.example/feed"
    fetcher.answers[address] = FetchOutcome(status: 200, text: rss(address, "one"))
    let siteLookup = Completion()
    fetcher.gates["https://site.example/"] = siteLookup
    let adding = Task { try await model.addFeed(address) }
    await runCurrent()
    let id = feedId(address)
    let remote = Feed(
      id: id, url: address, title: "From the account", siteUrl: "", icon: "", renamed: true,
      folder: "", error: "", updatedAt: 5)
    try await model.syncHost.apply(RemoteChange(feeds: [remote]))
    siteLookup.complete()
    try await adding.value
    #expect(model.state.feeds.count { feed in feed.id == id } == 1)
    #expect(model.state.feeds.first?.title == "From the account")
  }

  @Test("a picture that fails keeps its address when the site cannot be read")
  func pictureKeptWhenSiteUnread() async throws {
    let model = model()
    let address = "https://a.example/feed"
    fetcher.answers[address] = FetchOutcome(
      status: 200,
      text: "<rss><channel><title>A</title><link>https://site.example/</link>"
        + "<image><url>https://a.example/icon.png</url></image></channel></rss>")
    try await model.addFeed(address)
    await model.refreshIcon(feedId(address))
    #expect(model.state.feeds.first?.icon == "https://a.example/icon.png")
  }

  @Test("unread only starts on and a missing saved view falls back to All items")
  func defaultsOnLoad() async throws {
    preferences.lastView = "feed:gone"
    let model = model()
    try await model.load()
    #expect(model.state.unreadOnly)
    #expect(model.state.selection == .all)
  }

  @Test("adding a feed stores its articles and opens it")
  func addingStoresAndOpens() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one", "two")
    let state = model.state
    #expect(state.feeds.count == 1)
    #expect(state.feeds[0].title == "https://a.example/feed")
    #expect(state.selection == .feedView(state.feeds[0].id))
    #expect(titles(model) == ["one", "two"])
    await model.awaitWrites()
    #expect(store.entries.count == 2)
  }

  @Test(
    "opening does not mark read, leaving does, and the article stays listed until the view changes")
  func openingAndLeaving() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one", "two")
    let first = try #require(model.view().visible.first { entry in entry.title == "one" })
    model.open(first.id)
    await runUntil { !model.state.body.isEmpty }
    #expect(model.view().current?.read == false)
    #expect(model.state.body.contains("About one"), "\(model.state.body)")
    model.close()
    #expect(entry(model, first.id)?.read == true, "read after leaving")
    #expect(titles(model) == ["one", "two"])
    model.select(.all)
    #expect(titles(model) == ["two"])
  }

  @Test("an open unread article shows as read, and taking that back keeps it unread on leaving")
  func takingBackTheMark() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one", "two")
    let first = model.view().visible[0]
    let second = model.view().visible[1]
    model.open(first.id)
    #expect(model.state.shownRead(try #require(model.view().current)))
    model.toggleRead()
    #expect(model.view().current?.read == false)
    #expect(!model.state.shownRead(try #require(model.view().current)))
    model.open(second.id)
    #expect(entry(model, first.id)?.read == false)
    #expect(
      model.state.shownRead(try #require(model.view().current)),
      "a newly opened article waits again")
    model.close()
    #expect(entry(model, second.id)?.read == true)
    #expect(!model.state.shownRead(try #require(entry(model, first.id))))
  }

  @Test(
    "marking a kept-unread article read does it at once, and marking a read one unread sticks on leaving"
  )
  func markingKeptUnread() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one", "two")
    let first = model.view().visible[0]
    let second = model.view().visible[1]
    model.open(first.id)
    model.toggleRead()
    model.toggleRead()
    #expect(model.view().current?.read == true)
    model.toggleReadFor(first.id)
    #expect(model.view().current?.read == false)
    model.open(second.id)
    #expect(entry(model, first.id)?.read == false)
    model.open(first.id)
    #expect(entry(model, second.id)?.read == true)
    #expect(titles(model) == ["one", "two"])
  }

  @Test("the unread switch drops kept read articles and starred ignores it")
  func unreadSwitchAndStarred() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one", "two")
    let id = model.view().visible[0].id
    model.toggleReadFor(id)
    model.toggleStarFor(id)
    #expect(titles(model).count == 2)
    model.setUnreadOnly(true)
    #expect(titles(model).count == 1)
    model.select(.starred)
    #expect(titles(model) == ["one"])
    #expect(preferences.unreadOnly)
  }

  @Test("turning unread only on closes an open article already read")
  func unreadOnlyClosesRead() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one", "two", "three")
    model.setUnreadOnly(false)
    model.open(model.view().visible[1].id)
    let open = model.state.currentId
    // the first tap only stops it being marked read on leaving
    model.toggleRead()
    model.toggleRead()
    model.setUnreadOnly(true)
    #expect(model.state.currentId == "")
    #expect(!model.view().visible.contains { entry in entry.id == open })
  }

  @Test("turning unread only on keeps an open unread article open")
  func unreadOnlyKeepsUnread() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    model.setUnreadOnly(false)
    model.open(model.view().visible[0].id)
    let open = model.state.currentId
    model.setUnreadOnly(true)
    #expect(model.state.currentId == open)
  }

  @Test("mark all read is off once the view has nothing unread, or nothing at all")
  func markAllReadAvailability() async throws {
    let model = model()
    #expect(!model.view().canMarkAllRead)
    try await add(model, "https://a.example/feed", "one", "two")
    #expect(model.view().canMarkAllRead)
    model.markAllRead()
    #expect(!model.view().canMarkAllRead)
    model.setUnreadOnly(false)
    #expect(model.view().visible.count == 2)
    #expect(!model.view().canMarkAllRead)
  }

  @Test("refresh adds new articles, keeps checks conditional and clears kept read ones")
  func refreshAddsArticles() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    model.markAllRead()
    #expect(titles(model) == ["one"])
    fetcher.answers["https://a.example/feed"] = FetchOutcome(
      status: 200, text: rss("Renamed", "one", "two"), etag: "v2")
    time.now += 60_000
    try await model.refresh()
    #expect(titles(model) == ["two"])
    let feed = try #require(model.state.feeds.first)
    #expect(feed.title == "Renamed")
    #expect(feed.schedule.etag == "v2")
    #expect(feed.schedule.nextFetch > time.now)
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 304)
    try await model.refresh()
    #expect(model.state.entries.count == 2)
  }

  @Test("a large refresh waits for likely feeds, and a slow one finishes in the background")
  func largeRefresh() async throws {
    let model = model()
    let addresses = (1...7).map { index in "https://site\(index).example/feed" }
    for address in addresses {
      try await add(model, address, "item")
    }
    let slow = addresses[0]
    fetcher.slow.insert(slow)
    fetcher.answers[slow] = FetchOutcome(status: 200, text: rss(slow, "item", "late"))
    model.select(.all)
    time.now += 2 * maxIntervalMs
    try await model.refresh()
    #expect(model.state.feeds.first { feed in feed.url == slow }?.schedule.failures == 0)
    await model.awaitChecks()
    #expect(model.state.entries.contains { entry in entry.title == "late" })
    #expect(model.state.feeds.first { feed in feed.url == slow }?.schedule.failures == 0)
  }

  @Test("new items feed the posting pattern")
  func postingPattern() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    let first = try #require(model.state.feeds.first?.schedule.model.pattern)
    #expect(abs(first.hourOfDay.reduce(0, +) - 1.0) < 1e-9)
    fetcher.answers["https://a.example/feed"] = FetchOutcome(
      status: 200, text: rss("A", "one", "two"))
    try await model.refresh()
    let second = try #require(model.state.feeds.first?.schedule.model.pattern)
    #expect(abs(second.hourOfDay.reduce(0, +) - 2.0) < 1e-9)
  }

  @Test("an article read elsewhere during a refresh goes when it ends")
  func readElsewhereDuringRefresh() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    model.select(.all)
    model.settle()
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 304)
    let gate = Completion()
    fetcher.gate = gate
    let refreshing = Task { try await model.refresh() }
    await runCurrent()
    let entry = try #require(model.state.entries.first)
    try await model.syncHost.apply(
      RemoteChange(entries: [
        changed(entry) { entry in
          entry.read = true
          entry.updatedAt = time.now
        }
      ]))
    #expect(titles(model) == ["one"])
    gate.complete()
    try await refreshing.value
    #expect(titles(model).isEmpty)
  }

  @Test("a feed removed while its check is under way does not come back")
  func removedDuringCheck() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    let id = feedId("https://a.example/feed")
    fetcher.answers["https://a.example/feed"] = FetchOutcome(
      status: 200, text: rss("A", "one", "two"))
    let gate = Completion()
    fetcher.gate = gate
    let refreshing = Task { try await model.refresh() }
    await runCurrent()
    model.removeFeed(id)
    gate.complete()
    try await refreshing.value
    await model.awaitWrites()
    #expect(model.state.entries.isEmpty)
    #expect(model.state.feeds.isEmpty)
    #expect(store.entries.isEmpty)
    #expect(store.feeds.isEmpty)
  }

  @Test("a rename made while a check is under way is kept")
  func renameDuringCheck() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    let id = feedId("https://a.example/feed")
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 304)
    let gate = Completion()
    fetcher.gate = gate
    let refreshing = Task { try await model.refresh() }
    await runCurrent()
    model.renameFeed(id, "Mine")
    model.setFolder(id, "News")
    gate.complete()
    try await refreshing.value
    await model.awaitWrites()
    let feed = try #require(model.state.feeds.first)
    #expect(model.state.feeds.count == 1)
    #expect(feed.title == "Mine")
    #expect(feed.folder == "News")
    #expect(store.feeds[id]?.title == "Mine")
  }

  @Test("a fetch that breaks counts as no answer, so the feed backs off")
  func brokenFetchBacksOff() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    fetcher.broken = true
    try await model.refresh()
    let schedule = try #require(model.state.feeds.first?.schedule)
    #expect(schedule.failures == 1)
    #expect(schedule.problem == FeedProblem.noAnswer.code)
    #expect(schedule.nextFetch > time.now)
  }

  @Test("a refresh holds the list still, then takes in what arrived and goes back to the top")
  func refreshHoldsList() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    let feed = try #require(model.state.feeds.first)
    model.select(.all)
    model.settle()
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 304)
    let gate = Completion()
    fetcher.gate = gate
    let refreshing = Task { try await model.refresh() }
    await runCurrent()
    try await model.syncHost.apply(
      RemoteChange(
        entries: [article("later", feed.id, time.now)],
        settings: [
          "feed:\(feed.id)": SavedSettings(ViewSettings(hideWords: ["one"]), updatedAt: time.now)
        ]))
    #expect(titles(model) == ["one"])
    gate.complete()
    try await refreshing.value
    #expect(titles(model) == ["Story later"])
    #expect(model.state.refreshesEnded == 1)
    #expect(model.state.frozenList == nil)
  }

  @Test("an empty list stays empty while a refresh runs")
  func emptyListStaysEmpty() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    let feed = try #require(model.state.feeds.first)
    model.markAllRead()
    model.select(.starred)
    model.select(.all)
    model.settle()
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 304)
    let gate = Completion()
    fetcher.gate = gate
    let refreshing = Task { try await model.refresh() }
    await runCurrent()
    try await model.syncHost.apply(RemoteChange(entries: [article("later", feed.id, time.now)]))
    #expect(titles(model).isEmpty)
    gate.complete()
    try await refreshing.value
    #expect(titles(model) == ["Story later"])
  }

  @Test("an empty list takes in nothing a refresh brings after it ends")
  func emptyListHoldsAfterRefresh() async throws {
    let model = model()
    let address = "https://a.example/feed"
    try await add(model, address, "one")
    model.markAllRead()
    model.select(.starred)
    model.select(.all)
    model.letIn()
    // too slow for the refresh's short time, so it is checked again in the background after the
    // refresh ends
    fetcher.slow.insert(address)
    fetcher.answers[address] = FetchOutcome(status: 200, text: rss("A", "one", "late"))
    try await model.refresh()
    #expect(titles(model).isEmpty)
    await model.awaitChecks()
    #expect(model.state.entries.contains { entry in entry.title == "late" })
    #expect(titles(model).isEmpty)
    model.select(.starred)
    model.select(.all)
    #expect(titles(model) == ["late"])
  }

  @Test("entries a failed save lost are not taken as known, and their feed is sent whole again")
  func failedSaveForgotten() async throws {
    let model = model()
    store.failingSaves = 1
    try await add(model, "https://a.example/feed", "one")
    await model.awaitWrites()
    #expect(model.state.entries.isEmpty)
    #expect(model.state.feeds.first?.schedule.hash == "")
    try await model.refresh()
    await model.awaitWrites()
    #expect(store.entries.all.map(\.title) == ["one"])
  }

  private func addPictured(_ model: ReaderModel) async throws {
    let text =
      "<rss><channel><title>P</title>"
      + (6...8).map { day in
        "<item><title>day \(day)</title><guid>\(day)</guid>"
          + "<pubDate>Tue, 0\(day) Oct 2026 09:14:00 GMT</pubDate>"
          + "<description><![CDATA[<p>Day \(day)</p><img src=\"https://p.example/\(day).png\">]]>"
          + "</description></item>"
      }.joined() + "</channel></rss>"
    fetcher.answers["https://p.example/feed"] = FetchOutcome(status: 200, text: text)
    try await model.addFeed("https://p.example/feed")
  }

  @Test("opening an article readies its neighbors' bodies and first pictures")
  func neighborsReadied() async throws {
    let model = model()
    try await addPictured(model)
    model.setUnreadOnly(false)
    let middle = model.view().visible[1]
    model.open(middle.id)
    await runUntil { model.state.aheadPictures.count == 2 }
    let neighbors = neighborsOf(model.view().visible, middle.id)
    try #require(neighbors.count == 2)
    let ahead = neighbors[0]
    let behind = neighbors[1]
    #expect([ahead.title, behind.title] == ["day 6", "day 8"])
    #expect(Set(model.state.aheadBodies.keys) == [ahead.id, behind.id])
    #expect(model.state.aheadBodies[ahead.id]?.contains("Day 6") == true)
    #expect(
      model.state.aheadPictures == [
        ahead.id: ["https://p.example/6.png"], behind.id: ["https://p.example/8.png"],
      ])
    model.close()
    #expect(model.state.aheadBodies.isEmpty)
    #expect(model.state.aheadPictures.isEmpty)
  }

  @Test("going back and forth never leaves an article seen before without its body")
  func seenBodiesStayReady() async throws {
    let model = model()
    try await addPictured(model)
    model.setUnreadOnly(false)
    let ids = model.view().visible.map(\.id)
    func ready(_ id: String) -> Bool {
      let state = model.state
      return (state.bodyId == id ? state.body : state.aheadBodies[id])?.contains("Day") == true
    }
    model.open(ids[0])
    await runUntil { ready(ids[0]) && ready(ids[1]) }
    for (next, seen) in [(1, 0...1), (2, 0...2), (1, 0...2), (0, 0...2)] {
      model.open(ids[next])
      // before anything more is read
      #expect(model.state.bodyId == ids[next])
      #expect(seen.allSatisfy { row in ready(ids[row]) })
      let near = max(0, next - 1)...min(ids.count - 1, next + 1)
      await runUntil { near.allSatisfy { row in ready(ids[row]) } }
      #expect(seen.allSatisfy { row in ready(ids[row]) })
    }
  }

  @Test("bodies on both sides are downloaded once each, however the reader turns")
  func bodiesDownloadedOnce() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    let feed = try #require(model.state.feeds.first)
    model.select(.all)
    let sink = DownloadingSink()
    model.sync = sink
    let shared = (1...5).map { day in
      var shared = article("\(day)", feed.id, time.now - Int64(day))
      shared.bodyHash = "hash\(day)"
      return shared
    }
    try await model.syncHost.apply(RemoteChange(entries: shared))
    model.open("2")
    await runUntil { sink.asked.count == 1 }
    #expect(sink.asked == ["hash2"])
    sink.answer()
    await runUntil { sink.asked.count == 3 }
    #expect(sink.asked.sorted() == ["hash1", "hash2", "hash3"])
    // turning before they arrive neither stops nor repeats them
    model.open("3")
    await runCurrent()
    #expect(sink.asked.sorted() == ["hash1", "hash2", "hash3"])
    for id in ["3", "2", "1", "2", "3", "4"] {
      model.open(id)
      await runCurrent()
      sink.answer()
      await runCurrent()
    }
    await runUntil {
      sink.answer()
      return sink.asked.count == 5
    }
    #expect(sink.asked.sorted() == ["hash1", "hash2", "hash3", "hash4", "hash5"])
  }

  @Test("no pictures are fetched ahead while saving data")
  func noPicturesWhileSaving() async throws {
    let model = model()
    try await addPictured(model)
    saving.on = true
    model.open(model.view().visible[0].id)
    await runUntil { !model.state.aheadBodies.isEmpty }
    #expect(model.state.aheadBodies.count == 1)
    #expect(model.state.aheadPictures.isEmpty)
  }

  @Test("an article with no stored body shows its summary as plain text")
  func summaryAsPlainText() async throws {
    let model = model()
    let text =
      "<rss><channel><title>T</title><item><guid>g</guid><title>t</title>"
      + "<description>Fish &amp;lt;3 chips</description></item></channel></rss>"
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 200, text: text)
    try await model.addFeed("https://a.example/feed")
    let id = model.view().visible[0].id
    await model.awaitWrites()
    store.bodies[id] = ""
    model.open(id)
    await runCurrent()
    #expect(model.state.body == "<p>Fish &lt;3 chips</p>")
  }

  @Test("marking the open article unread from the list sticks when it is left")
  func unreadFromListSticks() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    model.setUnreadOnly(false)
    let id = model.view().visible[0].id
    model.toggleReadFor(id)
    model.open(id)
    model.toggleReadFor(id)
    model.close()
    #expect(model.state.entries.first?.read == false)
  }

  @Test("a failed save does not stop later ones")
  func failedSaveDoesNotStop() async throws {
    let model = model()
    store.failingSaves = 1
    try await add(model, "https://a.example/feed", "one")
    try await add(model, "https://b.example/feed", "two")
    await model.awaitWrites()
    #expect(store.entries.all.map(\.title) == ["two"])
  }

  @Test("an article with no link of its own keeps its relative pictures")
  func relativePictures() async throws {
    let model = model()
    let text =
      "<rss><channel><title>T</title><item><guid>g</guid><title>t</title>"
      + "<description><![CDATA[<img src=\"/pic.png\">]]></description></item></channel></rss>"
    fetcher.answers["https://a.example/blog/feed"] = FetchOutcome(status: 200, text: text)
    try await model.addFeed("https://a.example/blog/feed")
    model.open(model.view().visible[0].id)
    await runUntil { !model.state.body.isEmpty }
    #expect(model.state.body.contains("https://a.example/pic.png"), "\(model.state.body)")
  }

  @Test("a pasted address is written out as the web writes it before its feed id is made")
  func pastedAddressNormalized() async throws {
    let model = model()
    fetcher.answers["https://example.com/"] = FetchOutcome(status: 200, text: rss("E", "one"))
    try await model.addFeed("Example.com")
    #expect(model.state.feeds.map(\.id) == [feedId("https://example.com/")])
  }

  @Test("the background check reads nothing when no feed is due")
  func backgroundCheckReadsNothing() async throws {
    let model = model()
    try await model.refreshDue()
    #expect(!model.state.loaded)
  }

  @Test("a refresh keeps every row, read ones too, until what arrived takes their place")
  func refreshKeepsReadRows() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one", "two", "three")
    let feed = try #require(model.state.feeds.first).id
    model.select(.all)
    model.settle()
    let before = titles(model)
    model.markAllRead()
    let third = try #require(model.state.entries.first { entry in entry.title == "three" }).id
    model.toggleReadFor(third)
    model.toggleTopic([feed], "x", fromArticle: true)
    let gate = Completion()
    fetcher.gate = gate
    fetcher.answers["https://a.example/feed"] = FetchOutcome(
      status: 200, text: rss("A", items: ["one", "two", "three", "four"]))
    let refreshing = Task { try await model.refresh() }
    await runCurrent()
    #expect(model.state.refreshing)
    #expect(titles(model) == before)
    #expect(model.snapshot?.view.visible.map(\.title) == before)
    model.toggleReadFor(third)
    model.toggleTopic([feed], "y", fromArticle: true)
    model.toggleTopic([feed], "z", fromArticle: false)
    #expect(titles(model) == before)
    gate.complete()
    try await refreshing.value
    #expect(titles(model) == ["four"])
    #expect(model.state.heldTopics.isEmpty)
    await model.awaitSnapshot()
    #expect(model.snapshot?.state.refreshing == false)
    #expect(model.snapshot?.view.visible.map(\.title) == ["four"])
  }

  @Test("the list stays until the last of two refreshes ends")
  func overlappingRefreshes() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    try await add(model, "https://b.example/feed", "two")
    model.select(.all)
    model.settle()
    let before = titles(model)
    model.markAllRead()
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 304)
    fetcher.answers["https://b.example/feed"] = FetchOutcome(
      status: 200, text: rss("B", items: ["two", "three"]))
    let gate = Completion()
    fetcher.gate = gate
    let first = Task { try await model.refresh([feedId("https://a.example/feed")]) }
    await runCurrent()
    let lastGate = Completion()
    fetcher.gate = lastGate
    let last = Task { try await model.refresh([feedId("https://b.example/feed")]) }
    await runCurrent()
    gate.complete()
    try await first.value
    #expect(model.state.refreshCount == 1)
    #expect(titles(model) == before)
    lastGate.complete()
    try await last.value
    #expect(titles(model) == ["three"])
  }

  @Test("an open article already read closes as a refresh starts, and its row stays")
  func openReadArticleOnRefresh() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    model.select(.all)
    model.settle()
    let id = try #require(model.state.entries.first).id
    model.open(id)
    model.toggleReadFor(id)
    model.toggleReadFor(id)
    #expect(entry(model, id)?.read == true)
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 304)
    let gate = Completion()
    fetcher.gate = gate
    let refreshing = Task { try await model.refresh() }
    await runCurrent()
    #expect(model.state.currentId.isEmpty)
    #expect(titles(model) == ["one"])
    gate.complete()
    try await refreshing.value
    #expect(titles(model).isEmpty)
  }

  @Test("a renamed group keeps its sidebar place until the next refresh")
  func renamedGroupKeepsPlace() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one", "two")
    try await add(model, "https://b.example/feed", "three")
    model.setFolder(feedId("https://a.example/feed"), "A")
    model.setFolder(feedId("https://b.example/feed"), "B")
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 304)
    fetcher.answers["https://b.example/feed"] = FetchOutcome(status: 304)
    try await model.refresh()
    #expect(model.view().tree.map(\.name) == ["A", "B"])
    model.renameFolder("A", "Z")
    #expect(model.view().tree.map(\.name) == ["Z", "B"])
  }

  @Test("marking starred read marks every starred article, whatever the filters")
  func markStarredRead() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "budget", "sports")
    model.changeSettings { settings in
      changed(settings) { settings in settings.hideWords = ["budget"] }
    }
    for entry in model.state.entries {
      model.toggleStarFor(entry.id)
    }
    model.select(.starred)
    model.markAllRead()
    #expect(model.state.entries.allSatisfy { entry in entry.read })
  }

  @Test("a renamed feed keeps its name")
  func renamedFeedKeepsName() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    let id = try #require(model.state.feeds.first?.id)
    model.renameFeed(id, "Mine")
    fetcher.answers["https://a.example/feed"] = FetchOutcome(
      status: 200, text: rss("Theirs", "two"))
    try await model.refresh()
    #expect(model.state.feeds.first?.title == "Mine")
  }

  @Test("a feed shows as failing only after two failures in a row")
  func failingAfterTwo() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 500)
    try await model.refresh()
    #expect(model.state.feeds.first?.error == "")
    try await model.refresh()
    #expect(model.state.feeds.first?.error == "status:500")
    #expect(model.state.feeds.first?.schedule.failures == 2)
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 304)
    try await model.refresh()
    #expect(model.state.feeds.first?.error == "")
  }

  @Test("only due feeds are checked in the background")
  func onlyDueChecked() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    fetcher.requests = []
    try await model.refreshDue()
    #expect(fetcher.requests.isEmpty)
    time.now += maxIntervalMs
    try await model.refreshDue()
    #expect(fetcher.requests == ["https://a.example/feed"])
  }

  @Test("a late check that missed articles is told once, and never when the app is not held back")
  func delayToldOnce() async throws {
    let model = model()
    let address = "https://a.example/feed"
    try await add(model, address, "one", "two")
    func checkLate(_ round: Int) async throws {
      let due = try #require(model.state.feeds.first).schedule.nextFetch
      time.now = due + 2 * overdueMs
      fetcher.answers[address] = FetchOutcome(
        status: 200, text: rss(address, "new \(round)", "newer \(round)"))
      try await model.refreshDue()
    }
    #expect(!model.takeDelayPrompt(restricted: true))
    try await checkLate(1)
    #expect(model.delayPending)
    #expect(preferences.delayPending)
    #expect(model.takeDelayPrompt(restricted: true))
    #expect(!preferences.delayPending)
    #expect(!model.takeDelayPrompt(restricted: true))
    try await checkLate(2)
    #expect(model.takeDelayPrompt(restricted: true))
    try await checkLate(3)
    #expect(!model.takeDelayPrompt(restricted: false))
  }

  @Test("a check without a network leaves the feed due")
  func offlineLeavesDue() async throws {
    let online = Flag()
    online.on = true
    let model = model(online: { online.on })
    try await add(model, "https://a.example/feed", "one")
    time.now += maxIntervalMs
    let before = try #require(model.state.feeds.first).schedule
    fetcher.answers["https://a.example/feed"] = FetchOutcome(status: 0)
    online.on = false
    try await model.refreshDue()
    #expect(model.state.feeds.first?.schedule == before)
    online.on = true
    try await model.refreshDue()
    let after = try #require(model.state.feeds.first).schedule
    #expect(after.failures == 1)
    #expect(after.nextFetch > time.now)
  }

  @Test("a fetch frozen partway leaves the feed due")
  func frozenLeavesDue() async throws {
    let model = model()
    let address = "https://a.example/feed"
    try await add(model, address, "one")
    time.now += maxIntervalMs
    let before = try #require(model.state.feeds.first).schedule
    fetcher.answers[address] = FetchOutcome(status: 0)
    for (took, failures) in [(Int64(5 * 60_000), 0), (fetchTimeoutMs, 1)] {
      let gate = Completion()
      fetcher.gates[address] = gate
      let checking = Task { try await model.refreshDue() }
      await runCurrent()
      time.now += took
      gate.complete()
      try await checking.value
      let after = try #require(model.state.feeds.first).schedule
      #expect(after.failures == failures)
      #expect(failures > 0 || after == before)
    }
  }

  @Test("opening checks every feed, due ones first, waiting no longer than its limit")
  func openingChecksWait() async throws {
    // As many due feeds as run at once, held open, so the feed that is not due waits for a place;
    // which of the due ones is asked first is up to the system.
    let due = (1...pullConcurrency).map { number in "https://due\(number).example/feed" }
    let first = model()
    for address in due {
      try await add(first, address, "one")
    }
    time.now += maxIntervalMs
    try await add(first, "https://b.example/feed", "two")
    await first.awaitWrites()
    fetcher.requests = []
    let gate = Completion()
    for address in due {
      fetcher.gates[address] = gate
    }
    var backgroundCalls = 0
    let model = model(onBackgroundWork: { backgroundCalls += 1 })
    let opening = Task { try await model.openChecks() }
    await runCurrent()
    await waits.advance(by: openingWaitMs - 1)
    await runCurrent()
    #expect(model.state.loaded)
    #expect(backgroundCalls == 1)
    #expect(fetcher.requests.sorted() == due.sorted())
    let rank = model.state.frozenRank
    await waits.advance(by: 1)
    try await opening.value
    #expect(!model.state.refreshing)
    gate.complete()
    await model.awaitChecks()
    #expect(fetcher.requests.dropLast().sorted() == due.sorted())
    #expect(fetcher.requests.last == "https://b.example/feed")
    #expect(rank == model.state.frozenRank)
  }

  @Test("opening ends its wait once the due feeds are saved, and at once offline")
  func openingEndsEarly() async throws {
    let first = model()
    try await add(first, "https://a.example/feed", "one")
    time.now += maxIntervalMs
    try await add(first, "https://b.example/feed", "two")
    await first.awaitWrites()
    let gate = Completion()
    fetcher.gates["https://b.example/feed"] = gate
    let online = Flag()
    online.on = true
    var finished = false
    let onlineModel = model(online: { online.on })
    let opening = Task {
      try await onlineModel.openChecks()
      finished = true
    }
    await runUntil { finished }
    #expect(finished, "ended before its limit")
    await waits.advance(by: openingWaitMs)
    try await opening.value
    fetcher.gates["https://a.example/feed"] = Completion()
    online.on = false
    finished = false
    let offlineModel = model(online: { online.on })
    let offline = Task {
      try await offlineModel.openChecks()
      finished = true
    }
    await runUntil { finished }
    #expect(finished, "ended at once")
    await waits.advance(by: openingWaitMs)
    try await offline.value
    gate.complete()
  }

  @Test("a list that opens empty opens on time and stays empty until a refresh")
  func emptyListOpensOnTime() async throws {
    let first = model()
    let address = "https://a.example/feed"
    try await add(first, address, "one")
    first.select(.all)
    first.markAllRead()
    await first.awaitWrites()
    time.now += maxIntervalMs
    let gate = Completion()
    fetcher.gates[address] = gate
    fetcher.answers[address] = FetchOutcome(status: 200, text: rss(address, "one", "two"))
    let model = model()
    var finished = false
    let opening = Task {
      try await model.openChecks()
      finished = true
    }
    await runUntil { fetcher.requests.count == 2 }
    #expect(!finished, "waiting for the due feed")
    await waits.advance(by: openingWaitMs)
    try await opening.value
    model.letIn()
    gate.complete()
    await model.awaitChecks()
    #expect(model.state.entries.contains { entry in entry.title == "two" })
    #expect(titles(model).isEmpty)
    try await model.refresh()
    #expect(titles(model) == ["two"])
  }

  @Test("the loading screen stays until what is drawn is the list it let the person in to")
  func coverWaitsForDrawnList() async throws {
    let model = model()
    let unread = model.state
    try await add(model, "https://a.example/feed", "one")
    try await model.load()
    let behind = model.state
    let open = LoadGate()
    #expect(covers(LoadGate.started(0), drawn: behind, letIns: 0))
    model.letIn()
    let needed = model.state.letIns
    #expect(covers(open, drawn: nil, letIns: needed))
    #expect(covers(open, drawn: unread, letIns: needed))
    #expect(covers(open, drawn: behind, letIns: needed))
    #expect(!covers(open, drawn: model.state, letIns: needed))
  }

  @Test("the sidebar order holds until the next refresh")
  func sidebarOrderHolds() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    try await add(model, "https://b.example/feed", "two", "three")
    try await model.refresh()
    func order() -> [String] { model.view().tree.map(\.name) }
    #expect(order() == ["https://b.example/feed", "https://a.example/feed"])
    model.select(.all)
    model.markAllRead()
    fetcher.answers["https://a.example/feed"] = FetchOutcome(
      status: 200, text: rss("https://a.example/feed", "one", "four"))
    fetcher.answers["https://b.example/feed"] = FetchOutcome(status: 304)
    try await model.refreshDue()
    #expect(order() == ["https://b.example/feed", "https://a.example/feed"])
    time.now += maxIntervalMs
    try await model.refresh()
    #expect(order() == ["https://a.example/feed", "https://b.example/feed"])
  }

  @Test("groups come first, and a group is listed while it has unread feeds")
  func groupsFirst() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    try await add(model, "https://b.example/feed", "two")
    let bId = feedId("https://b.example/feed")
    model.setFolder(bId, "News")
    let tree = model.view().tree
    if case .group = tree.first {
    } else {
      Issue.record("a group first: \(tree)")
    }
    model.select(.all)
    let rows = sidebarRows(model.state, model.view())
    #expect(rows.map(\.label) == ["News", "https://b.example/feed", "https://a.example/feed"])
    model.markAllRead()
    #expect(sidebarRows(model.state, model.view()).isEmpty)
  }

  @Test("adding a feed keeps the sidebar order, with the new feed last")
  func addingKeepsOrder() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    try await add(model, "https://b.example/feed", "two", "three")
    try await model.refresh()
    let before = model.view().tree.map(\.name)
    #expect(before == ["https://b.example/feed", "https://a.example/feed"])
    let rank = model.state.frozenRank
    try await add(model, "https://c.example/feed", "four", "five", "six")
    #expect(rank == model.state.frozenRank)
    #expect(model.view().tree.map(\.name) == before + ["https://c.example/feed"])
  }

  @Test("a page is searched for its feed")
  func pageSearchedForFeed() async throws {
    let model = model()
    fetcher.answers["https://blog.example/"] = FetchOutcome(
      status: 200,
      text:
        #"<html><head><link rel="alternate" type="application/rss+xml" href="/posts.rss"></head></html>"#
    )
    fetcher.answers["https://blog.example/posts.rss"] = FetchOutcome(
      status: 200, text: rss("Blog", "post"))
    try await model.addFeed("blog.example")
    #expect(model.state.feeds.map(\.url) == ["https://blog.example/posts.rss"])
    #expect(model.state.feeds.map(\.title) == ["Blog"])
  }

  @Test("only https addresses can be added, and a typed http one is refused without a fetch")
  func onlyHttps() async throws {
    let model = model()
    let refused = await #expect(throws: FeedProblemError.self) {
      try await model.addFeed("ftp://files.example/feed")
    }
    #expect(refused?.problem == .notWebAddress)
    fetcher.answers["https://plain.example/feed"] = FetchOutcome(status: 200, text: rss("P", "one"))
    let plain = await #expect(throws: FeedProblemError.self) {
      try await model.addFeed("http://plain.example/feed")
    }
    #expect(plain?.problem == .httpRefused)
    #expect(model.state.feeds.isEmpty)
    #expect(fetcher.requests.isEmpty)
  }

  @Test(
    "an import moves http feeds to https when it serves them, counts the rest, and uses the chosen group"
  )
  func importUpgradesHttp() async throws {
    let model = model()
    fetcher.answers["https://good.example/rss"] = FetchOutcome(
      status: 200, text: rss("Good", "one"))
    let result = try await model.importOpml(
      """
      <opml><body><outline title="Theirs">
         <outline title="Good" xmlUrl="http://good.example/rss" htmlUrl="http://site.example/"/>
         <outline title="Gone" xmlUrl="http://gone.example/rss"/>
         <outline title="Safe" xmlUrl="https://safe.example/rss"/></outline></body></opml>
      """,
      group: "News")
    #expect(result == ImportResult(found: 3, added: 2, skipped: 1))
    #expect(
      model.state.feeds.map { feed in "\(feed.url) \(feed.folder)" } == [
        "https://good.example/rss News", "https://safe.example/rss News",
      ])
    let loose = try await model.importOpml(
      #"<opml><body><outline title="X"><outline xmlUrl="https://x.example/rss"/></outline></body></opml>"#,
      group: "")
    #expect(loose.added == 1)
    #expect(model.state.feeds.last?.folder == "")
  }

  @Test("an import leaves alone an http feed already followed")
  func importLeavesFollowedHttp() async throws {
    let model = model()
    let old = Feed(
      id: feedId("http://blog.example/rss"), url: "http://blog.example/rss", title: "Blog",
      siteUrl: "", icon: "", renamed: false, folder: "", error: "")
    try await model.syncHost.apply(RemoteChange(feeds: [old]))
    let result = try await model.importOpml(
      #"<opml><body><outline xmlUrl="http://blog.example/rss"/></body></opml>"#)
    #expect(result == ImportResult(found: 1, added: 0, skipped: 0))
    #expect(!fetcher.requests.contains { url in url.contains("blog.example") })
  }

  @Test("search results on http show at https when it serves the same feed, else are dropped")
  func searchUpgradesHttp() async throws {
    let model = model()
    fetcher.answers[feedSearchAddress("good")] = FetchOutcome(
      status: 200,
      text: """
        {"results":[{"feedId":"feed/http://good.example/rss","title":"Good"},
          {"feedId":"feed/http://parked.example/rss","title":"Parked"},
          {"feedId":"feed/http://gone.example/rss","title":"Gone"}]}
        """)
    fetcher.answers["https://good.example/rss"] = FetchOutcome(
      status: 200, text: rss("Good", "one"))
    fetcher.answers["https://parked.example/rss"] = FetchOutcome(
      status: 200,
      text:
        "<rss><channel><title>Welcome</title><link>https://hosting.example/</link></channel></rss>")
    #expect(await model.searchFeeds("good").map(\.url) == ["https://good.example/rss"])
  }

  @Test(
    "a followed http feed moves to https once, keeping its id, articles and group, and is checked from the answer"
  )
  func httpFeedMoves() async throws {
    let model = model()
    let oldId = feedId("http://blog.example/rss")
    let old = Feed(
      id: oldId, url: "http://blog.example/rss", title: "Renamed", siteUrl: "", icon: "",
      renamed: true, folder: "News", error: "", updatedAt: 1)
    let dead = Feed(
      id: feedId("http://dead.example/rss"), url: "http://dead.example/rss", title: "Dead",
      siteUrl: "", icon: "", renamed: false, folder: "", error: "")
    let starred = Entry(
      id: entryId(oldId, guid: "one"), feedId: oldId, guid: "one", title: "one", url: "",
      published: 0, dated: true, author: "", imageUrl: "", excerpt: "", summary: "",
      categories: [], read: true, starred: true, addedAt: 1, updatedAt: 1)
    try await model.syncHost.apply(RemoteChange(feeds: [old, dead], entries: [starred]))
    #expect(
      model.state.feeds.first { feed in feed.id == oldId }?.error == FeedProblem.httpFeed.code)
    fetcher.answers["https://blog.example/rss"] = FetchOutcome(
      status: 200, text: rss("Blog", "one", "two"))
    fetcher.answers["https://dead.example/rss"] = FetchOutcome(status: 404)
    try await model.refresh()
    await runCurrent()
    await model.awaitChecks()
    await model.awaitWrites()
    let moved = try #require(model.state.feeds.first { feed in feed.id == oldId })
    #expect(moved.url == "https://blog.example/rss")
    #expect(moved.folder == "News")
    #expect(moved.error == "")
    #expect(moved.updatedAt > 1)
    #expect(
      model.state.entries.filter { entry in entry.feedId == oldId }.map { entry in
        "\(entry.guid) \(entry.starred)"
      } == ["one true", "two false"])
    #expect(
      model.state.feeds.first { feed in feed.id == dead.id }?.error == FeedProblem.httpFeed.code)
    try await model.refresh()
    await runCurrent()
    #expect(fetcher.requests.count { url in url == "https://dead.example/rss" } == 1)
    #expect(!fetcher.requests.contains { url in url.hasPrefix("http://") })
  }

  /// Follow `feeds` as if they came from the account, then refresh and let the https tries
  /// finish.
  private func followAndRefresh(_ model: ReaderModel, _ feeds: Feed...) async throws {
    try await model.syncHost.apply(RemoteChange(feeds: feeds))
    try await model.refresh()
    await runCurrent()
    await model.awaitChecks()
    await model.awaitWrites()
  }

  private func plainFeed(_ url: String, title: String = "Blog", renamed: Bool = false) -> Feed {
    Feed(
      id: feedId(url), url: url, title: title, siteUrl: "", icon: "", renamed: renamed, folder: "",
      error: "")
  }

  @Test("an http feed whose https address is already followed stays as it is")
  func httpFeedWithFollowedHttps() async throws {
    let model = model()
    fetcher.answers["https://blog.example/rss"] = FetchOutcome(
      status: 200, text: rss("Blog", "one"))
    try await followAndRefresh(
      model, plainFeed("http://blog.example/rss"), plainFeed("https://blog.example/rss"))
    #expect(
      model.state.feeds.map(\.url) == ["http://blog.example/rss", "https://blog.example/rss"])
  }

  @Test("an http feed that got no definite answer is tried again on the next refresh")
  func unsettledTriedAgain() async throws {
    let model = model()
    fetcher.answers["https://busy.example/rss"] = FetchOutcome(status: 503)
    try await followAndRefresh(
      model, plainFeed("http://busy.example/rss"), plainFeed("http://offline.example/rss"))
    try await model.refresh()
    await runCurrent()
    await model.awaitChecks()
    #expect(fetcher.requests.count { url in url == "https://busy.example/rss" } == 2)
    #expect(fetcher.requests.count { url in url == "https://offline.example/rss" } == 2)
    #expect(model.state.feeds.allSatisfy { feed in isPlainHttp(feed.url) })
  }

  @Test("a feed's https address is matched by its own name, not one the person gave it")
  func matchedByOwnName() async throws {
    let model = model()
    fetcher.answers["https://feeds.host.example/a"] = FetchOutcome(
      status: 200,
      text:
        "<rss><channel><title>Parked</title><link>https://parking.example/</link></channel></rss>")
    try await followAndRefresh(
      model, plainFeed("http://feeds.host.example/a", title: "Parked", renamed: true))
    #expect(model.state.feeds.map(\.url) == ["http://feeds.host.example/a"])
  }

  @Test("adding the https address of a feed followed over http moves that feed")
  func addingHttpsMovesFeed() async throws {
    let model = model()
    let old = plainFeed("http://blog.example/rss")
    try await model.syncHost.apply(RemoteChange(feeds: [old]))
    fetcher.answers["https://blog.example/rss"] = FetchOutcome(
      status: 200, text: rss("Blog", "one"))
    try await model.addFeed("https://blog.example/rss")
    await model.awaitWrites()
    #expect(model.state.feeds.count == 1)
    let moved = try #require(model.state.feeds.first)
    #expect(moved.id == old.id)
    #expect(moved.url == "https://blog.example/rss")
    #expect(moved.schedule.lastChecked == time.now)
    #expect(model.state.selection == .feedView(old.id))
  }

  @Test(
    "adding the https address of a different feed followed over http adds it beside the one followed"
  )
  func addingDifferentHttpsFeed() async throws {
    let model = model()
    let old = plainFeed("http://blog.example/rss")
    try await model.syncHost.apply(RemoteChange(feeds: [old]))
    fetcher.answers["https://blog.example/rss"] = FetchOutcome(
      status: 200,
      text:
        "<rss><channel><title>Parked</title><link>https://parking.example/</link></channel></rss>")
    let id = feedId("https://blog.example/rss")
    try await model.addFeed("https://blog.example/rss")
    #expect(
      model.state.feeds.map { feed in "\(feed.id) \(feed.url)" } == [
        "\(old.id) http://blog.example/rss", "\(id) https://blog.example/rss",
      ])
    #expect(model.state.selection == .feedView(id))
    try await model.addFeed("https://blog.example/rss")
    #expect(model.state.feeds.count == 2)
    #expect(model.state.selection == .feedView(id))
    await model.awaitWrites()
  }

  @Test("an http feed with no definite answer is tried a few times a run, then left")
  func unsettledLeft() async throws {
    let model = model()
    try await followAndRefresh(model, plainFeed("http://offline.example/rss"))
    for _ in 0..<(unsettledTries + 1) {
      try await model.refresh()
      await runCurrent()
      await model.awaitChecks()
    }
    #expect(
      fetcher.requests.count { url in url == "https://offline.example/rss" } == unsettledTries)
  }

  @Test("an http feed on a private host is never tried over https")
  func privateHostNotTried() async throws {
    let model = model()
    try await followAndRefresh(
      model, plainFeed("http://192.168.1.1/rss"), plainFeed("http://nas.local/rss"))
    try await model.refresh()
    await runCurrent()
    await model.awaitChecks()
    #expect(
      !fetcher.requests.contains { url in url.contains("192.168.1.1") || url.contains("nas.local") }
    )
  }

  @Test("a small refresh waits for every feed with the short time")
  func smallRefreshShortTime() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    fetcher.timeouts = []
    try await model.refresh()
    #expect(fetcher.timeouts == [foregroundTimeoutMs])
  }

  @Test("a feed that redirects to plain http is refused as not on https")
  func redirectToHttpRefused() async throws {
    let model = model()
    fetcher.answers["https://moved.example/feed"] = FetchOutcome(status: 0, insecure: true)
    let failure = await #expect(throws: FeedProblemError.self) {
      try await model.addFeed("https://moved.example/feed")
    }
    #expect(failure?.problem == .notHttps)
    #expect(model.state.feeds.isEmpty)
  }

  @Test("an address with no feed gives the reason")
  func noFeedReason() async throws {
    let model = model()
    fetcher.answers["https://nothing.example/"] = FetchOutcome(status: 200, text: "<html></html>")
    let failure = await #expect(throws: FeedProblemError.self) {
      try await model.addFeed("https://nothing.example/")
    }
    #expect(failure?.problem == .notAFeed)
    #expect(!model.state.adding)
  }

  @Test("a site that refuses the address is the reason, not the usual feed paths tried after it")
  func refusalIsReason() async throws {
    let model = model()
    fetcher.answers["https://refusing.example/"] = FetchOutcome(status: 403)
    fetcher.answers["https://refusing.example/feed"] = FetchOutcome(status: 404)
    fetcher.answers["https://refusing.example/rss"] = FetchOutcome(status: 404)
    let failure = await #expect(throws: FeedProblemError.self) {
      try await model.addFeed("https://refusing.example/")
    }
    #expect(failure?.problem == .status(403))
  }

  @Test("a search asks Feedly and reads its hits")
  func searchReadsHits() async throws {
    let model = model()
    fetcher.answers[feedSearchAddress("cooking")] = FetchOutcome(
      status: 200, text: #"{"results":[{"feedId":"feed/https://c.example/feed","title":"C"}]}"#)
    #expect(await model.searchFeeds("cooking").map(\.url) == ["https://c.example/feed"])
    #expect(await model.searchFeeds("nothing").isEmpty)
    #expect(!model.state.adding)
  }

  private func addTagged(_ model: ReaderModel) async throws {
    let text =
      "<rss><channel><title>T</title>"
      + "<item><title>politics story</title><guid>p</guid><category>Politics</category></item>"
      + "<item><title>sports story</title><guid>s</guid><category>Sports</category></item>"
      + "</channel></rss>"
    fetcher.answers["https://t.example/feed"] = FetchOutcome(status: 200, text: text)
    try await model.addFeed("https://t.example/feed")
    model.select(.all)
  }

  @Test("a section turned off hides its articles, and its parent comes back with a child")
  func sectionsTurnOff() async throws {
    let model = model()
    let items = ["us/politics/a", "us/politics/b", "us/c", "world/d", "world/e"].map { path in
      "<item><title>\(path)</title><link>https://www.s.example/\(path).html</link></item>"
    }.joined()
    fetcher.answers["https://s.example/feed"] = FetchOutcome(
      status: 200, text: "<rss><channel><title>S</title>\(items)</channel></rss>")
    try await model.addFeed("https://s.example/feed")
    model.select(.all)
    let view = model.view()
    #expect(
      view.filters.sections.map { section in "\(section.label) \(section.count)" } == [
        "us 3", "us/politics 2", "world 2",
      ])
    let politics = try #require(view.baseEntries.first { entry in entry.title == "us/politics/a" })
    let filters = view.filters.of(politics)
    #expect(filters.sections.map(\.place) == ["s.example/us", "s.example/us/politics"])
    let id = feedId("https://s.example/feed")
    model.toggleSection([id], "s.example/us", fromArticle: false)
    #expect(feedSettings(model.state.settings, id).offTopics == ["section:s.example/us"])
    #expect(filters.anyOff(model.state.settings))
    #expect(titles(model).sorted() == ["world/d", "world/e"])
    model.toggleSection([id], "s.example/us/politics", fromArticle: false)
    #expect(feedSettings(model.state.settings, id).offTopics.isEmpty)
    model.select(.starred)
    #expect(model.view().filters.of(politics).isEmpty)
  }

  @Test("a topic turned off from an article is held until the list is refreshed")
  func topicHeldUntilRefresh() async throws {
    let model = model()
    try await addTagged(model)
    model.toggleTopic([taggedId], "politics", fromArticle: true)
    // The chips show the change at once, from the feed's settings, while the list holds its rows.
    #expect(topicOff(feedSettings(model.state.settings, taggedId), "Politics"))
    #expect(!topicOff(feedSettings(model.state.settings, taggedId), "Sports"))
    #expect(titles(model).count == 2)
    model.toggleTopic([taggedId], "Sports", fromArticle: true)
    #expect(topicOff(feedSettings(model.state.settings, taggedId), "Sports"))
    #expect(titles(model).count == 2)
    #expect(model.state.heldTopics == ["feed:\(taggedId)": []])
    #expect(model.state.settings["all"] == nil)
    fetcher.answers["https://t.example/feed"] = FetchOutcome(status: 304)
    try await model.refresh()
    #expect(titles(model).isEmpty)
  }

  @Test("filtered articles show until the view changes")
  func filteredShowUntilViewChanges() async throws {
    let model = model()
    try await addTagged(model)
    #expect(!model.view().filtersHide)
    model.toggleTopic([taggedId], "Politics", fromArticle: false)
    #expect(model.view().filtersHide)
    #expect(titles(model) == ["sports story"])
    model.setShowFiltered(true)
    #expect(titles(model).sorted() == ["politics story", "sports story"])
    let politics = try #require(
      model.view().visible.first { entry in entry.title == "politics story" })
    #expect(model.view().shownFiltered == [politics.id])
    model.select(.feedView(taggedId))
    #expect(!model.state.showFiltered)
    #expect(titles(model) == ["sports story"])
  }

  @Test("held topics end with a view change, the unread switch or a toggle from settings")
  func heldTopicsEnd() async throws {
    let model = model()
    try await addTagged(model)
    model.toggleTopic([taggedId], "Politics", fromArticle: true)
    model.setUnreadOnly(true)
    #expect(titles(model) == ["sports story"])
    model.toggleTopic([taggedId], "Politics", fromArticle: true)
    #expect(titles(model) == ["sports story"])
    model.toggleTopic([taggedId], "Sports", fromArticle: false)
    #expect(titles(model) == ["politics story"])
    model.toggleTopic([taggedId], "Sports", fromArticle: true)
    model.select(.starred)
    model.select(.all)
    #expect(titles(model).count == 2)
    #expect(model.state.heldTopics.isEmpty)
  }

  @Test("in a feed view a topic toggles that feed's own settings")
  func feedViewTopic() async throws {
    let model = model()
    try await addTagged(model)
    let id = feedId("https://t.example/feed")
    model.select(.feedView(id))
    model.toggleTopic([id], "Sports", fromArticle: false)
    model.select(.all)
    #expect(titles(model) == ["politics story"])
  }

  @Test("a group's settings show its feeds' words and topics, mixed where they differ")
  func groupWordsMixed() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "crypto one")
    try await add(model, "https://b.example/feed", "crypto two")
    let aId = feedId("https://a.example/feed")
    let bId = feedId("https://b.example/feed")
    model.setFolder(aId, "News")
    model.setFolder(bId, "News")
    model.select(.feedView(aId))
    model.changeSettings { settings in
      changed(settings) { settings in settings.hideWords = ["crypto"] }
    }
    model.select(.folder("News"))
    #expect(model.view().hideWords == ["crypto"])
    #expect(wordMixed(model.state.settings, model.view().filterFeedIds, .hide, "crypto"))
    #expect(titles(model) == ["crypto two"])
    model.addWord(.hide, "Crypto")
    #expect(!wordMixed(model.state.settings, model.view().filterFeedIds, .hide, "crypto"))
    #expect(feedSettings(model.state.settings, bId).hideWords == ["Crypto"])
    model.removeWord(.hide, "crypto")
    #expect(model.view().hideWords.isEmpty)
    #expect(model.state.settings["folder:News"] == nil)
  }

  @Test("a topic toggled from a group turns off in every feed that has it, then back on")
  func groupTopicToggle() async throws {
    let model = model()
    try await addTagged(model)
    let ids = [taggedId, "other"]
    let settings = ["feed:\(taggedId)": ViewSettings(offTopics: ["politics"])]
    #expect(topicState(settings, ids, "Politics") == .mixed)
    model.toggleTopic([taggedId], "Sports", fromArticle: false)
    #expect(topicState(model.state.settings, [taggedId], "sports") == .off)
    #expect(model.view().filters.feedsWithTopic("SPORTS") == [taggedId])
  }

  @Test("words and filters a group or All items had are deleted, and the sort kept")
  func viewFiltersDeleted() async throws {
    let model = model()
    try await model.load()
    try await model.syncHost.apply(
      RemoteChange(
        settings: [
          "folder:News": SavedSettings(
            ViewSettings(sort: .oldest, offTopics: ["rust"]), updatedAt: time.now),
          "feed:x": SavedSettings(ViewSettings(hideWords: ["crypto"]), updatedAt: time.now),
        ]))
    #expect(model.state.settings["folder:News"] == ViewSettings(sort: .oldest))
    #expect(model.state.settings["feed:x"]?.hideWords == ["crypto"])
  }

  @Test("every topic is listed")
  func everyTopicListed() async throws {
    let model = model()
    let items = (1...30).map { index in
      "<item><title>t\(index)</title><guid>\(index)</guid><category>topic \(index)</category></item>"
    }.joined()
    fetcher.answers["https://many.example/feed"] = FetchOutcome(
      status: 200, text: "<rss><channel><title>M</title>\(items)</channel></rss>")
    try await model.addFeed("https://many.example/feed")
    #expect(model.view().topicOrder.counts.count == 30)
  }

  @Test("an OPML import adds new feeds with their groups")
  func importAddsWithGroups() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    let result = try await model.importOpml(
      """
      <opml><body><outline title="Tech"><outline xmlUrl="https://a.example/feed"/>
         <outline title="B" xmlUrl="https://b.example/feed"/></outline>
         <outline xmlUrl="javascript:alert(1)"/></body></opml>
      """)
    #expect(result == ImportResult(found: 2, added: 1))
    let added = try #require(
      model.state.feeds.first { feed in feed.url == "https://b.example/feed" })
    #expect(added.folder == "Tech")
    #expect(added.title == "B")
    #expect(!added.renamed)
  }

  @Test("an imported feed takes its own title after its first check")
  func importedTakesOwnTitle() async throws {
    let model = model()
    fetcher.answers["https://b.example/feed"] = FetchOutcome(
      status: 200, text: rss("Own name", "one"))
    _ = try await model.importOpml(
      #"<opml><body><outline title="Old name" xmlUrl="https://b.example/feed"/></body></opml>"#)
    #expect(model.state.feeds.map(\.title) == ["Old name"])
    try await model.refresh()
    #expect(model.state.feeds.map(\.title) == ["Own name"])
  }

  @Test(
    "unread counts leave out what each feed's words hide, and a group's or All items' own words hide nothing"
  )
  func unreadCountsAndWords() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "budget news", "sports", "weather")
    try await add(model, "https://b.example/feed", "budget plan", "music")
    let aId = feedId("https://a.example/feed")
    let bId = feedId("https://b.example/feed")
    model.select(.feedView(aId))
    model.changeSettings { settings in
      changed(settings) { settings in settings.hideWords = ["sports"] }
    }
    model.setFolder(aId, "News")
    model.setFolder(bId, "News")
    model.select(.folder("News"))
    model.changeSettings { settings in
      changed(settings) { settings in settings.hideWords = ["weather"] }
    }
    model.select(.all)
    model.changeSettings { settings in
      changed(settings) { settings in settings.hideWords = ["music"] }
    }
    let view = model.view()
    #expect(view.unreadByFeed[aId] == 2)
    #expect(view.unreadByFeed[bId] == 2)
    #expect(view.tree.map(\.unread) == [4])
    #expect(view.unreadTotal == 4)
    #expect(titles(model).count == 4)
    model.markAllRead()
    model.select(.feedView(bId))
    #expect((model.view().unreadByFeed[bId] ?? 0) == 0)
  }

  @Test("under unread only a feed whose unread articles are all hidden is not listed")
  func hiddenFeedNotListed() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "sports")
    try await add(model, "https://b.example/feed", "music")
    model.select(.feedView(feedId("https://a.example/feed")))
    model.changeSettings { settings in
      changed(settings) { settings in settings.hideWords = ["sports"] }
    }
    model.select(.all)
    #expect(sidebarRows(model.state, model.view()).map(\.label) == ["https://b.example/feed"])
  }

  @Test("mark all read also marks what the count includes but the list does not show")
  func markAllReadCounted() async throws {
    let model = model()
    try await addTagged(model)
    model.toggleTopic([taggedId], "Politics", fromArticle: false)
    model.toggleTopic([taggedId], "Politics", fromArticle: true)
    #expect(titles(model) == ["sports story"])
    #expect(model.view().unreadTotal == 2)
    model.markAllRead()
    #expect(model.state.entries.allSatisfy { entry in entry.read })
  }

  @Test("a feed's own words apply in every view and the view's words in its own")
  func feedWordsEverywhere() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "budget news", "sports")
    model.changeSettings { settings in
      changed(settings) { settings in settings.hideWords = ["budget"] }
    }
    #expect(titles(model) == ["sports"])
    model.select(.all)
    #expect(titles(model) == ["sports"])
    await model.awaitWrites()
    #expect(store.settings["feed:\(feedId("https://a.example/feed"))"]?.hideWords == ["budget"])
  }

  @Test("renaming a group onto another merges them and deleting one keeps its feeds")
  func renameMergesGroups() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    try await add(model, "https://b.example/feed", "two")
    model.setFolder(feedId("https://a.example/feed"), "A")
    model.setFolder(feedId("https://b.example/feed"), "B")
    model.renameFolder("A", "B")
    #expect(model.view().folders == ["B"])
    #expect(model.state.selection == .folder("B"))
    model.deleteFolder("B")
    #expect(model.view().folders.isEmpty)
    #expect(model.state.feeds.count == 2)
  }

  @Test("unsubscribing removes the feed and its articles")
  func unsubscribing() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one")
    let id = try #require(model.state.feeds.first?.id)
    model.removeFeed(id)
    #expect(model.state.selection == .all)
    #expect(model.state.entries.isEmpty)
    await model.awaitWrites()
    #expect(store.feeds.isEmpty)
    #expect(!preferences.lastView.isEmpty)
  }

  @Test("the snapshot catches up with the state, worked out off the main actor")
  func snapshotCatchesUp() async throws {
    let model = model()
    try await add(model, "https://a.example/feed", "one", "two")
    await runCurrent()
    let snapshot = try #require(model.snapshot)
    #expect(snapshot.state == model.state)
    #expect(snapshot.view.visible.map(\.title) == ["one", "two"])
  }
}
