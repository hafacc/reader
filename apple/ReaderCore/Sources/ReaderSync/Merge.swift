import ReaderCore

/// A record's version: when it last changed and whether that change removed it.
public protocol Version {
  /// When it last changed, by the changing device's clock.
  var updatedAt: Int64 { get }

  /// Whether that change removed it.
  var deleted: Bool { get }
}

/// A plain `Version`.
public struct RecordVersion: Version, Sendable, Equatable {
  /// When it last changed, by the changing device's clock.
  public var updatedAt: Int64
  /// Whether that change removed it.
  public var deleted: Bool

  /// A version changed at `updatedAt`, removed when `deleted`.
  public init(updatedAt: Int64, deleted: Bool) {
    self.updatedAt = updatedAt
    self.deleted = deleted
  }
}

/// What to do with one record: take the account's copy, send this device's, or nothing.
public enum Decision: Sendable, Equatable {
  /// Take the account's copy.
  case pull

  /// Send this device's.
  case push

  /// Nothing.
  case keep
}

/// Prefix of a tombstone key for an unsubscribed feed.
public let feedTombstone = "feed:"

/// Prefix of a tombstone key for removed view settings.
public let settingsTombstone = "settings:"

/// Last write wins by `updatedAt`.
///
/// A removal nobody else knows about is not sent, and a removal this device never had is not
/// taken; equal times keep what is here, so a change that came from the account is never sent
/// back.
public func decide(_ local: (any Version)?, _ remote: (any Version)?) -> Decision {
  if let local {
    if let remote {
      if local.updatedAt > remote.updatedAt {
        .push
      } else if local.updatedAt < remote.updatedAt {
        .pull
      } else {
        .keep
      }
    } else {
      local.deleted ? .keep : .push
    }
  } else {
    remote == nil || remote?.deleted == true ? .keep : .pull
  }
}

/// The version of a local record, from the record's time or its tombstone time.
public func localVersion(_ updatedAt: Int64?, _ tombstone: Int64?) -> RecordVersion? {
  if let updatedAt {
    RecordVersion(updatedAt: updatedAt, deleted: false)
  } else if let tombstone {
    RecordVersion(updatedAt: tombstone, deleted: true)
  } else {
    nil
  }
}

/// Entries to store here and entries to send, from a set of account documents.
public struct EntryMerge: Sendable, Equatable {
  /// New entries, or local ones with the account's newer marks applied.
  public var pull: [Entry]
  /// Local entries whose marks are newer than the account's.
  public var push: [Entry]

  /// A merge that pulls `pull` and pushes `push`.
  public init(pull: [Entry], push: [Entry]) {
    self.pull = pull
    self.push = push
  }
}

/// Merge account entries into local ones by last write wins on the read and starred marks.
///
/// Entries of feeds this device has unsubscribed from are skipped. A local entry keeps its body
/// hash when the account has none.
public func mergeEntries(
  _ local: [String: Entry],
  _ remote: [(id: String, document: EntryDocument)],
  droppedFeeds: Set<String>
) -> EntryMerge {
  var pull: [Entry] = []
  var push: [Entry] = []
  for (id, stored) in remote {
    let mine = local[id]
    let decision = decide(
      mine.map { entry in RecordVersion(updatedAt: entry.updatedAt, deleted: false) },
      RecordVersion(updatedAt: stored.updatedAt, deleted: false))
    if decision == .pull, var merged = mine {
      merged.read = stored.read
      merged.starred = stored.starred
      merged.updatedAt = stored.updatedAt
      merged.bodyHash = merged.bodyHash.isEmpty ? stored.bodyHash : merged.bodyHash
      pull.append(merged)
    } else if decision == .pull && !droppedFeeds.contains(stored.feedId) {
      pull.append(entryFromDocument(id, stored))
    } else if decision == .push, let mine {
      push.append(mine)
    }
  }
  return EntryMerge(pull: pull, push: push)
}

/// The entries whose feed is still subscribed here and not removed, the only ones worth uploading.
public func subscribedEntries(
  _ entries: [Entry], feedIds: Set<String>, tombstones: [String: Int64]
) -> [Entry] {
  let dropped = droppedFeedIds(tombstones.keys)
  return entries.filter { entry in
    feedIds.contains(entry.feedId) && !dropped.contains(entry.feedId)
  }
}

/// Feed ids with a tombstone, from tombstone keys.
public func droppedFeedIds(_ tombstones: some Sequence<String>) -> Set<String> {
  Set(
    tombstones.filter { key in key.hasPrefix(feedTombstone) }
      .map { key in String(key.dropFirst(feedTombstone.count)) })
}

/// Account removals this device has no record of at all, with when.
///
/// A device that never had a feed still keeps its tombstone, so the feed's entries are not pulled
/// from the account later.
public func unknownRemovals<Remote: Version>(
  _ localKeys: Set<String>,
  _ tombstones: [String: Int64],
  _ remote: [(key: String, document: Remote)]
) -> [String: Int64] {
  var removals: [String: Int64] = [:]
  for (key, copy) in remote
  where copy.deleted && !localKeys.contains(key) && tombstones[key] == nil {
    removals[key] = copy.updatedAt
  }
  return removals
}

/// What to do with records of one kind, from the account's copies of them.
public struct RecordMerge<Value, Remote> {
  /// Account copies to store here, live or removed.
  public var pull: [(key: String, document: Remote)]
  /// Local records to send.
  public var push: [(key: String, value: Value)]
  /// Local removals to send, with when.
  public var pushRemoved: [(key: String, removedAt: Int64)]

  /// A merge that pulls `pull`, pushes `push` and sends the removals `pushRemoved`.
  public init(
    pull: [(key: String, document: Remote)],
    push: [(key: String, value: Value)],
    pushRemoved: [(key: String, removedAt: Int64)]
  ) {
    self.pull = pull
    self.push = push
    self.pushRemoved = pushRemoved
  }
}

extension RecordMerge: Sendable where Value: Sendable, Remote: Sendable {}

extension RecordMerge: Equatable where Value: Equatable, Remote: Equatable {
  /// Whether two merges pull, push and remove the same records in the same order.
  public static func == (left: Self, right: Self) -> Bool {
    left.pull.elementsEqual(right.pull) { first, second in
      first.key == second.key && first.document == second.document
    }
      && left.push.elementsEqual(right.push) { first, second in
        first.key == second.key && first.value == second.value
      }
      && left.pushRemoved.elementsEqual(right.pushRemoved) { first, second in
        first.key == second.key && first.removedAt == second.removedAt
      }
  }
}

/// Merge records by last write wins.
///
/// `remote` holds the account copies seen; when `present` is given it names every record the
/// account has, so local records missing from it are sent too.
public func mergeRecords<Value, Remote: Version>(
  _ local: [String: Value],
  timeOf: (Value) -> Int64,
  tombstones: [String: Int64],
  remote: [(key: String, document: Remote)],
  present: Set<String>? = nil
) -> RecordMerge<Value, Remote> {
  var pull: [(key: String, document: Remote)] = []
  var push: [(key: String, value: Value)] = []
  var pushRemoved: [(key: String, removedAt: Int64)] = []
  for (key, copy) in remote {
    let mine = local[key]
    let tombstone = tombstones[key]
    let decision = decide(localVersion(mine.map(timeOf), tombstone), copy)
    if decision == .pull {
      pull.append((key, copy))
    } else if decision == .push, let mine {
      push.append((key, mine))
    } else if decision == .push, let tombstone {
      pushRemoved.append((key, tombstone))
    }
  }
  if let present {
    for (key, mine) in local where !present.contains(key) {
      push.append((key, mine))
    }
  }
  return RecordMerge(pull: pull, push: push, pushRemoved: pushRemoved)
}

/// Tombstones with a prefix, keyed by what follows it.
public func tombstonesOf(_ tombstones: [String: Int64], prefix: String) -> [String: Int64] {
  var stripped: [String: Int64] = [:]
  for (key, time) in tombstones where key.hasPrefix(prefix) {
    stripped[String(key.dropFirst(prefix.count))] = time
  }
  return stripped
}
