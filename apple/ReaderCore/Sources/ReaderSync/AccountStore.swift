/// Account copies a listener saw, skipping this device's own unsent writes.
///
/// The first complete listing from the server names every document in `present`; later ones leave
/// it nil.
public struct Listing<Document: Sendable & Equatable>: Sendable, Equatable {
  /// Parsed account copies, by document key.
  public var remote: [(key: String, document: Document)]
  /// Every document the account has, when this listing is complete.
  public var present: Set<String>?

  /// A listing of `remote`, complete when `present` is given.
  public init(remote: [(key: String, document: Document)], present: Set<String>?) {
    self.remote = remote
    self.present = present
  }

  /// Whether two listings hold the same copies in the same order.
  public static func == (left: Self, right: Self) -> Bool {
    left.present == right.present
      && left.remote.elementsEqual(right.remote) { first, second in
        first.key == second.key && first.document == second.document
      }
  }
}

/// One changed entry from the entry listener.
public struct EntryChange: Sendable, Equatable {
  /// Entry id.
  public var id: String
  /// Its parsed document; nil when it cannot be read.
  public var document: EntryDocument?
  /// Server time of its last write, in milliseconds.
  public var syncedAt: Int64

  /// A change to the entry `id`.
  public init(id: String, document: EntryDocument?, syncedAt: Int64) {
    self.id = id
    self.document = document
    self.syncedAt = syncedAt
  }
}

/// Entries looked up by id: which exist, and the readable ones.
public struct IdLookup: Sendable, Equatable {
  /// Ids the account has.
  public var known: Set<String>
  /// Parsed documents of those.
  public var documents: [(id: String, document: EntryDocument)]

  /// A lookup that found `known`, of which `documents` could be read.
  public init(known: Set<String>, documents: [(id: String, document: EntryDocument)]) {
    self.known = known
    self.documents = documents
  }

  /// Whether two lookups found the same entries.
  public static func == (left: Self, right: Self) -> Bool {
    left.known == right.known
      && left.documents.elementsEqual(right.documents) { first, second in
        first.id == second.id && first.document == second.document
      }
  }
}

/// One document write; every write is stamped with the server time.
public enum DocumentWrite: Sendable, Equatable {
  /// A subscription or its tombstone at `users/{uid}/subscriptions/{id}`.
  case subscription(id: String, document: SubscriptionDocument)

  /// View settings or their tombstone at `users/{uid}/settings/{settingsDocumentId(key)}`; the
  /// document holds its key.
  case settings(SettingsDocument)

  /// An entry at `users/{uid}/entries/{id}`, merged into what is there or replacing it; a merge
  /// without `expireAt` removes the stored one.
  case entry(id: String, document: EntryDocument, merge: Bool)

  /// The account's own settings at `users/{uid}/settings/account`.
  case account(AccountDocument)
}

/// The account settings a settings listing found.
public struct AccountCopy: Sendable, Equatable {
  /// The parsed document; nil when the account has none (or none readable).
  public var document: AccountDocument?
  /// Whether the server said so, rather than this device's saved copy.
  public var fromServer: Bool

  /// A copy holding `document`.
  public init(document: AccountDocument?, fromServer: Bool = true) {
    self.document = document
    self.fromServer = fromServer
  }
}

/// An account entry as a pass applying the retention reads it.
public struct ExpiryRow: Sendable, Equatable {
  /// Entry id.
  public var id: String
  /// Its parsed document; nil when it cannot be read.
  public var document: EntryDocument?
  /// Its stored expiry, in milliseconds; nil for none.
  public var expireAt: Int64?

  /// The row of entry `id`.
  public init(id: String, document: EntryDocument?, expireAt: Int64?) {
    self.id = id
    self.document = document
    self.expireAt = expireAt
  }
}

/// A write the rules or the data refuse, which no retry fixes.
public struct RefusedWriteError: Error {
  /// What the store reported.
  public var cause: any Error

  /// A refusal reported as `cause`.
  public init(cause: any Error) {
    self.cause = cause
  }
}

/// Stops a listener.
public struct Stop: Sendable {
  private let action: @MainActor @Sendable () -> Void

  /// A stop that runs `action`.
  public init(_ action: @escaping @MainActor @Sendable () -> Void) {
    self.action = action
  }

  /// Stop listening.
  @MainActor
  public func stop() {
    action()
  }
}

/// One signed-in account's documents in Firestore, as sync uses them; the app implements it with
/// the Firebase SDK and tests with a fake.
///
/// Callbacks are called on the main actor.
@MainActor
public protocol AccountStore {
  /// Listen to `subscriptions`; `reconciled` says whether a complete listing has already been
  /// taken.
  func listenSubscriptions(
    reconciled: @escaping @MainActor @Sendable () -> Bool,
    onListing: @escaping @MainActor @Sendable (Listing<SubscriptionDocument>) -> Void,
    onError: @escaping @MainActor @Sendable (any Error) -> Void
  ) -> Stop

  /// Listen to `settings`: the views' keyed by view key, and the account's own; the account copy
  /// is nil while it is unknown (only cached, or with this device's write still unsent).
  func listenSettings(
    reconciled: @escaping @MainActor @Sendable () -> Bool,
    onListing: @escaping @MainActor @Sendable (Listing<SettingsDocument>, AccountCopy?) -> Void,
    onError: @escaping @MainActor @Sendable (any Error) -> Void
  ) -> Stop

  /// Ids of the feeds the account follows, read from the server; throws when it does not answer.
  func followedFeeds() async throws -> Set<String>

  /// The newest server write time among the account's entries, read from the server; zero for
  /// none.
  func newestEntrySyncedAt() async throws -> Int64

  /// Listen to entries written after `sinceMs` by the server's clock, with whether the changes
  /// come from the server rather than this device's cache; the first changes, and the first from
  /// the server, come even when there are none.
  func listenEntries(
    sinceMs: Int64,
    onChanges: @escaping @MainActor @Sendable ([EntryChange], Bool) -> Void,
    onError: @escaping @MainActor @Sendable (any Error) -> Void
  ) -> Stop

  /// A page of entries newest first, after `after`, read from the server.
  func readEntriesPage(after: PageCursor?, limit: Int) async throws -> [(
    id: String, document: EntryDocument
  )]

  /// Entries with these ids, at most `inLimit`, read from the server.
  func entriesWithIds(_ ids: [String]) async throws -> IdLookup

  /// A page of entries in document id order after `after` (empty for the first), read from the
  /// server.
  func readExpiryPage(after: String, limit: Int) async throws -> [ExpiryRow]

  /// Change only the `expireAt` of these entries, at most ``batchLimit``, leaving `syncedAt` alone,
  /// and once `finished` record that the account's entries all carry the retention of `choice`.
  ///
  /// All in one transaction, which writes nothing and gives false when the account's choice on the
  /// server is another by then.
  func setExpiries(
    choice: AccountDocument, _ changes: [(id: String, change: ExpiryChange)], finished: Bool
  ) async throws -> Bool

  /// Write documents in one batch, at most `batchLimit`; throws `RefusedWriteError` when the rules
  /// or the data refuse it.
  func commit(_ writes: [DocumentWrite]) async throws

  /// Delete the account's entries of a feed, as the server lists them.
  func deleteEntriesOfFeed(_ feedId: String) async throws

  /// Whether a shared body exists, asked of the server.
  func bodyExists(hash: String) async throws -> Bool

  /// Create a shared body, expiring at `expireAt` when given; throws `RefusedWriteError` when the
  /// rules or the data refuse it.
  func createBody(hash: String, text: String, expireAt: Int64?) async throws

  /// A shared body's text; empty when there is none.
  func readBody(hash: String) async throws -> String

  /// Wait until every write handed to the store has reached the server.
  func waitForPendingWrites() async throws

  /// Delete every subscription, entry and settings document of the account.
  func deleteAccountData() async throws
}

/// Small values sync keeps on this device.
@MainActor
public protocol SyncPreferences {
  /// A stored value, or nil.
  func get(_ key: String) -> String?

  /// Store a value; nil removes it.
  func set(_ key: String, _ value: String?)
}
