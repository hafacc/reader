import ReaderCore
import Testing

@testable import ReaderSync

private func version(_ updatedAt: Int64, deleted: Bool = false) -> RecordVersion {
  RecordVersion(updatedAt: updatedAt, deleted: deleted)
}

/// Keyed pairs as comparable lists.
private func keys<Value>(_ pairs: [(key: String, value: Value)]) -> [String] {
  pairs.map(\.key)
}

struct MergeTests {
  @Test("newer wins")
  func newerWins() {
    #expect(decide(version(2), version(1)) == .push)
    #expect(decide(version(1), version(2)) == .pull)
  }

  @Test("equal times change nothing, so pulled changes are not sent back")
  func equalTimes() {
    #expect(decide(version(1), version(1)) == .keep)
  }

  @Test("records only on one side")
  func oneSide() {
    #expect(decide(nil, version(1)) == .pull)
    #expect(decide(version(1), nil) == .push)
    #expect(decide(nil, version(1, deleted: true)) == .keep)
    #expect(decide(version(1, deleted: true), nil) == .keep)
    #expect(decide(nil, nil) == .keep)
  }

  @Test("a newer unsubscribe beats an older subscription and back")
  func unsubscribeAndBack() {
    let tombstone = localVersion(nil, 5)
    #expect(decide(tombstone, version(4)) == .push)
    #expect(decide(tombstone, version(6)) == .pull)
    #expect(decide(version(4), tombstone) == .pull)
  }

  @Test("a record outranks its tombstone")
  func recordOutranksTombstone() {
    #expect(localVersion(1, 9) == version(1))
    #expect(localVersion(nil, nil) == nil)
  }

  @Test("adds new, updates older, pushes newer, skips equal")
  func entryMerge() {
    let older = changed(sampleEntry()) { entry in
      entry.id = "older"
      entry.updatedAt = 1
      entry.bodyHash = "h"
    }
    let newer = changed(sampleEntry()) { entry in
      entry.id = "newer"
      entry.updatedAt = 9
    }
    let same = changed(sampleEntry()) { entry in
      entry.id = "same"
      entry.updatedAt = 3
    }
    let local = Dictionary(
      uniqueKeysWithValues: [older, newer, same].map { item in (item.id, item) })
    let fresh = changed(sampleEntry()) { entry in entry.id = "fresh" }
    let result = mergeEntries(
      local,
      [
        (
          "older",
          entryDocument(
            changed(older) { entry in
              entry.read = true
              entry.updatedAt = 2
              entry.bodyHash = ""
            })
        ),
        ("newer", entryDocument(changed(newer) { entry in entry.updatedAt = 1 })),
        ("same", entryDocument(same)),
        ("fresh", entryDocument(fresh)),
      ],
      droppedFeeds: [])
    let olderRead = changed(older) { entry in
      entry.read = true
      entry.updatedAt = 2
    }
    #expect(result.pull == [olderRead, fresh])
    #expect(result.push == [newer])
  }

  @Test("an account entry beats one this device has only just found")
  func accountBeatsJustFound() {
    let found = changed(sampleEntry()) { entry in entry.updatedAt = 0 }
    let read = changed(found) { entry in
      entry.read = true
      entry.updatedAt = 5
    }
    let result = mergeEntries(
      [found.id: found], [(found.id, entryDocument(read))], droppedFeeds: [])
    #expect(result.pull == [read])
    #expect(result.push == [])
  }

  @Test("skips new entries of unsubscribed feeds")
  func skipsUnsubscribed() {
    let result = mergeEntries(
      [:],
      [("gone", entryDocument(changed(sampleEntry()) { entry in entry.feedId = "gone-feed" }))],
      droppedFeeds: droppedFeedIds(["feed:gone-feed", "settings:all"]))
    #expect(result.pull == [])
  }

  @Test("pulls newer, pushes newer records and removals")
  func recordMerge() {
    let local: [String: Int64] = ["old": 1, "new": 5]
    let result = mergeRecords(
      local,
      timeOf: { time in time },
      tombstones: ["gone": 9],
      remote: [
        ("old", version(2)), ("new", version(3)), ("gone", version(4)),
        ("elsewhere", version(1, deleted: true)),
      ])
    #expect(result.pull.map(\.key) == ["old"])
    #expect(result.pull.map(\.document) == [version(2)])
    #expect(keys(result.push) == ["new"])
    #expect(result.push.map(\.value) == [5])
    #expect(result.pushRemoved.map(\.key) == ["gone"])
    #expect(result.pushRemoved.map(\.removedAt) == [9])
  }

  @Test("a complete listing sends records the account lacks")
  func completeListing() {
    let result = mergeRecords(
      ["listed": Int64(1), "missing": 1],
      timeOf: { time in time },
      tombstones: [:],
      remote: [("listed", version(1))],
      present: ["listed"])
    #expect(keys(result.push) == ["missing"])
    #expect(result.push.map(\.value) == [1])
  }

  @Test("unknownRemovals keeps account removals this device never had")
  func unknownRemovalsKept() {
    let removals = unknownRemovals(
      ["kept"],
      ["known": 1],
      [
        ("kept", version(2, deleted: true)), ("known", version(3, deleted: true)),
        ("live", version(4)), ("never", version(5, deleted: true)),
      ])
    #expect(removals == ["never": 5])
  }

  @Test("tombstonesOf strips the prefix")
  func tombstonesStripped() {
    #expect(tombstonesOf(["feed:a": 1, "settings:all": 2], prefix: "feed:") == ["a": 1])
  }

  @Test("only entries of feeds still subscribed are uploaded")
  func subscribedOnly() {
    let kept = changed(sampleEntry()) { entry in
      entry.id = "kept"
      entry.feedId = "live"
    }
    let removed = changed(sampleEntry()) { entry in
      entry.id = "removed"
      entry.feedId = "gone"
    }
    let orphan = changed(sampleEntry()) { entry in
      entry.id = "orphan"
      entry.feedId = "unknown"
    }
    #expect(
      subscribedEntries(
        [kept, removed, orphan], feedIds: ["live", "gone"], tombstones: ["feed:gone": 5])
        == [kept])
  }
}
