import Foundation
import ReaderCore
import ReaderState
import ReaderSync
import Testing

@testable import Reader

private func sampleFeed(_ id: String, folder: String = "") -> Feed {
  Feed(
    id: id, url: "https://\(id).example/feed.xml", title: "Feed \(id)",
    siteUrl: "https://\(id).example/", icon: "https://\(id).example/icon.png", renamed: true,
    folder: folder, error: "timeout",
    schedule: FeedSchedule(
      etag: "\"etag\"", lastModified: "Tue, 01 Dec 2026 10:00:00 GMT",
      model: FeedModel(
        alpha: 2.5, beta: 3.25, capacity: 20,
        pattern: PostingPattern(
          hourOfDay: Array(repeating: 0.5, count: 24), dayOfWeek: [1, 2, 3, 4, 5, 6, 7],
          dayOfMonth: Array(repeating: 0.25, count: 31))),
      nextFetch: 1_800_000_000_000, lastChecked: 1_700_000_000_000, hash: "abc",
      guids: ["one", "two"], details: "{\"title\":\"Feed\"}", failures: 2, problem: "timeout"),
    updatedAt: 1_750_000_000_000)
}

private func sampleEntry(_ id: String, feedId: String, addedAt: Int64) -> Entry {
  Entry(
    id: id, feedId: feedId, guid: "guid-\(id)", title: "Title \(id) \u{1F600}",
    url: "https://example.com/\(id)", published: 1_700_000_000_000 + addedAt, dated: true,
    author: "Writer", imageUrl: "https://example.com/\(id).jpg", excerpt: "Start",
    summary: "Summary", categories: ["News", "Tech, \"quoted\""], read: true, starred: false,
    addedAt: addedAt, position: 3, bodyHash: "hash-\(id)", updatedAt: addedAt + 1,
    categorySchemes: ["https://scheme.example/", ""], sourceUrl: "https://source.example/")
}

private func temporaryLocation() -> URL {
  FileManager.default.temporaryDirectory.appending(path: "reader-\(UUID().uuidString).sqlite")
}

@Test func feedsRoundTrip() async throws {
  let store = try SQLiteStore(location: nil)
  var plain = sampleFeed("b")
  plain.schedule = FeedSchedule()
  try await store.putFeeds([sampleFeed("a", folder: "Group"), plain])
  let loaded = try await store.loadFeeds().sorted { first, second in first.id < second.id }
  #expect(loaded == [sampleFeed("a", folder: "Group"), plain])

  var renamed = sampleFeed("a")
  renamed.title = "Renamed"
  try await store.putFeeds([renamed])
  #expect(try await store.loadFeeds().first { feed in feed.id == "a" } == renamed)
}

@Test func entriesRoundTripInAddedOrderWithBodies() async throws {
  let store = try SQLiteStore(location: nil)
  let later = sampleEntry("later", feedId: "a", addedAt: 200)
  let earlier = sampleEntry("earlier", feedId: "a", addedAt: 100)
  try await store.putEntries([later, earlier], bodies: ["later": "<p>Later\u{0}text</p>"])
  #expect(try await store.loadEntries() == [earlier, later])
  #expect(try await store.getBody(entryId: "later") == "<p>Later\u{0}text</p>")
  #expect(try await store.getBody(entryId: "earlier") == "")
  #expect(try await store.getBody(entryId: "missing") == "")

  var marked = later
  marked.starred = true
  marked.updatedAt = 999
  try await store.updateEntries([marked])
  #expect(try await store.loadEntries() == [earlier, marked])
  #expect(try await store.getBody(entryId: "later") == "<p>Later\u{0}text</p>")

  try await store.putBody(entryId: "earlier", html: "downloaded")
  #expect(try await store.getBody(entryId: "earlier") == "downloaded")
}

@Test func checksSaveFeedsAndEntriesTogether() async throws {
  let store = try SQLiteStore(location: nil)
  let entry = sampleEntry("one", feedId: "a", addedAt: 1)
  try await store.putChecks(feeds: [sampleFeed("a")], entries: [entry], bodies: ["one": "body"])
  #expect(try await store.loadFeeds() == [sampleFeed("a")])
  #expect(try await store.loadEntries() == [entry])
  #expect(try await store.getBody(entryId: "one") == "body")
}

@Test func settingsRoundTrip() async throws {
  let store = try SQLiteStore(location: nil)
  let settings = ViewSettings(
    sort: .oldest, hideWords: ["spam"], onlyWords: ["swift", "rust"], offTopics: ["section:/a"])
  try await store.putSettings(key: "folder:News", settings: settings, updatedAt: 42)
  try await store.putSettings(key: "all", settings: ViewSettings(), updatedAt: 7)
  let loaded = try await store.loadSettings()
  #expect(loaded["folder:News"] == SavedSettings(settings, updatedAt: 42))
  #expect(loaded["all"] == SavedSettings(ViewSettings(), updatedAt: 7))

  try await store.deleteSettings(key: "all")
  #expect(try await store.loadSettings().keys.sorted() == ["folder:News"])
}

@Test func tombstonesRoundTrip() async throws {
  let store = try SQLiteStore(location: nil)
  try await store.putTombstones(["feed:a": 1, "settings:all": 2])
  try await store.putTombstones(["feed:a": 3])
  #expect(try await store.loadTombstones() == ["feed:a": 3, "settings:all": 2])
  try await store.deleteTombstones(keys: ["feed:a", "feed:missing"])
  #expect(try await store.loadTombstones() == ["settings:all": 2])
}

@Test func deletingFeedRemovesItsEntriesBodiesAndSettings() async throws {
  let store = try SQLiteStore(location: nil)
  let kept = sampleEntry("kept", feedId: "b", addedAt: 1)
  try await store.putFeeds([sampleFeed("a"), sampleFeed("b")])
  try await store.putEntries(
    [sampleEntry("gone", feedId: "a", addedAt: 2), kept], bodies: ["gone": "x", "kept": "y"])
  try await store.putSettings(key: "feed:a", settings: ViewSettings(), updatedAt: 1)
  try await store.putSettings(key: "feed:b", settings: ViewSettings(), updatedAt: 1)

  try await store.deleteFeed(feedId: "a")
  #expect(try await store.loadFeeds().map(\.id) == ["b"])
  #expect(try await store.loadEntries() == [kept])
  #expect(try await store.getBody(entryId: "gone") == "")
  #expect(try await store.getBody(entryId: "kept") == "y")
  #expect(try await store.loadSettings().keys.sorted() == ["feed:b"])
}

@Test func clearRemovesEverything() async throws {
  let store = try SQLiteStore(location: nil)
  try await store.putChecks(
    feeds: [sampleFeed("a")], entries: [sampleEntry("one", feedId: "a", addedAt: 1)],
    bodies: ["one": "body"])
  try await store.putSettings(key: "all", settings: ViewSettings(), updatedAt: 1)
  try await store.putTombstones(["feed:b": 1])
  try await store.clear()
  #expect(try await store.loadFeeds().isEmpty)
  #expect(try await store.loadEntries().isEmpty)
  #expect(try await store.loadSettings().isEmpty)
  #expect(try await store.loadTombstones().isEmpty)
  #expect(try await store.getBody(entryId: "one") == "")
}

@Test func dataSurvivesReopening() async throws {
  let location = temporaryLocation()
  defer { try? FileManager.default.removeItem(at: location) }
  let entry = sampleEntry("one", feedId: "a", addedAt: 1)
  do {
    let store = try SQLiteStore(location: location)
    try await store.putChecks(feeds: [sampleFeed("a")], entries: [entry], bodies: ["one": "b"])
  }
  let reopened = try SQLiteStore(location: location)
  #expect(try await reopened.loadFeeds() == [sampleFeed("a")])
  #expect(try await reopened.loadEntries() == [entry])
}

@Test func anotherVersionIsWiped() async throws {
  let location = temporaryLocation()
  defer { try? FileManager.default.removeItem(at: location) }
  do {
    let store = try SQLiteStore(location: location)
    try await store.putChecks(feeds: [sampleFeed("a")], entries: [], bodies: [:])
  }
  let wiped = try SQLiteStore(location: location, version: schemaVersion + 1)
  #expect(try await wiped.loadFeeds().isEmpty)
  try await wiped.putFeeds([sampleFeed("b")])
  let reopened = try SQLiteStore(location: location, version: schemaVersion + 1)
  #expect(try await reopened.loadFeeds() == [sampleFeed("b")])
}

@Test func manyEntriesLoadInOrder() async throws {
  let store = try SQLiteStore(location: nil)
  let entries = (0..<20_000).map { index in
    sampleEntry("entry-\(index)", feedId: "feed-\(index % 50)", addedAt: Int64(index))
  }
  try await store.putEntries(entries, bodies: [:])
  let loaded = try await store.loadEntries()
  #expect(loaded.count == 20_000)
  #expect(loaded.first == entries.first)
  #expect(loaded.last == entries.last)
}
