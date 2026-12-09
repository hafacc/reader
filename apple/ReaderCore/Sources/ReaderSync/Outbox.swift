import ReaderCore

/// Changes taken from the outbox for one write.
public struct OutboxBatch: Sendable, Equatable {
  /// Feeds added or edited, by id.
  public var feeds: [String: Feed] = [:]
  /// Feeds unsubscribed, with when.
  public var removedFeeds: [String: Int64] = [:]
  /// Entries whose read or starred mark changed, by id.
  public var entries: [String: Entry] = [:]
  /// View settings saved, by view key.
  public var settings: [String: SavedSettings] = [:]
  /// View settings removed, with when.
  public var removedSettings: [String: Int64] = [:]

  /// A batch holding the given changes; empty by default.
  public init(
    feeds: [String: Feed] = [:],
    removedFeeds: [String: Int64] = [:],
    entries: [String: Entry] = [:],
    settings: [String: SavedSettings] = [:],
    removedSettings: [String: Int64] = [:]
  ) {
    self.feeds = feeds
    self.removedFeeds = removedFeeds
    self.entries = entries
    self.settings = settings
    self.removedSettings = removedSettings
  }

  /// Whether the batch holds no change.
  public var isEmpty: Bool {
    feeds.isEmpty && removedFeeds.isEmpty && entries.isEmpty && settings.isEmpty
      && removedSettings.isEmpty
  }
}

/// Put taken changes back in `queued`, except where `queued` or its `opposite` has a newer change
/// for the same id.
private func putBack<Value, Other>(
  _ queued: inout [String: Value], opposite: [String: Other], taken: [String: Value]
) {
  for (id, value) in taken where queued[id] == nil && opposite[id] == nil {
    queued[id] = value
  }
}

/// Local changes waiting to be written to the account, the newest per feed, entry or view; the
/// same as the web's `outbox.ts`.
///
/// Changes are taken out for a write and put back if it fails, unless a newer change for the same
/// thing came in meanwhile.
public struct Outbox: Sendable {
  private var queued = OutboxBatch()

  /// An empty outbox.
  public init() {}

  /// Whether anything waits to be written.
  public var hasQueued: Bool {
    !queued.isEmpty
  }

  /// Take a change, replacing any older one for the same feed, entry or view.
  public mutating func add(_ change: LocalChange) {
    for feed in change.feeds {
      queued.removedFeeds[feed.id] = nil
      queued.feeds[feed.id] = feed
    }
    for (id, removedAt) in change.removedFeeds {
      queued.feeds[id] = nil
      queued.removedFeeds[id] = removedAt
    }
    for entry in change.entries {
      queued.entries[entry.id] = entry
    }
    for (key, saved) in change.settings {
      queued.removedSettings[key] = nil
      queued.settings[key] = saved
    }
    for (key, removedAt) in change.removedSettings {
      queued.settings[key] = nil
      queued.removedSettings[key] = removedAt
    }
  }

  /// Take everything queued out for a write, except entries in `held`, which stay.
  public mutating func take(held: Set<String>) -> OutboxBatch {
    var taken = queued
    queued = OutboxBatch()
    for id in taken.entries.keys where held.contains(id) {
      queued.entries[id] = taken.entries.removeValue(forKey: id)
    }
    return taken
  }

  /// Put back a batch whose write failed, skipping anything changed again since.
  public mutating func restore(_ batch: OutboxBatch) {
    putBack(&queued.feeds, opposite: queued.removedFeeds, taken: batch.feeds)
    putBack(&queued.removedFeeds, opposite: queued.feeds, taken: batch.removedFeeds)
    putBack(&queued.entries, opposite: [String: Entry](), taken: batch.entries)
    putBack(&queued.settings, opposite: queued.removedSettings, taken: batch.settings)
    putBack(&queued.removedSettings, opposite: queued.settings, taken: batch.removedSettings)
  }
}
