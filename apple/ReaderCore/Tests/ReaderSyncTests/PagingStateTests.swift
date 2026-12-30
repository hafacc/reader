import ReaderCore
import Testing

@testable import ReaderSync

struct PagingStateTests {
  @Test("recent means the last 90 days")
  func recentWindow() {
    #expect(recentCutoff(90 * 24 * 60 * 60 * 1000) == 0)
  }

  @Test("a full page leaves its last time open")
  func fullPage() {
    #expect(settledRange(50, [40, 30], pageSize: 2) == SettledRange(low: 30, high: 50))
  }

  @Test("a short page settles everything older")
  func shortPage() {
    #expect(settledRange(50, [40], pageSize: 2).low == nil)
  }

  @Test("unlisted finds local entries the account lacks in the range")
  func unlistedInRange() {
    let entries = [Int64(10), 30, 40, 60].map { published in
      changed(sampleEntry()) { entry in
        entry.id = "at-\(published)"
        entry.published = published
      }
    }
    #expect(unlisted(entries, seen: ["at-40"], range: SettledRange(low: 30, high: 50)).isEmpty)
    #expect(
      unlisted(entries, seen: ["at-40"], range: SettledRange(low: nil, high: 50)).map(\.id)
        == ["at-10", "at-30"])
  }

  @Test("hash is hex SHA-256 of the text")
  func hashIsSha256() {
    #expect(bodyHash("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(bodyHash("") == "")
  }

  @Test("downloads are checked against their hash")
  func downloadsChecked() {
    let hash = bodyHash("<p>Hello</p>")
    #expect(matches(hash: hash, body: "<p>Hello</p>"))
    #expect(!matches(hash: hash, body: "<p>Forged</p>"))
    #expect(!matches(hash: "", body: ""))
  }

  @Test("size caps")
  func sizeCaps() {
    #expect(!shareable(""))
    #expect(shareable(String(repeating: "a", count: bodyMaxChars)))
    #expect(!shareable(String(repeating: "a", count: bodyMaxChars + 1)))
    #expect(!shareable(String(repeating: "😀", count: bodyMaxChars / 2 + 1)))
  }

  @Test("state round trip")
  func stateRoundTrip() {
    let state = SyncState(
      cursor: 5,
      merged: true,
      page: PageCursor(published: 3, id: "x"),
      pending: ["a"],
      bodies: ["b"],
      account: AccountDocument(retentionDays: 90, updatedAt: 7, stampedDays: 30),
      restamp: Restamp(retentionDays: 90, chosenAt: 7, after: "e")
    )
    #expect(parseState(state.toText()) == state)
  }

  @Test("anything unreadable starts over")
  func unreadableStartsOver() {
    #expect(parseState(nil) == SyncState())
    #expect(parseState("{") == SyncState())
    #expect(parseState(#"{"cursor":"x","pending":[1,"b"]}"#) == SyncState(pending: ["b"]))
  }

  @Test("each account has its own key")
  func ownKey() {
    #expect(stateKey("one") != stateKey("two"))
  }

  @Test("the entry listener starts an overlap before the cursor")
  func listenerOverlap() {
    #expect(listenFrom(7000, overlap: 1000) == 6000)
    #expect(listenFrom(500, overlap: 1000) == 0)
    #expect(listenFrom(0, overlap: 1000) == 0)
  }

  @Test("feeds the account lacks are found, unless it follows none")
  func missingFeedsFound() {
    let feeds = ["a", "b", "c"].map { id in
      Feed(
        id: id, url: "https://\(id).example/feed", title: id, siteUrl: "", icon: "",
        renamed: false, folder: "", error: "", updatedAt: 1)
    }
    #expect(missingFeeds(feeds, followed: ["a", "x"]) == ["b", "c"])
    #expect(missingFeeds(feeds, followed: ["a", "b", "c", "x"]).isEmpty)
    #expect(missingFeeds(feeds, followed: []).isEmpty)
    #expect(missingFeeds([], followed: ["a"]).isEmpty)
  }
}
