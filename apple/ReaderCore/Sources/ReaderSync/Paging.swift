import ReaderCore

private let dayMs: Int64 = 24 * 60 * 60 * 1000

/// Days of entries a new device loads before anything older.
public let recentDays = 90

/// Entries read from the account per page.
public let pageSize = 500

/// Most ids one Firestore `in` query takes.
public let inLimit = 30

/// Most writes in one Firestore batch.
public let batchLimit = 500

/// Where a page of entries, newest first, ended.
public struct PageCursor: Sendable, Equatable {
  /// Date of the last entry read.
  public var published: Int64
  /// Id of the last entry read.
  public var id: String

  /// A cursor after the entry `id`, dated `published`.
  public init(published: Int64, id: String) {
    self.published = published
    self.id = id
  }
}

/// Earliest publish time that still counts as recent.
public func recentCutoff(_ now: Int64) -> Int64 {
  now - Int64(recentDays) * dayMs
}

/// Publish times a page settles, newest first; `low` is exclusive, nil for everything older.
public struct SettledRange: Sendable, Equatable {
  /// Exclusive lower bound; nil when the page was the last.
  public var low: Int64?
  /// Inclusive upper bound; nil for no bound.
  public var high: Int64?

  /// The times above `low` up to `high`.
  public init(low: Int64?, high: Int64?) {
    self.low = low
    self.high = high
  }
}

/// Publish times a page settles, newest first: `upper` down to just above the last item's time,
/// or everything when the page was the last.
///
/// Items sharing the last time may run onto the next page, so that time stays open.
public func settledRange(_ upper: Int64?, _ page: [Int64], pageSize: Int) -> SettledRange {
  let low = page.count < pageSize ? nil : page.last
  return SettledRange(low: low, high: upper)
}

/// Local entries in a settled range that the account did not list.
public func unlisted(_ local: [Entry], seen: Set<String>, range: SettledRange) -> [Entry] {
  local.filter { entry in
    (range.low.map { low in entry.published > low } ?? true)
      && (range.high.map { high in entry.published <= high } ?? true)
      && !seen.contains(entry.id)
  }
}

/// Most UTF-16 code units a shared body may have; `firebase/firestore.rules` has the same cap.
public let bodyMaxChars = 250_000

/// Collection of shared article bodies.
public let bodiesCollection = "bodies"

/// The hash a body is stored under: hex SHA-256 of its text; empty for no text.
public func bodyHash(_ body: String) -> String {
  body.isEmpty ? "" : sha256Hex(body)
}

/// Whether a body may be shared: not empty and under the size cap.
public func shareable(_ body: String) -> Bool {
  !body.isEmpty && body.utf16.count <= bodyMaxChars
}

/// Whether downloaded text is really the body stored under a hash.
public func matches(hash: String, body: String) -> Bool {
  !hash.isEmpty && bodyHash(body) == hash
}
