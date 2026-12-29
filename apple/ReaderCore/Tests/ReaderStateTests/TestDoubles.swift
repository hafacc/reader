import ReaderCore
import ReaderSync
import Synchronization

@testable import ReaderState

/// An RSS feed named `title` listing `items`, each with that guid and title.
func rss(_ title: String, _ items: String...) -> String {
  rss(title, items: items)
}

/// An RSS feed named `title` listing `items`, each with that guid and title.
func rss(_ title: String, items: [String]) -> String {
  "<rss><channel><title>\(title)</title><link>https://site.example/</link>"
    + items.map { item in
      "<item><title>\(item)</title><guid>\(item)</guid>"
        + "<pubDate>Tue, 06 Oct 2026 09:14:00 GMT</pubDate>"
        + "<description>About \(item)</description></item>"
    }.joined() + "</channel></rss>"
}

/// `value` with `change` made to it.
func changed<Value>(_ value: Value, _ change: (inout Value) -> Void) -> Value {
  var copy = value
  change(&copy)
  return copy
}

/// Let every task that can go on run until it waits again: the main actor's, and those the
/// reader runs off it.
func runCurrent() async {
  for _ in 0..<8 {
    for _ in 0..<50 {
      await Task.yield()
    }
    try? await Task.sleep(for: .milliseconds(2))
  }
}

/// Let tasks run until `condition` holds, for work off the main actor that a busy machine makes
/// slow; gives up after a few seconds, leaving the test to say what is missing.
@MainActor
func runUntil(_ condition: () -> Bool) async {
  let limit = ContinuousClock.now + .seconds(10)
  await runCurrent()
  while !condition() && ContinuousClock.now < limit {
    await runCurrent()
  }
}

/// The device's time, which only tests move.
final class TestTime: Sendable {
  private let value: Mutex<Int64>

  /// A time starting at `now`.
  init(_ now: Int64) {
    value = Mutex(now)
  }

  /// The time now, in milliseconds since the epoch.
  var now: Int64 {
    get { value.withLock { now in now } }
    set { value.withLock { now in now = newValue } }
  }
}

private struct DiskFull: Error {}

/// Values by key, listed in the order their keys were first set, like Kotlin's `linkedMapOf`.
struct Ordered<Value> {
  private var order: [String] = []
  private var values: [String: Value] = [:]

  /// The value under `key`; setting nil removes it.
  subscript(key: String) -> Value? {
    get { values[key] }
    set {
      if newValue == nil {
        order.removeAll { known in known == key }
      } else if values[key] == nil {
        order.append(key)
      }
      values[key] = newValue
    }
  }

  /// Every value, in order.
  var all: [Value] { order.compactMap { key in values[key] } }

  /// Whether nothing is held.
  var isEmpty: Bool { order.isEmpty }

  /// How many values are held.
  var count: Int { order.count }

  /// Remove everything.
  mutating func removeAll() {
    order = []
    values = [:]
  }
}

/// A store in memory.
@MainActor
final class MemoryStore: ReaderStore {
  /// Saves of entries to fail before they work again.
  var failingSaves = 0

  var feeds = Ordered<Feed>()
  var entries = Ordered<Entry>()
  var bodies: [String: String] = [:]
  var settings: [String: ViewSettings] = [:]
  var settingsTimes: [String: Int64] = [:]
  var tombstones: [String: Int64] = [:]

  func loadFeeds() async throws -> [Feed] { feeds.all }

  func loadEntries() async throws -> [Entry] { entries.all }

  func loadSettings() async throws -> [String: SavedSettings] {
    settings.reduce(into: [:]) { saved, item in
      saved[item.key] = SavedSettings(item.value, updatedAt: settingsTimes[item.key] ?? 0)
    }
  }

  func putSettings(key: String, settings: ViewSettings, updatedAt: Int64) async throws {
    self.settings[key] = settings
    settingsTimes[key] = updatedAt
  }

  func loadTombstones() async throws -> [String: Int64] { tombstones }

  func putTombstones(_ tombstones: [String: Int64]) async throws {
    self.tombstones.merge(tombstones) { _, new in new }
  }

  func deleteTombstones(keys: [String]) async throws {
    for key in keys {
      tombstones[key] = nil
    }
  }

  func putBody(entryId: String, html: String) async throws {
    bodies[entryId] = html
  }

  func clear() async throws {
    feeds.removeAll()
    entries.removeAll()
    bodies = [:]
    settings = [:]
    settingsTimes = [:]
    tombstones = [:]
  }

  func deleteSettings(key: String) async throws {
    settings[key] = nil
  }

  func putFeeds(_ feeds: [Feed]) async throws {
    for feed in feeds {
      self.feeds[feed.id] = feed
    }
  }

  func deleteFeed(feedId: String) async throws {
    feeds[feedId] = nil
    settings["feed:\(feedId)"] = nil
    for entry in entries.all where entry.feedId == feedId {
      entries[entry.id] = nil
      bodies[entry.id] = nil
    }
  }

  func putEntries(_ entries: [Entry], bodies: [String: String]) async throws {
    if failingSaves > 0 {
      failingSaves -= 1
      throw DiskFull()
    }
    for entry in entries {
      self.entries[entry.id] = entry
      self.bodies[entry.id] = bodies[entry.id] ?? ""
    }
  }

  func updateEntries(_ entries: [Entry]) async throws {
    for entry in entries {
      self.entries[entry.id] = entry
    }
  }

  func getBody(entryId: String) async throws -> String {
    bodies[entryId] ?? ""
  }
}

/// Preferences in memory.
@MainActor
final class MemoryPreferences: ReaderPreferences {
  var unreadOnly = true
  var lastView = "all"
  var readingFont = ReadingFont.literata
  var delayPending = false
}

/// Answers by address; anything unknown does not answer.
@MainActor
final class FakeFetcher: FeedFetcher {
  var answers: [String: FetchOutcome] = [:]
  var requests: [String] = []
  /// The time each fetch was given, in order.
  var timeouts: [Int64] = []

  /// While set, every fetch waits for it.
  var gate: Completion?

  /// Fetches of these addresses wait for their gate.
  var gates: [String: Completion] = [:]

  /// While set, every fetch fails without an answer, as one that throws does on Android.
  var broken = false

  /// Addresses that answer only when given the full time.
  var slow: Set<String> = []

  func fetch(_ url: String, etag: String, lastModified: String, timeoutMs: Int64) async
    -> FetchOutcome
  {
    requests.append(url)
    timeouts.append(timeoutMs)
    if slow.contains(url) && timeoutMs < fetchTimeoutMs {
      return FetchOutcome(status: 0, timedOut: true)
    } else {
      await gate?.wait()
      await gates[url]?.wait()
      if broken {
        return FetchOutcome(status: 0)
      } else {
        return answers[url] ?? HttpUrl(url).flatMap { parsed in answers[parsed.description] }
          ?? FetchOutcome(status: 0)
      }
    }
  }
}
