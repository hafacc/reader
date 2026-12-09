import ReaderCore
import Testing

@testable import ReaderSync

private let day: Int64 = 24 * 60 * 60 * 1000

struct DocumentsTests {
  @Test("text is cut to the account's limits without splitting a character")
  func cutToLimits() {
    #expect(cutText("ab\u{1F600}", 3) == "ab")
    #expect(cutText("ab\u{1F600}c", 4) == "ab\u{1F600}")
    let long = String(repeating: "x", count: FieldLimits.address + 1)
    let feed = subscriptionDocument(
      changed(sampleFeed()) { feed in
        feed.title = String(repeating: "t", count: 3000)
        feed.folder = String(repeating: "f", count: 3000)
        feed.icon = long
        feed.siteUrl = long
      })
    #expect(feed.title.count == FieldLimits.title)
    #expect(feed.folder.count == FieldLimits.folder)
    #expect(feed.icon == "")
    #expect(feed.siteUrl == "")
    let entry = entryDocument(
      changed(sampleEntry()) { entry in
        entry.author = String(repeating: "a", count: 3000)
        entry.excerpt = String(repeating: "e", count: 3000)
        entry.summary = String(repeating: "s", count: 30_000)
        entry.categories = (0..<150).map { index in "topic \(index)" }
        entry.url = long
        entry.imageUrl = long
      })
    #expect(entry.author.count == FieldLimits.author)
    #expect(entry.excerpt.count == FieldLimits.excerpt)
    #expect(entry.summary.count == FieldLimits.summary)
    #expect(entry.categories.count == FieldLimits.categories)
    #expect(entry.url == "")
    #expect(entry.imageUrl == "")
    let words = (0..<600).map { index in "word \(index)" }
    let settings = settingsDocument(
      "all",
      SavedSettings(
        ViewSettings(sort: .newest, hideWords: words, onlyWords: words, offTopics: words),
        updatedAt: 1),
      updatedAt: 1)
    #expect(settings.hideWords.count == FieldLimits.words)
    #expect(settings.onlyWords.count == FieldLimits.words)
    #expect(settings.offTopics.count == FieldLimits.words)
  }

  @Test("subscriptions round trip keeps this device's own fields")
  func subscriptionRoundTrip() {
    let feed = changed(sampleFeed()) { feed in
      feed.folder = "News"
      feed.renamed = true
    }
    let document = subscriptionDocument(feed)
    #expect(!document.deleted)
    let broken = changed(feed) { feed in feed.error = "broken" }
    #expect(feedFromDocument(feed.id, document, local: broken) == broken)
  }

  @Test("another device's change keeps this device's own name, site and picture")
  func ownFieldsKept() {
    let local = changed(sampleFeed()) { feed in
      feed.title = "New name"
      feed.siteUrl = "https://a.example/"
      feed.icon = "https://a.example/icon.png"
    }
    let older = subscriptionDocument(
      changed(sampleFeed()) { feed in
        feed.title = "Old name"
        feed.siteUrl = ""
        feed.icon = ""
        feed.folder = "News"
      })
    let back = feedFromDocument(local.id, older, local: local)
    #expect(back.title == "New name")
    #expect(back.siteUrl == "https://a.example/")
    #expect(back.icon == "https://a.example/icon.png")
    #expect(back.folder == "News")
  }

  @Test("a name given by hand on another device is taken")
  func handNameTaken() {
    let local = changed(sampleFeed()) { feed in feed.title = "Feed's own name" }
    let named = changed(sampleFeed()) { feed in
      feed.title = "My name"
      feed.renamed = true
    }
    let back = feedFromDocument(local.id, subscriptionDocument(named), local: local)
    #expect(back.title == "My name")
    #expect(back.renamed)
  }

  @Test("a key is kept only while its encoded document id fits Firestore's limit")
  func keyLimit() {
    #expect(storableKey("folder:News"))
    // 400 UTF-16 units, but each emoji is four bytes, encoded as twelve
    let wide = "folder:" + String(repeating: "\u{1F600}", count: 200)
    #expect(wide.utf16.count <= FieldLimits.key)
    #expect(!storableKey(wide))
  }

  @Test("a feed new to this device has no problem shown")
  func newFeedNoProblem() {
    #expect(feedFromDocument("feed-1", subscriptionDocument(sampleFeed())).error == "")
  }

  @Test("tombstones parse and carry no feed")
  func tombstonesParse() {
    #expect(parseSubscription(subscriptionTombstone(7).toFields()) == subscriptionTombstone(7))
  }

  @Test("documents without a time or address are rejected")
  func missingTimeOrAddress() {
    #expect(parseSubscription(["url": "https://a"]) == nil)
    #expect(parseSubscription(["updatedAt": Int64(1), "url": ""]) == nil)
  }

  @Test("entries round trip")
  func entriesRoundTrip() {
    let entry = changed(sampleEntry()) { entry in
      entry.bodyHash = "abc"
      entry.starred = true
      entry.categorySchemes = ["https://example.com/subjects"]
      entry.sourceUrl = "https://news.example.net/"
    }
    let document = entryDocument(entry)
    #expect(document.expireAt == nil)
    #expect(entryFromDocument(entry.id, document) == entry)
    #expect(parseEntry(document.toFields()) == document)
  }

  @Test("a finite retention sets the expiry from when it was added")
  func finiteRetention() {
    let entry = changed(sampleEntry()) { entry in entry.addedAt = 0 }
    #expect(entryDocument(entry, retention: 30).expireAt == 30 * day)
  }

  @Test("starred entries and forever never expire")
  func neverExpire() {
    let starred = changed(sampleEntry()) { entry in entry.starred = true }
    #expect(entryDocument(starred, retention: 30).expireAt == nil)
    #expect(entryExpiry(0, starred: false, retention: nil) == nil)
    #expect(entryExpiry(0, starred: false, retention: 90) == day * 90)
  }

  @Test("a body outlives the longest retention by a week")
  func bodyOutlivesRetention() {
    #expect(bodyExpiry(30, now: 5) == 5 + day * 372)
    #expect(bodyExpiry(nil, now: 5) == nil)
  }

  @Test("a body may be gone once it is older than a body lasts")
  func bodyMayBeGoneAfterLife() {
    #expect(bodyMayBeGone(addedAt: 0, now: day * 372))
    #expect(!bodyMayBeGone(addedAt: 0, now: day * 372 - 1))
  }

  @Test("re-stamping changes only expiries that are wrong")
  func restampOnlyWrong() {
    let document = entryDocument(changed(sampleEntry()) { entry in entry.addedAt = 0 })
    #expect(restampedExpiry(document, current: nil, retention: 30) == .at(day * 30))
    #expect(restampedExpiry(document, current: day * 30, retention: 30) == nil)
    #expect(restampedExpiry(document, current: day * 30, retention: nil) == .clear)
    let starred = changed(document) { document in document.starred = true }
    #expect(restampedExpiry(starred, current: day * 30, retention: 30) == .clear)
    #expect(restampedExpiry(document, current: nil, retention: nil) == nil)
  }

  @Test("account settings parse only offered choices and the newer copy wins")
  func accountSettings() {
    #expect(
      parseAccount(["retentionDays": Int64(90), "updatedAt": Int64(4)])
        == AccountDocument(retentionDays: 90, updatedAt: 4))
    #expect(
      parseAccount(["retentionDays": Int64(0), "updatedAt": Int64(4)])
        == AccountDocument(retentionDays: 0, updatedAt: 4))
    #expect(
      parseAccount(["retentionDays": Int64(30), "updatedAt": Int64(4), "stampedDays": Int64(90)])
        == AccountDocument(retentionDays: 30, updatedAt: 4, stampedDays: 90))
    #expect(
      parseAccount(["retentionDays": Int64(30), "updatedAt": Int64(4), "stampedDays": Int64(45)])
        == AccountDocument(retentionDays: 30, updatedAt: 4, stampedDays: 0))
    #expect(needsRestamp(AccountDocument(retentionDays: 30, updatedAt: 4, stampedDays: 0)))
    #expect(!needsRestamp(AccountDocument(retentionDays: 30, updatedAt: 4, stampedDays: 30)))
    #expect(parseAccount(["retentionDays": Int64(45), "updatedAt": Int64(4)]) == nil)
    #expect(parseAccount(["retentionDays": Int64(30)]) == nil)
    #expect(retentionFromDays(0) == nil)
    #expect(retentionFromDays(365) == 365)
    let local = AccountDocument(retentionDays: 30, updatedAt: 10)
    #expect(accountWinner(local, AccountDocument(retentionDays: 90, updatedAt: 11)) == .remote)
    #expect(accountWinner(local, AccountDocument(retentionDays: 90, updatedAt: 9)) == .local)
    #expect(accountWinner(local, nil) == .local)
    #expect(accountWinner(AccountDocument(retentionDays: 0, updatedAt: 0), nil) == .same)
  }

  @Test("bad fields fall back to defaults")
  func badFields() {
    let parsed = parseEntry([
      "feedId": "feed-1", "updatedAt": Int64(3), "categories": ["ok", 4] as [Any], "read": "yes",
      "published": Double.nan,
    ])
    #expect(parsed?.categories == ["ok"])
    // an older client's entry has no schemes or source
    #expect(parsed?.categorySchemes == [])
    #expect(parsed?.sourceUrl == "")
    #expect(parsed?.read == false)
    #expect(parsed?.published == 0)
    #expect(parsed?.dated == false)
  }

  @Test("an entry without a feed is rejected")
  func entryWithoutFeed() {
    #expect(parseEntry(["updatedAt": Int64(3)]) == nil)
  }

  @Test("settings round trip")
  func settingsRoundTrip() {
    let saved = SavedSettings(
      ViewSettings(sort: .oldest, hideWords: ["a"], onlyWords: [], offTopics: ["b"]),
      updatedAt: 4)
    let document = settingsDocument("folder:News", saved, updatedAt: 4)
    #expect(parseSettings(document.toFields()) == document)
    #expect(settingsFromDocument(document) == saved)
  }

  @Test("settings tombstones")
  func settingsTombstones() {
    let document = settingsDocument("all", nil, updatedAt: 8)
    #expect(document.deleted)
    #expect(document.updatedAt == 8)
  }

  @Test("document ids hold no slash")
  func documentIds() {
    #expect(settingsDocumentId("folder:A/B") == "folder%3AA%2FB")
    #expect(settingsDocumentId("feed:é") == "feed%3A%C3%A9")
  }

  @Test(
    "account feeds keep a plain http address, and their other addresses and entries are upgraded")
  func addressesUpgraded() {
    let feed = parseSubscription(
      subscriptionDocument(
        changed(sampleFeed()) { feed in
          feed.url = "http://old.example/rss"
          feed.siteUrl = "http://old.example/"
          feed.icon = "http://old.example/icon.png"
        }
      ).toFields())
    #expect(feed?.url == "http://old.example/rss")
    #expect(feed?.siteUrl == "https://old.example/")
    #expect(feed?.icon == "https://old.example/icon.png")
    let entry = parseEntry(
      entryDocument(
        changed(sampleEntry()) { entry in
          entry.url = "http://old.example/1"
          entry.imageUrl = "http://old.example/1.png"
        }
      ).toFields())
    #expect(entry?.url == "https://old.example/1")
    #expect(entry?.imageUrl == "https://old.example/1.png")
  }

  @Test("an account feed with no web address is dropped")
  func noWebAddress() {
    let feed = changed(sampleFeed()) { feed in feed.url = "ftp://old.example/rss" }
    #expect(parseSubscription(subscriptionDocument(feed).toFields()) == nil)
  }
}
