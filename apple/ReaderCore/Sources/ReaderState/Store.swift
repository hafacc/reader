import ReaderCore
import ReaderSync

/// Where the reader keeps feeds, articles, bodies and view settings.
///
/// Called from the main actor and awaited, so an implementation does its work on its own queue or
/// actor. A thrown error fails the load, or is logged and skipped for a save.
public protocol ReaderStore: Sendable {
  /// Every feed.
  func loadFeeds() async throws -> [Feed]

  /// Every article, without bodies.
  func loadEntries() async throws -> [Entry]

  /// The saved settings of every feed, group and main view, by view key, with when each changed.
  func loadSettings() async throws -> [String: SavedSettings]

  /// Save the settings for one view, changed at `updatedAt`.
  func putSettings(key: String, settings: ViewSettings, updatedAt: Int64) async throws

  /// Remove the settings of one view.
  func deleteSettings(key: String) async throws

  /// Save feeds.
  func putFeeds(_ feeds: [Feed]) async throws

  /// Remove a feed with all of its entries, bodies and settings.
  func deleteFeed(feedId: String) async throws

  /// Save new entries together with their bodies, by entry id.
  func putEntries(_ entries: [Entry], bodies: [String: String]) async throws

  /// Save changed entries, leaving their bodies alone.
  func updateEntries(_ entries: [Entry]) async throws

  /// An article body, or an empty string if there is none.
  func getBody(entryId: String) async throws -> String

  /// When each removed feed or setting was removed, by tombstone key.
  func loadTombstones() async throws -> [String: Int64]

  /// Save removal times, by tombstone key.
  func putTombstones(_ tombstones: [String: Int64]) async throws

  /// Forget removals, by tombstone key.
  func deleteTombstones(keys: [String]) async throws

  /// Keep an article body, as one downloaded from the account.
  func putBody(entryId: String, html: String) async throws

  /// Remove every feed, entry, body, setting and tombstone.
  func clear() async throws

  /// Save checked feeds and the new entries they brought, with their bodies, together.
  func putChecks(feeds: [Feed], entries: [Entry], bodies: [String: String]) async throws
}

extension ReaderStore {
  /// Save the feeds, then the entries; a store that can should do both in one transaction.
  public func putChecks(feeds: [Feed], entries: [Entry], bodies: [String: String]) async throws {
    try await putFeeds(feeds)
    try await putEntries(entries, bodies: bodies)
  }
}

/// Small choices remembered on the device.
@MainActor
public protocol ReaderPreferences: AnyObject {
  /// The unread-only switch.
  var unreadOnly: Bool { get set }

  /// Key of the last view shown; see `viewKey(_:)`.
  var lastView: String { get set }

  /// The font for article text and titles on this device; not synced.
  var readingFont: ReadingFont { get set }

  /// Whether a late check probably missed articles and the person has not been told; not synced.
  var delayPending: Bool { get set }
}

/// The font for article text and titles; the rest of the interface stays in Public Sans.
public enum ReadingFont: String, Sendable, Hashable, CaseIterable {
  /// Literata, the default.
  case literata = "Literata"

  /// Public Sans, the interface's own face.
  case publicSans = "PublicSans"
}

/// How an OPML import went.
public struct ImportResult: Sendable, Hashable {
  /// Feeds the file lists with a web address.
  public var found: Int
  /// How many of them were new and added.
  public var added: Int
  /// Plain http feeds left out because no https version was found.
  public var skipped: Int

  /// An import that found `found` feeds, added `added` and skipped `skipped`.
  public init(found: Int, added: Int, skipped: Int = 0) {
    self.found = found
    self.added = added
    self.skipped = skipped
  }
}
