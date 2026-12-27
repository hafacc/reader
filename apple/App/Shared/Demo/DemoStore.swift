#if DEBUG
  import Foundation
  import ReaderCore
  import ReaderState
  import ReaderSync

  /// A store held in memory, for the demo; nothing is written to the device.
  actor DemoStore: ReaderStore {
    private var feeds: [String: Feed] = [:]
    private var entries: [String: Entry] = [:]
    private var bodies: [String: String] = [:]
    private var settings: [String: SavedSettings] = [:]
    private var tombstones: [String: Int64] = [:]

    /// A store holding `feeds`, `entries` with their `bodies` by entry id, and `settings`.
    init(
      feeds: [Feed], entries: [Entry], bodies: [String: String],
      settings: [String: SavedSettings]
    ) {
      self.feeds = Dictionary(feeds.map { feed in (feed.id, feed) }) { first, _ in first }
      self.entries = Dictionary(entries.map { entry in (entry.id, entry) }) { first, _ in first }
      self.bodies = bodies
      self.settings = settings
    }

    func loadFeeds() async throws -> [Feed] { Array(feeds.values) }

    func loadEntries() async throws -> [Entry] { Array(entries.values) }

    func loadSettings() async throws -> [String: SavedSettings] { settings }

    func putSettings(key: String, settings saved: ViewSettings, updatedAt: Int64) async throws {
      settings[key] = SavedSettings(saved, updatedAt: updatedAt)
    }

    func deleteSettings(key: String) async throws {
      settings[key] = nil
    }

    func putFeeds(_ changed: [Feed]) async throws {
      for feed in changed {
        feeds[feed.id] = feed
      }
    }

    func deleteFeed(feedId: String) async throws {
      feeds[feedId] = nil
      for entry in entries.values where entry.feedId == feedId {
        entries[entry.id] = nil
        bodies[entry.id] = nil
      }
      settings["feed:\(feedId)"] = nil
    }

    func putEntries(_ added: [Entry], bodies addedBodies: [String: String]) async throws {
      for entry in added {
        entries[entry.id] = entry
      }
      bodies.merge(addedBodies) { _, new in new }
    }

    func updateEntries(_ changed: [Entry]) async throws {
      for entry in changed {
        entries[entry.id] = entry
      }
    }

    func getBody(entryId: String) async throws -> String { bodies[entryId] ?? "" }

    func loadTombstones() async throws -> [String: Int64] { tombstones }

    func putTombstones(_ added: [String: Int64]) async throws {
      tombstones.merge(added) { _, new in new }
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
      feeds = [:]
      entries = [:]
      bodies = [:]
      settings = [:]
      tombstones = [:]
    }
  }

  /// The demo's small choices, kept only while it runs.
  @MainActor
  final class DemoPreferences: ReaderPreferences {
    var unreadOnly = true
    var lastView = "all"
    var readingFont = ReadingFont.literata
    var delayPending = false
  }
#endif
