import Foundation
import ReaderCore

private let dayMs: Int64 = 24 * 60 * 60 * 1000

/// A view's settings with when they last changed, as they sync.
public struct SavedSettings: Sendable, Equatable {
  /// The settings.
  public var settings: ViewSettings
  /// When they last changed, by the changing device's clock.
  public var updatedAt: Int64

  /// `settings` as changed at `updatedAt`.
  public init(_ settings: ViewSettings, updatedAt: Int64) {
    self.settings = settings
    self.updatedAt = updatedAt
  }
}

/// A feed as stored at `users/{uid}/subscriptions/{feedId}`; a tombstone when deleted.
public struct SubscriptionDocument: Version, Sendable, Equatable {
  /// Feed address.
  public var url: String
  /// Name shown for the feed.
  public var title: String
  /// Group name; empty for none.
  public var folder: String
  /// Whether the person chose the name.
  public var renamed: Bool
  /// Picture address; empty for none.
  public var icon: String
  /// Site address; empty when unknown.
  public var siteUrl: String
  /// When it last changed, by the changing device's clock.
  public var updatedAt: Int64
  /// The feed was unsubscribed; the other fields are empty.
  public var deleted: Bool

  /// A document with every field given.
  public init(
    url: String, title: String, folder: String, renamed: Bool, icon: String, siteUrl: String,
    updatedAt: Int64, deleted: Bool
  ) {
    self.url = url
    self.title = title
    self.folder = folder
    self.renamed = renamed
    self.icon = icon
    self.siteUrl = siteUrl
    self.updatedAt = updatedAt
    self.deleted = deleted
  }
}

/// An article as stored at `users/{uid}/entries/{entryId}`.
public struct EntryDocument: Sendable, Equatable {
  /// Id of its feed.
  public var feedId: String
  /// The feed's id for the article.
  public var guid: String
  /// Headline.
  public var title: String
  /// Date, or when first seen if undated.
  public var published: Int64
  /// Whether the feed gave the date.
  public var dated: Bool
  /// Link to the original.
  public var url: String
  /// Writer; empty for none.
  public var author: String
  /// Lead picture address; empty for none.
  public var imageUrl: String
  /// Plain-text start of the article.
  public var excerpt: String
  /// The feed's own short description.
  public var summary: String
  /// Topics the feed lists.
  public var categories: [String]
  /// The scheme of each topic at the same index; empty for none. Missing from older clients'
  /// documents.
  public var categorySchemes: [String]
  /// Address of the story's source; empty for none. Missing from older clients' documents.
  public var sourceUrl: String
  /// Hash of the shared body; empty when unknown.
  public var bodyHash: String
  /// Whether it has been read.
  public var read: Bool
  /// Whether it is starred.
  public var starred: Bool
  /// When a device first saw it.
  public var addedAt: Int64
  /// When the read or starred mark last changed.
  public var updatedAt: Int64
  /// Milliseconds since the epoch after which Firestore may delete it; only with a finite
  /// retention.
  public var expireAt: Int64?

  /// A document with every field given.
  public init(
    feedId: String, guid: String, title: String, published: Int64, dated: Bool, url: String,
    author: String, imageUrl: String, excerpt: String, summary: String, categories: [String],
    categorySchemes: [String] = [], sourceUrl: String = "", bodyHash: String, read: Bool,
    starred: Bool, addedAt: Int64, updatedAt: Int64, expireAt: Int64? = nil
  ) {
    self.feedId = feedId
    self.guid = guid
    self.title = title
    self.published = published
    self.dated = dated
    self.url = url
    self.author = author
    self.imageUrl = imageUrl
    self.excerpt = excerpt
    self.summary = summary
    self.categories = categories
    self.categorySchemes = categorySchemes
    self.sourceUrl = sourceUrl
    self.bodyHash = bodyHash
    self.read = read
    self.starred = starred
    self.addedAt = addedAt
    self.updatedAt = updatedAt
    self.expireAt = expireAt
  }
}

/// A view's settings as stored at `users/{uid}/settings/{settingsDocumentId(key)}`.
public struct SettingsDocument: Version, Sendable, Equatable {
  /// The view key, since document ids cannot hold every character a key can.
  public var key: String
  /// Newest or oldest first.
  public var sort: Sort
  /// Words that hide articles.
  public var hideWords: [String]
  /// Words an article must have to show.
  public var onlyWords: [String]
  /// Topics turned off.
  public var offTopics: [String]
  /// When they last changed, by the changing device's clock.
  public var updatedAt: Int64
  /// The settings were removed; the lists are empty.
  public var deleted: Bool

  /// A document with every field given.
  public init(
    key: String, sort: Sort, hideWords: [String], onlyWords: [String], offTopics: [String],
    updatedAt: Int64, deleted: Bool
  ) {
    self.key = key
    self.sort = sort
    self.hideWords = hideWords
    self.onlyWords = onlyWords
    self.offTopics = offTopics
    self.updatedAt = updatedAt
    self.deleted = deleted
  }
}

/// The most the Firestore rules accept in a field (`firebase/firestore.rules`), as the web's
/// `FIELD_LIMITS`: UTF-16 units for text, items for lists.
///
/// Documents are cut to fit; a feed, entry or view whose identifying text is longer stays on this
/// device.
public enum FieldLimits {
  /// Feed, site, picture and article addresses.
  public static let address = 8192
  /// An article's id within its feed.
  public static let guid = 8192
  /// Feed names and headlines.
  public static let title = 2000
  /// Group names.
  public static let folder = 1000
  /// Writers.
  public static let author = 1000
  /// An article's start, for the list.
  public static let excerpt = 1000
  /// A feed's own description of an article.
  public static let summary = 20_000
  /// Topics per article.
  public static let categories = 100
  /// View keys.
  public static let key = 1100
  /// Words or topics per list.
  public static let words = 500
}

/// Text cut to at most `limit` UTF-16 units, never in the middle of a character.
public func cutText(_ source: String, _ limit: Int) -> String {
  let units = source.utf16
  var end = min(units.count, limit)
  if end >= 1 && end < units.count
    && UTF16.isLeadSurrogate(units[units.index(units.startIndex, offsetBy: end - 1)])
  {
    end -= 1
  }
  return end == units.count ? source : String(decoding: units.prefix(end), as: UTF16.self)
}

/// An address that fits the rules; empty when it is too long to keep.
private func fitAddress(_ address: String) -> String {
  address.utf16.count <= FieldLimits.address ? address : ""
}

/// Whether a feed's address is short enough for the account.
public func storableFeed(_ feed: Feed) -> Bool {
  feed.url.utf16.count <= FieldLimits.address
}

/// Whether an entry's guid is short enough for the account.
public func storableEntry(_ entry: Entry) -> Bool {
  entry.guid.utf16.count <= FieldLimits.guid
}

// Longest document id Firestore accepts, in bytes; an encoded id is plain ASCII, so one byte a
// character.
private let documentIdBytes = 1500

/// Whether a view key is short enough for the account, both as itself and as its encoded document
/// id.
public func storableKey(_ key: String) -> Bool {
  key.utf16.count <= FieldLimits.key && settingsDocumentId(key).utf8.count <= documentIdBytes
}

/// How long entries are kept in the account: a number of days, or nil for forever.
public typealias RetentionDays = Int?

/// The retention choices, shortest first; forever, the default, last.
public let retentionChoices: [RetentionDays] = [30, 90, 365, nil]

// How long a body outlives the longest finite retention, so an entry never outlives its text.
private let bodyGraceDays = 7

/// Document id, in `users/{uid}/settings`, of the account's own settings; no view key encodes to
/// it.
public let accountSettingsId = "account"

/// The account's own settings, as stored at `users/{uid}/settings/account`.
public struct AccountDocument: Sendable, Equatable {
  /// Days entries are kept in the account; 0 for forever.
  public var retentionDays: Int
  /// When the setting last changed, on the changing device's clock.
  public var updatedAt: Int64
  /// The retention, in days, the account's entries were last all stamped with; 0 for forever.
  public var stampedDays: Int

  /// The settings `retentionDays`, changed at `updatedAt`, with entries stamped with
  /// `stampedDays`.
  public init(retentionDays: Int, updatedAt: Int64, stampedDays: Int = 0) {
    self.retentionDays = retentionDays
    self.updatedAt = updatedAt
    self.stampedDays = stampedDays
  }
}

/// Whether a stored number of days is a retention the rules accept: 0 or an offered choice.
private func offeredDays(_ days: Int?) -> Bool {
  if let days {
    days == 0 || retentionChoices.contains(days)
  } else {
    false
  }
}

/// A stored number, unless it is missing, not a number, or a true or false.
func numericValue(_ value: Any?) -> NSNumber? {
  if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
    number
  } else {
    nil
  }
}

/// A floating-point number as a whole one, clamped to `Int64` as Kotlin's `toLong` does.
func clampedInt64(_ value: Double) -> Int64 {
  if value.isNaN {
    0
  } else if value >= Double(Int64.max) {
    Int64.max
  } else if value <= Double(Int64.min) {
    Int64.min
  } else {
    Int64(value)
  }
}

private func wholeNumber(_ value: Any?) -> Int? {
  if let number = numericValue(value)?.doubleValue, number == number.rounded(.down),
    abs(number) < Double(Int32.max)
  {
    Int(number)
  } else {
    nil
  }
}

/// Whether the account's entries still have to be stamped with its retention.
public func needsRestamp(_ account: AccountDocument) -> Bool {
  account.retentionDays != account.stampedDays
}

/// A retention as its stored number of days; 0 for forever.
public func retentionDays(_ retention: RetentionDays) -> Int {
  retention ?? 0
}

/// A retention from its stored number of days; anything not offered is forever.
public func retentionFromDays(_ days: Int) -> RetentionDays {
  retentionChoices.first { choice in choice == days } ?? nil
}

/// Read the account settings document, or nil when it is not one the rules allow.
public func parseAccount(_ fields: [String: Any]) -> AccountDocument? {
  let days = wholeNumber(fields["retentionDays"])
  let updatedAt = numericValue(fields["updatedAt"])
  let stamped = wholeNumber(fields["stampedDays"])
  if let days, offeredDays(days), let updatedAt {
    // a document from before stamps were recorded: nothing was stamped yet
    return AccountDocument(
      retentionDays: days, updatedAt: updatedAt.int64Value,
      stampedDays: offeredDays(stamped) ? stamped ?? 0 : 0)
  } else {
    return nil
  }
}

/// Which copy of the account settings wins.
public enum AccountWinner: Sendable, Equatable {
  /// The account's, which is newer.
  case remote

  /// This device's, which is newer and set here.
  case local

  /// Neither; they agree.
  case same
}

/// Which copy of the account settings wins, last write wins; a missing account copy loses to any
/// set here.
public func accountWinner(_ local: AccountDocument, _ remote: AccountDocument?) -> AccountWinner {
  let remoteAt = remote?.updatedAt ?? 0
  if remote != nil && remoteAt > local.updatedAt {
    return .remote
  } else if local.updatedAt > remoteAt {
    return .local
  } else {
    return .same
  }
}

/// When an entry leaves the account: `addedAt` plus the retention; never for a starred entry or
/// under forever.
public func entryExpiry(_ addedAt: Int64, starred: Bool, retention: RetentionDays) -> Int64? {
  if let retention, !starred {
    addedAt + Int64(retention) * dayMs
  } else {
    nil
  }
}

/// The longest finite retention offered, in days.
private func longestRetentionDays() -> Int {
  retentionChoices.map(retentionDays).max() ?? 0
}

/// When a body uploaded at `now` leaves the account: after the longest finite retention offered
/// plus a week; never when this account keeps entries forever.
public func bodyExpiry(_ retention: RetentionDays, now: Int64) -> Int64? {
  retention == nil ? nil : now + Int64(longestRetentionDays() + bodyGraceDays) * dayMs
}

/// Whether an article's body may have expired from the account: it was added at least as long ago
/// as a body lasts there (the longest retention plus a week).
public func bodyMayBeGone(addedAt: Int64, now: Int64) -> Bool {
  now - addedAt >= Int64(longestRetentionDays() + bodyGraceDays) * dayMs
}

/// A change to an account entry's expiry.
public enum ExpiryChange: Sendable, Equatable {
  /// Expire at this time, in milliseconds since the epoch.
  case at(Int64)

  /// Never expire: remove the field.
  case clear
}

/// The change an account entry's expiry, now `current`, needs under a retention; nil when it is
/// right already.
public func restampedExpiry(
  _ document: EntryDocument, current: Int64?, retention: RetentionDays
) -> ExpiryChange? {
  let wanted = entryExpiry(document.addedAt, starred: document.starred, retention: retention)
  if wanted == current {
    return nil
  } else if let wanted {
    return .at(wanted)
  } else {
    return .clear
  }
}

/// The fields of a feed that sync between devices.
public func subscriptionDocument(_ feed: Feed) -> SubscriptionDocument {
  SubscriptionDocument(
    url: feed.url,
    title: cutText(feed.title, FieldLimits.title),
    folder: cutText(feed.folder, FieldLimits.folder),
    renamed: feed.renamed,
    icon: fitAddress(feed.icon),
    siteUrl: fitAddress(feed.siteUrl),
    updatedAt: feed.updatedAt,
    deleted: false
  )
}

/// The document that records an unsubscribe.
public func subscriptionTombstone(_ updatedAt: Int64) -> SubscriptionDocument {
  SubscriptionDocument(
    url: "", title: "", folder: "", renamed: false, icon: "", siteUrl: "", updatedAt: updatedAt,
    deleted: true)
}

/// A feed from its document, keeping this device's own fields from `local` when given.
///
/// Each device reads the feed's own name, site and picture itself, so a change from another device
/// (such as a new group) does not replace them with that device's older copy: the name is taken
/// only when someone named the feed by hand, and the site and picture only when this device has
/// none.
public func feedFromDocument(_ id: String, _ stored: SubscriptionDocument, local: Feed? = nil)
  -> Feed
{
  let keepName = local != nil && !stored.renamed
  var feed = Feed(
    id: id,
    url: stored.url,
    title: keepName ? local?.title ?? stored.title : stored.title,
    siteUrl: local.map(\.siteUrl).flatMap { site in site.isEmpty ? nil : site } ?? stored.siteUrl,
    icon: local.map(\.icon).flatMap { icon in icon.isEmpty ? nil : icon } ?? stored.icon,
    renamed: keepName ? local?.renamed ?? stored.renamed : stored.renamed,
    folder: stored.folder,
    error: local?.error ?? "",
    updatedAt: stored.updatedAt
  )
  if let local {
    feed.schedule = local.schedule
  }
  return feed
}

/// An entry's document; `expireAt` is set only when `retention` is finite and the entry is not
/// starred.
public func entryDocument(_ entry: Entry, retention: RetentionDays = nil) -> EntryDocument {
  EntryDocument(
    feedId: entry.feedId,
    guid: entry.guid,
    title: cutText(entry.title, FieldLimits.title),
    published: entry.published,
    dated: entry.dated,
    url: fitAddress(entry.url),
    author: cutText(entry.author, FieldLimits.author),
    imageUrl: fitAddress(entry.imageUrl),
    excerpt: cutText(entry.excerpt, FieldLimits.excerpt),
    summary: cutText(entry.summary, FieldLimits.summary),
    categories: Array(entry.categories.prefix(FieldLimits.categories)),
    categorySchemes: entry.categorySchemes.prefix(FieldLimits.categories).map(fitAddress),
    sourceUrl: fitAddress(entry.sourceUrl),
    bodyHash: entry.bodyHash,
    read: entry.read,
    starred: entry.starred,
    addedAt: entry.addedAt,
    updatedAt: entry.updatedAt,
    expireAt: entryExpiry(entry.addedAt, starred: entry.starred, retention: retention)
  )
}

/// An entry from its document.
public func entryFromDocument(_ id: String, _ stored: EntryDocument) -> Entry {
  Entry(
    id: id,
    feedId: stored.feedId,
    guid: stored.guid,
    title: stored.title,
    url: stored.url,
    published: stored.published,
    dated: stored.dated,
    author: stored.author,
    imageUrl: stored.imageUrl,
    excerpt: stored.excerpt,
    summary: stored.summary,
    categories: stored.categories,
    read: stored.read,
    starred: stored.starred,
    addedAt: stored.addedAt,
    position: 0,
    bodyHash: stored.bodyHash,
    updatedAt: stored.updatedAt,
    categorySchemes: stored.categorySchemes,
    sourceUrl: stored.sourceUrl
  )
}

/// A settings document; `saved` nil makes a tombstone.
public func settingsDocument(_ key: String, _ saved: SavedSettings?, updatedAt: Int64)
  -> SettingsDocument
{
  SettingsDocument(
    key: key,
    sort: saved?.settings.sort ?? defaultSettings.sort,
    hideWords: Array(saved?.settings.hideWords.prefix(FieldLimits.words) ?? []),
    onlyWords: Array(saved?.settings.onlyWords.prefix(FieldLimits.words) ?? []),
    offTopics: Array(saved?.settings.offTopics.prefix(FieldLimits.words) ?? []),
    updatedAt: updatedAt,
    deleted: saved == nil
  )
}

/// Saved settings from their document.
public func settingsFromDocument(_ stored: SettingsDocument) -> SavedSettings {
  SavedSettings(
    ViewSettings(
      sort: stored.sort, hideWords: stored.hideWords, onlyWords: stored.onlyWords,
      offTopics: stored.offTopics),
    updatedAt: stored.updatedAt)
}

private let unreserved = Set(
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()".utf8)

/// A Firestore document id for a view key, encoded as a browser's `encodeURIComponent` does; ids
/// may not contain a slash.
public func settingsDocumentId(_ key: String) -> String {
  var encoded = ""
  for byte in key.utf8 {
    if unreserved.contains(byte) {
      encoded.append(Character(Unicode.Scalar(byte)))
    } else {
      encoded.append(String(format: "%%%02X", byte))
    }
  }
  return encoded
}

private func text(_ fields: [String: Any], _ name: String) -> String {
  fields[name] as? String ?? ""
}

private func number(_ fields: [String: Any], _ name: String) -> Int64 {
  if let value = numericValue(fields[name])?.doubleValue, value.isFinite {
    clampedInt64(value)
  } else {
    0
  }
}

private func flag(_ fields: [String: Any], _ name: String) -> Bool {
  if let value = fields[name] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() {
    value.boolValue
  } else {
    false
  }
}

private func texts(_ fields: [String: Any], _ name: String) -> [String] {
  (fields[name] as? [Any])?.compactMap { item in item as? String } ?? []
}

private func hasTime(_ fields: [String: Any]) -> Bool {
  numericValue(fields["updatedAt"]) != nil
}

/// Read a subscription document, or nil when it lacks its timestamp or, live, its address.
public func parseSubscription(_ fields: [String: Any]) -> SubscriptionDocument? {
  if hasTime(fields) {
    let stored = SubscriptionDocument(
      // a plain http feed is kept as http, to be tried over https before any fetch; other
      // addresses are dropped
      url: webAddress(text(fields, "url")),
      title: text(fields, "title"),
      folder: text(fields, "folder"),
      renamed: flag(fields, "renamed"),
      icon: upgradedAddress(text(fields, "icon")),
      siteUrl: upgradedAddress(text(fields, "siteUrl")),
      updatedAt: number(fields, "updatedAt"),
      deleted: flag(fields, "deleted")
    )
    return !stored.deleted && stored.url.isEmpty ? nil : stored
  } else {
    return nil
  }
}

/// Read an entry document, or nil when it lacks its feed or timestamp.
public func parseEntry(_ fields: [String: Any]) -> EntryDocument? {
  if hasTime(fields) && !text(fields, "feedId").isEmpty {
    EntryDocument(
      feedId: text(fields, "feedId"),
      guid: text(fields, "guid"),
      title: text(fields, "title"),
      published: number(fields, "published"),
      dated: flag(fields, "dated"),
      url: upgradedAddress(text(fields, "url")),
      author: text(fields, "author"),
      imageUrl: upgradedAddress(text(fields, "imageUrl")),
      excerpt: text(fields, "excerpt"),
      summary: text(fields, "summary"),
      categories: texts(fields, "categories"),
      categorySchemes: texts(fields, "categorySchemes"),
      sourceUrl: upgradedAddress(text(fields, "sourceUrl")),
      bodyHash: text(fields, "bodyHash"),
      read: flag(fields, "read"),
      starred: flag(fields, "starred"),
      addedAt: number(fields, "addedAt"),
      updatedAt: number(fields, "updatedAt")
    )
  } else {
    nil
  }
}

/// Read a settings document, or nil when it lacks its key or timestamp.
public func parseSettings(_ fields: [String: Any]) -> SettingsDocument? {
  if hasTime(fields) && !text(fields, "key").isEmpty {
    SettingsDocument(
      key: text(fields, "key"),
      sort: fields["sort"] as? String == "oldest" ? .oldest : .newest,
      hideWords: texts(fields, "hideWords"),
      onlyWords: texts(fields, "onlyWords"),
      offTopics: texts(fields, "offTopics"),
      updatedAt: number(fields, "updatedAt"),
      deleted: flag(fields, "deleted")
    )
  } else {
    nil
  }
}

extension SubscriptionDocument {
  /// The document's fields as stored.
  public func toFields() -> [String: Any] {
    [
      "url": url, "title": title, "folder": folder, "renamed": renamed, "icon": icon,
      "siteUrl": siteUrl, "updatedAt": updatedAt, "deleted": deleted,
    ]
  }
}

extension SettingsDocument {
  /// The document's fields as stored.
  public func toFields() -> [String: Any] {
    [
      "key": key, "sort": sort == .oldest ? "oldest" : "newest", "hideWords": hideWords,
      "onlyWords": onlyWords, "offTopics": offTopics, "updatedAt": updatedAt, "deleted": deleted,
    ]
  }
}

extension EntryDocument {
  /// The document's fields as stored: no `bodyHash` when it is empty (a merge then keeps the
  /// account's), and `expireAt` only when set; the caller turns `expireAt` into a timestamp.
  public func toFields() -> [String: Any] {
    var fields: [String: Any] = [
      "feedId": feedId, "guid": guid, "title": title, "published": published, "dated": dated,
      "url": url, "author": author, "imageUrl": imageUrl, "excerpt": excerpt, "summary": summary,
      "categories": categories, "categorySchemes": categorySchemes, "sourceUrl": sourceUrl,
      "read": read, "starred": starred, "addedAt": addedAt, "updatedAt": updatedAt,
    ]
    if !bodyHash.isEmpty {
      fields["bodyHash"] = bodyHash
    }
    if let expireAt {
      fields["expireAt"] = expireAt
    }
    return fields
  }
}
