import ReaderCore

/// How sync is doing, for the status shown in the app.
public enum SyncStatus: Sendable, Equatable {
  /// Signed out.
  case off

  /// Starting, or finding out who is signed in.
  case connecting

  /// Reading or writing.
  case syncing

  /// Everything sent and received.
  case synced

  /// No network; changes wait.
  case offline

  /// A read or write failed.
  case error

  /// Signed in, but this device has feeds the account lacks; waits for the person to choose.
  case waiting
}

/// What the sync engine tells the app about itself.
public struct SyncReport: Sendable, Equatable {
  /// How sync is doing.
  public var status: SyncStatus = .off
  /// The signed-in account's email; empty when signed out, or when the sign-in gave none.
  public var email = ""
  /// Whether entries older than the recent window are still being loaded.
  public var loadingOlder = false
  /// How long the signed-in account keeps entries; nil for forever.
  public var retention: RetentionDays = nil
  /// Address of the signed-in account's photo; empty when it has none.
  public var photoUrl = ""
  /// Whether the signed-in account's feeds have arrived from the server.
  public var feedsKnown = false
  /// Whether what the account had when this session began is stored here, all but entries older
  /// than the recent window; false when signed out.
  public var caughtUp = false
  /// Whether an account is signed in; its email can be empty even so.
  public var signedIn = false
  /// The signed-in account's name; empty when it gave none.
  public var name = ""
  /// The sign-ins connected to the account; empty when signed out.
  public var providers: Set<AccountProvider> = []

  /// A report with the given fields; signed out by default.
  public init(
    status: SyncStatus = .off,
    email: String = "",
    loadingOlder: Bool = false,
    retention: RetentionDays = nil,
    photoUrl: String = "",
    feedsKnown: Bool = false,
    caughtUp: Bool = false,
    signedIn: Bool = false,
    name: String = "",
    providers: Set<AccountProvider> = []
  ) {
    self.status = status
    self.email = email
    self.loadingOlder = loadingOlder
    self.retention = retention
    self.photoUrl = photoUrl
    self.feedsKnown = feedsKnown
    self.caughtUp = caughtUp
    self.signedIn = signedIn
    self.name = name
    self.providers = providers
  }
}

/// Everything stored on this device, as sync reads it.
public struct LocalData: Sendable, Equatable {
  /// Subscribed feeds.
  public var feeds: [Feed]
  /// Stored articles.
  public var entries: [Entry]
  /// View settings by view key.
  public var settings: [String: SavedSettings]
  /// Removal times, by tombstone key (`feed:{id}` or `settings:{viewKey}`).
  public var tombstones: [String: Int64]

  /// The data `feeds`, `entries`, `settings` and `tombstones`.
  public init(
    feeds: [Feed], entries: [Entry], settings: [String: SavedSettings],
    tombstones: [String: Int64]
  ) {
    self.feeds = feeds
    self.entries = entries
    self.settings = settings
    self.tombstones = tombstones
  }
}

/// Changes from the account for the app to store; none of them are sent back.
public struct RemoteChange: Sendable, Equatable {
  /// Feeds to add or update, with this device's own fields kept.
  public var feeds: [Feed] = []
  /// Feeds unsubscribed elsewhere, with when; their entries are dropped.
  public var removedFeeds: [String: Int64] = [:]
  /// Entries to add, or to update in place.
  public var entries: [Entry] = []
  /// View settings to save, by view key.
  public var settings: [String: SavedSettings] = [:]
  /// View settings removed elsewhere, with when.
  public var removedSettings: [String: Int64] = [:]

  /// A change holding the given parts; empty by default.
  public init(
    feeds: [Feed] = [],
    removedFeeds: [String: Int64] = [:],
    entries: [Entry] = [],
    settings: [String: SavedSettings] = [:],
    removedSettings: [String: Int64] = [:]
  ) {
    self.feeds = feeds
    self.removedFeeds = removedFeeds
    self.entries = entries
    self.settings = settings
    self.removedSettings = removedSettings
  }

  /// Whether the change has anything to store.
  public var hasChanges: Bool {
    !feeds.isEmpty || !removedFeeds.isEmpty || !entries.isEmpty || !settings.isEmpty
      || !removedSettings.isEmpty
  }
}

/// Changes made on this device for sync to send.
public struct LocalChange: Sendable, Equatable {
  /// Feeds added or edited.
  public var feeds: [Feed] = []
  /// Feeds unsubscribed, with when.
  public var removedFeeds: [String: Int64] = [:]
  /// Entries whose read or starred mark changed.
  public var entries: [Entry] = []
  /// Entries this device just found; uploaded unless the account has them.
  public var added: [Entry] = []
  /// View settings saved, by view key.
  public var settings: [String: SavedSettings] = [:]
  /// View settings removed, with when.
  public var removedSettings: [String: Int64] = [:]

  /// A change holding the given parts; empty by default.
  public init(
    feeds: [Feed] = [],
    removedFeeds: [String: Int64] = [:],
    entries: [Entry] = [],
    added: [Entry] = [],
    settings: [String: SavedSettings] = [:],
    removedSettings: [String: Int64] = [:]
  ) {
    self.feeds = feeds
    self.removedFeeds = removedFeeds
    self.entries = entries
    self.added = added
    self.settings = settings
    self.removedSettings = removedSettings
  }
}

/// What the sync engine needs from the app.
@MainActor
public protocol SyncHost: AnyObject {
  /// What is stored on this device now.
  func local() -> LocalData

  /// Store changes from the account, here and in the local database.
  func apply(_ change: RemoteChange) async throws

  /// An entry's stored body; empty when there is none.
  func body(entryId: String) async throws -> String

  /// Remove everything stored on this device, as at sign-out; work already running saves nothing
  /// after it. Throws when the stored data could not be removed.
  func clear() async throws

  /// Forget what was removed here, so removals made under one account are not sent to another.
  func forgetRemovals() async

  /// Mark these feeds as changed now, so an older removal in the account does not win over them.
  func renewFeeds(_ ids: Set<String>) async
}

/// What the reader tells sync about changes made here; does nothing while signed out.
@MainActor
public protocol SyncSink: AnyObject {
  /// Send local changes when signed in; ignored otherwise.
  func queue(_ change: LocalChange)

  /// Download an article body shared under a hash; empty when not signed in, not found or not
  /// matching.
  func fetchBody(hash: String) async -> String

  /// Upload a body this device holds if the account no longer has it, as after it expired there;
  /// ignored when signed out.
  func restoreBody(hash: String, text: String)
}
