import Foundation

private let searchAddress = "https://cloud.feedly.com/v3/search/feeds"
private let searchCount = "8"
private let feedPrefix = Pattern("^feed/")

/// A feed found by searching, ready to subscribe to.
public struct FeedHit: Sendable, Hashable {
  /// The feed's address.
  public var url: String
  /// The feed's name.
  public var title: String
  /// What the feed is about.
  public var description: String
  /// Address of the feed's picture; empty if none.
  public var icon: String
  /// How many Feedly readers follow it.
  public var subscribers: Int64
  /// Address of the feed's site; empty if unknown.
  public var siteUrl: String

  /// A hit.
  public init(
    url: String, title: String, description: String, icon: String, subscribers: Int64,
    siteUrl: String = ""
  ) {
    self.url = url
    self.title = title
    self.description = description
    self.icon = icon
    self.subscribers = subscribers
    self.siteUrl = siteUrl
  }
}

/// The Feedly search address for a query.
public func feedSearchAddress(_ query: String) -> String {
  let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
  return "\(searchAddress)?count=\(encodeQueryComponent(searchCount))"
    + "&query=\(encodeQueryComponent(trimmed))"
}

/// The feeds in a Feedly search answer; empty when it cannot be read. A plain http feed keeps its
/// http address, to be tried over https before it is shown.
public func parseFeedSearch(_ text: String) -> [FeedHit] {
  if case .array(let results)? = (try? parseJson(text))?["results"] {
    var seen = Set<String>()
    return results.compactMap(feedHit)
      .filter { hit in !hit.url.isEmpty && seen.insert(hit.url).inserted }
  } else {
    return []
  }
}

/// One search result as a feed; nil when it is not a feed.
private func feedHit(_ hit: JsonValue) -> FeedHit? {
  // A feed's id is "feed/" and its address; other ids are not feeds.
  if case .object = hit, let id = hit["feedId"]?.stringValue, feedPrefix.contains(in: id) {
    var subscribers: Int64 = 0
    if case .literal(let count)? = hit["subscribers"], let value = Double(count),
      value.isFinite
    {
      subscribers = Int64(max(min(value, 9.2e18), -9.2e18))
    }
    return FeedHit(
      url: webAddress(feedPrefix.replacing(in: id, with: "")),
      title: hit["title"]?.stringValue ?? id,
      description: hit["description"]?.stringValue ?? "",
      icon: upgradedAddress(hit["iconUrl"]?.stringValue ?? ""),
      subscribers: subscribers,
      siteUrl: hit["website"]?.stringValue ?? ""
    )
  } else {
    return nil
  }
}
