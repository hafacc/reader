import ReaderCore
import Testing

@testable import ReaderSync

struct OutboxTests {
  private let saved = SavedSettings(defaultSettings, updatedAt: 1)

  @Test("a failed write puts every change back")
  func failedWriteRestored() {
    var outbox = Outbox()
    outbox.add(
      LocalChange(
        feeds: [sampleFeed()],
        removedFeeds: ["gone": 3],
        entries: [
          changed(sampleEntry()) { entry in
            entry.read = true
            entry.updatedAt = 5
          }
        ],
        settings: ["all": saved],
        removedSettings: ["starred": 4]
      ))
    let taken = outbox.take(held: [])
    #expect(!outbox.hasQueued)
    outbox.restore(taken)
    #expect(outbox.take(held: []) == taken)
  }

  @Test("a change made during a failed write is kept over the older one")
  func newerChangeKept() {
    var outbox = Outbox()
    outbox.add(
      LocalChange(entries: [
        changed(sampleEntry()) { entry in
          entry.read = true
          entry.updatedAt = 5
        }
      ]))
    let taken = outbox.take(held: [])
    let unread = changed(sampleEntry()) { entry in
      entry.read = false
      entry.updatedAt = 6
    }
    outbox.add(LocalChange(removedFeeds: ["feed-1": 7], entries: [unread]))
    outbox.restore(changed(taken) { batch in batch.feeds = ["feed-1": sampleFeed()] })
    let again = outbox.take(held: [])
    #expect(Array(again.entries.values) == [unread])
    #expect(again.feeds.isEmpty)
    #expect(again.removedFeeds == ["feed-1": 7])
  }

  @Test("an entry still waiting to be uploaded stays queued")
  func pendingEntryStays() {
    var outbox = Outbox()
    outbox.add(LocalChange(entries: [sampleEntry()]))
    #expect(outbox.take(held: ["entry-1"]).entries.isEmpty)
    #expect(outbox.take(held: []).entries.count == 1)
  }
}
