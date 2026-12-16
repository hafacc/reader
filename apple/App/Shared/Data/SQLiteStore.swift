import Foundation
import ReaderCore
import ReaderState
import ReaderSync

/// The tables' version; until the first release a different one is wiped, not migrated.
let schemaVersion: Int64 = 1

// The same tables and columns as Android's Room database (`Database.kt`): lists and posting
// patterns as JSON text, flags as 0 or 1.
private let schema = """
  CREATE TABLE IF NOT EXISTS feeds (
    id TEXT NOT NULL PRIMARY KEY,
    url TEXT NOT NULL,
    title TEXT NOT NULL,
    siteUrl TEXT NOT NULL,
    icon TEXT NOT NULL,
    renamed INTEGER NOT NULL,
    folder TEXT NOT NULL,
    error TEXT NOT NULL,
    updatedAt INTEGER NOT NULL,
    etag TEXT NOT NULL,
    lastModified TEXT NOT NULL,
    alpha REAL NOT NULL,
    beta REAL NOT NULL,
    capacity INTEGER NOT NULL,
    pattern TEXT,
    nextFetch INTEGER NOT NULL,
    lastChecked INTEGER NOT NULL,
    hash TEXT NOT NULL,
    guids TEXT NOT NULL,
    details TEXT,
    failures INTEGER NOT NULL,
    problem TEXT NOT NULL
  );
  CREATE TABLE IF NOT EXISTS entries (
    id TEXT NOT NULL PRIMARY KEY,
    feedId TEXT NOT NULL,
    guid TEXT NOT NULL,
    title TEXT NOT NULL,
    url TEXT NOT NULL,
    published INTEGER NOT NULL,
    dated INTEGER NOT NULL,
    author TEXT NOT NULL,
    imageUrl TEXT NOT NULL,
    excerpt TEXT NOT NULL,
    summary TEXT NOT NULL,
    categories TEXT NOT NULL,
    read INTEGER NOT NULL,
    starred INTEGER NOT NULL,
    addedAt INTEGER NOT NULL,
    position INTEGER NOT NULL DEFAULT 0,
    bodyHash TEXT NOT NULL,
    updatedAt INTEGER NOT NULL,
    categorySchemes TEXT NOT NULL DEFAULT '[]',
    sourceUrl TEXT NOT NULL DEFAULT ''
  );
  CREATE INDEX IF NOT EXISTS index_entries_feedId ON entries (feedId);
  CREATE INDEX IF NOT EXISTS index_entries_addedAt ON entries (addedAt);
  CREATE TABLE IF NOT EXISTS bodies (
    entryId TEXT NOT NULL PRIMARY KEY,
    html TEXT NOT NULL
  );
  CREATE TABLE IF NOT EXISTS settings (
    key TEXT NOT NULL PRIMARY KEY,
    sort TEXT NOT NULL,
    hideWords TEXT NOT NULL,
    onlyWords TEXT NOT NULL,
    offTopics TEXT NOT NULL,
    updatedAt INTEGER NOT NULL
  );
  CREATE TABLE IF NOT EXISTS tombstones (
    key TEXT NOT NULL PRIMARY KEY,
    removedAt INTEGER NOT NULL
  );
  """

private let feedColumns = """
  id, url, title, siteUrl, icon, renamed, folder, error, updatedAt, etag, lastModified, alpha, \
  beta, capacity, pattern, nextFetch, lastChecked, hash, guids, details, failures, problem
  """

private let entryColumns = """
  id, feedId, guid, title, url, published, dated, author, imageUrl, excerpt, summary, \
  categories, read, starred, addedAt, position, bodyHash, updatedAt, categorySchemes, sourceUrl
  """

/// An upsert of every column: an existing row is updated in place, keeping its rowid, as Room's
/// `@Upsert` does, so entries keep the order they were first added in.
private func upsert(_ table: String, columns: String, key: String) -> String {
  let names = columns.split(separator: ",").map { name in name.trimmingCharacters(in: .whitespaces)
  }
  let placeholders = Array(repeating: "?", count: names.count).joined(separator: ", ")
  let updates = names.filter { name in name != key }.map { name in "\(name) = excluded.\(name)" }
  return """
    INSERT INTO \(table) (\(columns)) VALUES (\(placeholders))
    ON CONFLICT(\(key)) DO UPDATE SET \(updates.joined(separator: ", "))
    """
}

private let upsertFeed = upsert("feeds", columns: feedColumns, key: "id")
private let upsertEntry = upsert("entries", columns: entryColumns, key: "id")
private let upsertBody = upsert("bodies", columns: "entryId, html", key: "entryId")
private let upsertSettings = upsert(
  "settings", columns: "key, sort, hideWords, onlyWords, offTopics, updatedAt", key: "key")
private let upsertTombstone = upsert("tombstones", columns: "key, removedAt", key: "key")

private func listText(_ values: [String]) -> String {
  if values.isEmpty {
    return "[]"
  } else {
    let data = try? JSONSerialization.data(withJSONObject: values)
    return data.map { encoded in String(decoding: encoded, as: UTF8.self) } ?? "[]"
  }
}

private func list(_ text: String) -> [String] {
  if text == "[]" {
    []
  } else {
    (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String] ?? []
  }
}

private func patternText(_ pattern: PostingPattern?) -> String? {
  pattern.flatMap { counts in
    let bins = [
      "hourOfDay": counts.hourOfDay, "dayOfWeek": counts.dayOfWeek,
      "dayOfMonth": counts.dayOfMonth,
    ]
    return (try? JSONSerialization.data(withJSONObject: bins, options: [.sortedKeys]))
      .map { encoded in String(decoding: encoded, as: UTF8.self) }
  }
}

private func pattern(_ text: String?) -> PostingPattern? {
  text.flatMap { stored in
    (try? JSONSerialization.jsonObject(with: Data(stored.utf8))) as? [String: [Double]]
  }.map { bins in
    PostingPattern(
      hourOfDay: bins["hourOfDay"] ?? [], dayOfWeek: bins["dayOfWeek"] ?? [],
      dayOfMonth: bins["dayOfMonth"] ?? [])
  }
}

/// The reader's storage in a SQLite database, with the same tables as Android's Room database.
///
/// Its work runs on the actor, off the main actor, in write-ahead-log mode; saves of several rows
/// run in one transaction. The database lives in Application Support unless a path is given.
actor SQLiteStore: ReaderStore {
  private let connection: SQLiteConnection

  /// Where the app keeps its database: `reader.sqlite` in Application Support.
  static func defaultLocation() throws -> URL {
    let folder = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    return folder.appending(path: "reader.sqlite")
  }

  /// Open the database at `location`, creating its tables, or replacing them when they are from
  /// a version other than `version`; nil for one in memory.
  init(location: URL?, version wanted: Int64 = schemaVersion) throws {
    let opened = try SQLiteConnection(path: location?.path(percentEncoded: false) ?? ":memory:")
    try opened.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;")
    let version = try opened.integer("PRAGMA user_version")
    if version != wanted {
      try opened.transaction {
        if version != 0 {
          try opened.execute(
            """
            DROP TABLE IF EXISTS feeds; DROP TABLE IF EXISTS entries; DROP TABLE IF EXISTS bodies;
            DROP TABLE IF EXISTS settings; DROP TABLE IF EXISTS tombstones;
            """)
        }
        try opened.execute(schema)
        try opened.execute("PRAGMA user_version = \(wanted)")
      }
    }
    connection = opened
  }

  /// Open the app's database in Application Support.
  init() throws {
    try self.init(location: Self.defaultLocation())
  }

  func loadFeeds() throws -> [Feed] {
    let statement = try connection.statement("SELECT \(feedColumns) FROM feeds")
    defer { statement.reset() }
    var feeds: [Feed] = []
    while try statement.step() {
      let schedule = FeedSchedule(
        etag: statement.text(9),
        lastModified: statement.text(10),
        model: FeedModel(
          alpha: statement.double(11), beta: statement.double(12), capacity: statement.int(13),
          pattern: pattern(statement.optionalText(14))),
        nextFetch: statement.int64(15),
        lastChecked: statement.int64(16),
        hash: statement.text(17),
        guids: list(statement.text(18)),
        details: statement.optionalText(19),
        failures: statement.int(20),
        problem: statement.text(21))
      feeds.append(
        Feed(
          id: statement.text(0), url: statement.text(1), title: statement.text(2),
          siteUrl: statement.text(3), icon: statement.text(4), renamed: statement.bool(5),
          folder: statement.text(6), error: statement.text(7), schedule: schedule,
          updatedAt: statement.int64(8)))
    }
    return feeds
  }

  func loadEntries() throws -> [Entry] {
    let statement = try connection.statement(
      "SELECT \(entryColumns) FROM entries ORDER BY addedAt, rowid")
    defer { statement.reset() }
    var entries: [Entry] = []
    while try statement.step() {
      entries.append(
        Entry(
          id: statement.text(0), feedId: statement.text(1), guid: statement.text(2),
          title: statement.text(3), url: statement.text(4), published: statement.int64(5),
          dated: statement.bool(6), author: statement.text(7), imageUrl: statement.text(8),
          excerpt: statement.text(9), summary: statement.text(10),
          categories: list(statement.text(11)), read: statement.bool(12),
          starred: statement.bool(13), addedAt: statement.int64(14), position: statement.int(15),
          bodyHash: statement.text(16), updatedAt: statement.int64(17),
          categorySchemes: list(statement.text(18)), sourceUrl: statement.text(19)))
    }
    return entries
  }

  func loadSettings() throws -> [String: SavedSettings] {
    let statement = try connection.statement(
      "SELECT key, sort, hideWords, onlyWords, offTopics, updatedAt FROM settings")
    defer { statement.reset() }
    var settings: [String: SavedSettings] = [:]
    while try statement.step() {
      settings[statement.text(0)] = SavedSettings(
        ViewSettings(
          sort: statement.text(1) == "oldest" ? .oldest : .newest,
          hideWords: list(statement.text(2)), onlyWords: list(statement.text(3)),
          offTopics: list(statement.text(4))),
        updatedAt: statement.int64(5))
    }
    return settings
  }

  func putSettings(key: String, settings: ViewSettings, updatedAt: Int64) throws {
    let statement = try connection.statement(upsertSettings)
    try statement.bind(1, key)
    try statement.bind(2, settings.sort == .oldest ? "oldest" : "newest")
    try statement.bind(3, listText(settings.hideWords))
    try statement.bind(4, listText(settings.onlyWords))
    try statement.bind(5, listText(settings.offTopics))
    try statement.bind(6, updatedAt)
    try statement.run()
  }

  func deleteSettings(key: String) throws {
    let statement = try connection.statement("DELETE FROM settings WHERE key = ?")
    try statement.bind(1, key)
    try statement.run()
  }

  func putFeeds(_ feeds: [Feed]) throws {
    try connection.transaction {
      try writeFeeds(feeds)
    }
  }

  func deleteFeed(feedId: String) throws {
    try connection.transaction {
      for sql in [
        "DELETE FROM bodies WHERE entryId IN (SELECT id FROM entries WHERE feedId = ?)",
        "DELETE FROM entries WHERE feedId = ?",
        "DELETE FROM settings WHERE key = 'feed:' || ?",
        "DELETE FROM feeds WHERE id = ?",
      ] {
        let statement = try connection.statement(sql)
        try statement.bind(1, feedId)
        try statement.run()
      }
    }
  }

  func putEntries(_ entries: [Entry], bodies: [String: String]) throws {
    try connection.transaction {
      try writeEntries(entries, bodies: bodies)
    }
  }

  func updateEntries(_ entries: [Entry]) throws {
    try connection.transaction {
      try writeEntries(entries, bodies: nil)
    }
  }

  func getBody(entryId: String) throws -> String {
    let statement = try connection.statement("SELECT html FROM bodies WHERE entryId = ?")
    try statement.bind(1, entryId)
    defer { statement.reset() }
    return try statement.step() ? statement.text(0) : ""
  }

  func loadTombstones() throws -> [String: Int64] {
    let statement = try connection.statement("SELECT key, removedAt FROM tombstones")
    defer { statement.reset() }
    var tombstones: [String: Int64] = [:]
    while try statement.step() {
      tombstones[statement.text(0)] = statement.int64(1)
    }
    return tombstones
  }

  func putTombstones(_ tombstones: [String: Int64]) throws {
    try connection.transaction {
      let statement = try connection.statement(upsertTombstone)
      for (key, removedAt) in tombstones {
        try statement.bind(1, key)
        try statement.bind(2, removedAt)
        try statement.run()
      }
    }
  }

  func deleteTombstones(keys: [String]) throws {
    try connection.transaction {
      let statement = try connection.statement("DELETE FROM tombstones WHERE key = ?")
      for key in keys {
        try statement.bind(1, key)
        try statement.run()
      }
    }
  }

  func putBody(entryId: String, html: String) throws {
    try writeBody(entryId: entryId, html: html)
  }

  func clear() throws {
    try connection.transaction {
      try connection.execute(
        """
        DELETE FROM bodies; DELETE FROM entries; DELETE FROM feeds; DELETE FROM settings;
        DELETE FROM tombstones;
        """)
    }
  }

  func putChecks(feeds: [Feed], entries: [Entry], bodies: [String: String]) throws {
    try connection.transaction {
      try writeFeeds(feeds)
      try writeEntries(entries, bodies: bodies)
    }
  }

  private func writeFeeds(_ feeds: [Feed]) throws {
    let statement = try connection.statement(upsertFeed)
    for feed in feeds {
      let schedule = feed.schedule
      try statement.bind(1, feed.id)
      try statement.bind(2, feed.url)
      try statement.bind(3, feed.title)
      try statement.bind(4, feed.siteUrl)
      try statement.bind(5, feed.icon)
      try statement.bind(6, feed.renamed)
      try statement.bind(7, feed.folder)
      try statement.bind(8, feed.error)
      try statement.bind(9, feed.updatedAt)
      try statement.bind(10, schedule.etag)
      try statement.bind(11, schedule.lastModified)
      try statement.bind(12, schedule.model.alpha)
      try statement.bind(13, schedule.model.beta)
      try statement.bind(14, schedule.model.capacity)
      try statement.bind(15, patternText(schedule.model.pattern))
      try statement.bind(16, schedule.nextFetch)
      try statement.bind(17, schedule.lastChecked)
      try statement.bind(18, schedule.hash)
      try statement.bind(19, listText(schedule.guids))
      try statement.bind(20, schedule.details)
      try statement.bind(21, schedule.failures)
      try statement.bind(22, schedule.problem)
      try statement.run()
    }
  }

  /// Save entries, and with `bodies` given a body for each, empty when it has none there.
  private func writeEntries(_ entries: [Entry], bodies: [String: String]?) throws {
    let statement = try connection.statement(upsertEntry)
    for entry in entries {
      try statement.bind(1, entry.id)
      try statement.bind(2, entry.feedId)
      try statement.bind(3, entry.guid)
      try statement.bind(4, entry.title)
      try statement.bind(5, entry.url)
      try statement.bind(6, entry.published)
      try statement.bind(7, entry.dated)
      try statement.bind(8, entry.author)
      try statement.bind(9, entry.imageUrl)
      try statement.bind(10, entry.excerpt)
      try statement.bind(11, entry.summary)
      try statement.bind(12, listText(entry.categories))
      try statement.bind(13, entry.read)
      try statement.bind(14, entry.starred)
      try statement.bind(15, entry.addedAt)
      try statement.bind(16, entry.position)
      try statement.bind(17, entry.bodyHash)
      try statement.bind(18, entry.updatedAt)
      try statement.bind(19, listText(entry.categorySchemes))
      try statement.bind(20, entry.sourceUrl)
      try statement.run()
      if let bodies {
        try writeBody(entryId: entry.id, html: bodies[entry.id] ?? "")
      }
    }
  }

  private func writeBody(entryId: String, html: String) throws {
    let statement = try connection.statement(upsertBody)
    try statement.bind(1, entryId)
    try statement.bind(2, html)
    try statement.run()
  }
}
