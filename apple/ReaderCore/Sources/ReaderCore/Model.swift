/// Where a feed stands in its checking schedule.
public struct FeedSchedule: Sendable, Hashable {
  /// `ETag` of the last full answer, sent back as `If-None-Match`.
  public var etag: String
  /// `Last-Modified` of the last full answer, sent back as `If-Modified-Since`.
  public var lastModified: String
  /// How often the feed is believed to post.
  public var model: FeedModel
  /// Milliseconds since the epoch of the next check; zero means due now.
  public var nextFetch: Int64
  /// Milliseconds since the epoch of the last successful check; zero if never.
  public var lastChecked: Int64
  /// Hash of the last body seen, to tell a changed feed from a repeat.
  public var hash: String
  /// Guids in the last window, to count which items are new.
  public var guids: [String]
  /// The feed's title, site link and icon at the last change; nil if unknown.
  public var details: String?
  /// Failed checks in a row.
  public var failures: Int
  /// Why the last check failed, as a ``FeedProblem`` code; empty when it did not.
  public var problem: String

  /// A schedule; every field defaults to that of a feed never checked.
  public init(
    etag: String = "",
    lastModified: String = "",
    model: FeedModel = prior,
    nextFetch: Int64 = 0,
    lastChecked: Int64 = 0,
    hash: String = "",
    guids: [String] = [],
    details: String? = nil,
    failures: Int = 0,
    problem: String = ""
  ) {
    self.etag = etag
    self.lastModified = lastModified
    self.model = model
    self.nextFetch = nextFetch
    self.lastChecked = lastChecked
    self.hash = hash
    self.guids = guids
    self.details = details
    self.failures = failures
    self.problem = problem
  }
}

/// A subscribed feed.
public struct Feed: Sendable, Hashable {
  /// Hash of the feed address.
  public var id: String
  /// The feed's address.
  public var url: String
  /// Name shown for the feed.
  public var title: String
  /// Address of the site the feed belongs to.
  public var siteUrl: String
  /// Address of the feed's small picture; empty to use the site's favicon.
  public var icon: String
  /// The person gave the feed its own name, so updates must not replace it.
  public var renamed: Bool
  /// Group the feed is listed under; empty for none.
  public var folder: String
  /// Why checks keep failing, as a ``FeedProblem`` code; empty unless two in a row failed.
  public var error: String
  /// Checking state.
  public var schedule: FeedSchedule
  /// When a synced field (address, name, group, picture, site) last changed.
  public var updatedAt: Int64

  /// A feed.
  public init(
    id: String,
    url: String,
    title: String,
    siteUrl: String,
    icon: String,
    renamed: Bool,
    folder: String,
    error: String,
    schedule: FeedSchedule = FeedSchedule(),
    updatedAt: Int64 = 0
  ) {
    self.id = id
    self.url = url
    self.title = title
    self.siteUrl = siteUrl
    self.icon = icon
    self.renamed = renamed
    self.folder = folder
    self.error = error
    self.schedule = schedule
    self.updatedAt = updatedAt
  }
}

/// An article, without its body.
public struct Entry: Sendable, Hashable, FilterEntry {
  /// Hash of the feed id and the article's guid, the same on every device.
  public var id: String
  /// Feed the article came from.
  public var feedId: String
  /// The feed's identifier for the article.
  public var guid: String
  /// Headline.
  public var title: String
  /// Link to the original article.
  public var url: String
  /// When the feed says it was posted; the first sighting if the feed gives no date.
  public var published: Int64
  /// Whether ``published`` came from the feed.
  public var dated: Bool
  /// Writer's name.
  public var author: String
  /// Lead image address.
  public var imageUrl: String
  /// Plain-text start of the article, for the list.
  public var excerpt: String
  /// The feed's short description, as plain text.
  public var summary: String
  /// Sections, topics and tags the feed lists for the article.
  public var categories: [String]
  /// Whether the article has been read.
  public var read: Bool
  /// Whether the article is starred.
  public var starred: Bool
  /// When this device first saw the article.
  public var addedAt: Int64
  /// Place in the feed when first seen, from 0 at the top; orders articles with the same date.
  public var position: Int
  /// Hex SHA-256 of the stored body; empty when unknown or there is none.
  public var bodyHash: String
  /// When the read or starred mark last changed.
  public var updatedAt: Int64
  /// The scheme of each of ``categories`` at the same index; empty for none.
  public var categorySchemes: [String]
  /// Address of the story's source, which sections come from instead; empty for none.
  public var sourceUrl: String

  /// An article.
  public init(
    id: String,
    feedId: String,
    guid: String,
    title: String,
    url: String,
    published: Int64,
    dated: Bool,
    author: String,
    imageUrl: String,
    excerpt: String,
    summary: String,
    categories: [String],
    read: Bool,
    starred: Bool,
    addedAt: Int64,
    position: Int = 0,
    bodyHash: String = "",
    updatedAt: Int64 = 0,
    categorySchemes: [String] = [],
    sourceUrl: String = ""
  ) {
    self.id = id
    self.feedId = feedId
    self.guid = guid
    self.title = title
    self.url = url
    self.published = published
    self.dated = dated
    self.author = author
    self.imageUrl = imageUrl
    self.excerpt = excerpt
    self.summary = summary
    self.categories = categories
    self.read = read
    self.starred = starred
    self.addedAt = addedAt
    self.position = position
    self.bodyHash = bodyHash
    self.updatedAt = updatedAt
    self.categorySchemes = categorySchemes
    self.sourceUrl = sourceUrl
  }
}

/// What the article list shows.
public enum Selection: Sendable, Hashable {
  /// Every article.
  case all
  /// Starred articles.
  case starred
  /// The feeds of one group, by its name.
  case folder(String)
  /// One feed, by its id.
  case feedView(String)
}

/// Key under which a view's settings are saved.
public func viewKey(_ selection: Selection) -> String {
  switch selection {
  case .all: "all"
  case .starred: "starred"
  case .folder(let name): "folder:\(name)"
  case .feedView(let id): "feed:\(id)"
  }
}

/// The view a key from ``viewKey(_:)`` names; All items for anything else.
public func selectionFromKey(_ key: String) -> Selection {
  if key == "starred" {
    .starred
  } else if key.hasPrefix("folder:") {
    .folder(String(key.dropFirst("folder:".count)))
  } else if key.hasPrefix("feed:") {
    .feedView(String(key.dropFirst("feed:".count)))
  } else {
    .all
  }
}

/// Why a feed could not be read.
public enum FeedProblem: Sendable, Hashable {
  /// No answer at all.
  case noAnswer
  /// What was typed is not a web address that can be fetched over https.
  case notWebAddress
  /// The feed's address, or where it redirects, is plain http, which is never fetched.
  case notHttps
  /// What was typed is a plain http address, which is never added.
  case httpRefused
  /// A followed feed's address is plain http, and no https version of it was found.
  case httpFeed
  /// An answer that is not a feed, while adding one.
  case notAFeed
  /// An answer that is not a feed, while checking one already followed.
  case unreadable
  /// An HTTP status other than success, with its code.
  case status(Int)

  /// Stored form, read back by ``feedProblemFromCode(_:)``.
  public var code: String {
    switch self {
    case .noAnswer: "no-answer"
    case .notWebAddress: "not-web-address"
    case .notHttps: "not-https"
    case .httpRefused: "http-refused"
    case .httpFeed: "http-feed"
    case .notAFeed: "not-a-feed"
    case .unreadable: "unreadable"
    case .status(let status): "status:\(status)"
    }
  }
}

/// The problem a stored code names, or nil for none.
public func feedProblemFromCode(_ code: String) -> FeedProblem? {
  let named: [FeedProblem] = [
    .notAFeed, .notWebAddress, .notHttps, .httpRefused, .httpFeed, .unreadable,
  ]
  if code.isEmpty {
    return nil
  } else if let problem = named.first(where: { problem in problem.code == code }) {
    return problem
  } else if code.hasPrefix("status:") {
    return Int(code.dropFirst("status:".count)).map(FeedProblem.status) ?? .noAnswer
  } else {
    return .noAnswer
  }
}

/// Thrown when a feed cannot be added.
public struct FeedProblemError: Error, Sendable, Equatable {
  /// What went wrong.
  public var problem: FeedProblem

  /// An error for `problem`.
  public init(_ problem: FeedProblem) {
    self.problem = problem
  }
}

/// Outcome of fetching one address.
public struct FetchOutcome: Sendable, Hashable {
  /// HTTP status; zero when the request failed.
  public var status: Int
  /// Body, for a 200 answer.
  public var text: String
  /// The answer's `ETag`.
  public var etag: String
  /// The answer's `Last-Modified`.
  public var lastModified: String
  /// Milliseconds the site asked us to wait before checking again.
  public var hint: Int64
  /// The address the answer came from, after redirects; empty if unknown.
  public var url: String
  /// The address was plain http, or a redirect led to it; status is then zero.
  public var insecure: Bool
  /// The request ran out of time; status is then zero.
  public var timedOut: Bool

  /// An outcome; everything but the status defaults to empty.
  public init(
    status: Int,
    text: String = "",
    etag: String = "",
    lastModified: String = "",
    hint: Int64 = 0,
    url: String = "",
    insecure: Bool = false,
    timedOut: Bool = false
  ) {
    self.status = status
    self.text = text
    self.etag = etag
    self.lastModified = lastModified
    self.hint = hint
    self.url = url
    self.insecure = insecure
    self.timedOut = timedOut
  }
}
