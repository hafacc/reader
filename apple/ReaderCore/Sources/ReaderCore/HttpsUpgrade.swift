import Foundation

/// Most https addresses tried at once.
public let probeConcurrency = 6

/// Most tries of a plain http feed's https address in one run that get no definite answer; after
/// that it waits for the app to start again.
public let unsettledTries = 3

private let trailingDot = Pattern("\\.$")

// A last label that is a number, as in an IPv4 address or the forms browsers read as one.
private let numberLabel = Pattern("^(?:0x[0-9a-f]*|[0-9]+)$", ignoreCase: true)

// Names that only mean something on the local network.
private let localNames = ["localhost", "local", "internal", "home.arpa", "lan"]

private let schemePattern = Pattern("^https?://", ignoreCase: true)
private let secureScheme = "https://"

/// Whether an address is plain `http`, as the shared `isPlainHttp` says.
public func isPlainHttp(_ address: String) -> Bool {
  HttpUrl(jsTrim(address)).map { url in !url.isHttps } ?? false
}

/// An `https` address written as plain `http`, to find a feed followed at its http address; empty
/// for anything else, as the shared `plainAddress` says.
public func plainAddress(_ address: String) -> String {
  let trimmed = jsTrim(address)
  let secure = isPlainHttp(trimmed) ? "" : upgradedAddress(trimmed)
  return secure.isEmpty ? "" : "http://" + secure.dropFirst(secureScheme.count)
}

/// An `http` or `https` address written out the way browsers write it (the scheme and host in
/// lower case, the scheme's own default port left out, an international name in its `xn--` form,
/// the fragment kept); empty for anything else, and for an address with a user name or password,
/// which browsers refuse to fetch. Plain http is kept as it is, so it can be shown as http and
/// tried over https before it is used, as the shared `webAddress` does.
public func webAddress(_ address: String) -> String {
  browserWritten(jsTrim(address)) { url in url.username.isEmpty && url.password.isEmpty }
}

/// Whether a plain http address may be tried at its https address: its host is a public name, not
/// an IP address (nor a number browsers read as one), a name of one label, `localhost`, or a name
/// under `.local`, `.internal`, `.home.arpa` or `.lan`, and it has no user name or password, as
/// the shared `probeAllowed` says. Addresses from a feed list or a search come from others, and
/// trying them must not reach this device or its network.
public func probeAllowed(_ address: String) -> Bool {
  if let url = HttpUrl(jsTrim(address)) {
    let host = trailingDot.replacing(in: url.host, with: "")
    let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    return url.username.isEmpty && url.password.isEmpty && labels.count > 1
      && !host.contains(":") && !numberLabel.matches(labels.last ?? "")
      && !localNames.contains { name in host == name || host.hasSuffix(".\(name)") }
  } else {
    return false
  }
}

/// What is known of a plain http feed before its https address is tried.
public struct KnownFeed: Sendable, Hashable {
  /// Its plain http address.
  public var url: String
  /// Its name; empty when unknown.
  public var title: String
  /// Its site's address; empty when unknown.
  public var siteUrl: String
  /// Guids of its articles already held.
  public var guids: [String]
  /// Links of its articles already held.
  public var links: [String]

  /// What is known of a feed.
  public init(
    url: String, title: String, siteUrl: String, guids: [String] = [], links: [String] = []
  ) {
    self.url = url
    self.title = title
    self.siteUrl = siteUrl
    self.guids = guids
    self.links = links
  }
}

/// A plain http feed's https address, found to serve the same feed.
public struct HttpsMatch: Sendable, Hashable {
  /// The https address.
  public var url: String
  /// What it served.
  public var feed: ParsedFeed
  /// The answer it came in.
  public var outcome: FetchOutcome

  /// A match.
  public init(url: String, feed: ParsedFeed, outcome: FetchOutcome) {
    self.url = url
    self.feed = feed
    self.outcome = outcome
  }
}

// Statuses that ask to try again later rather than say anything of the address.
private let laterStatuses: Set<Int> = [408, 425, 429]

/// Whether a probe's answer settles if a feed has an https address: any answer from the site, a
/// redirect off https included, except one asking to try again later (a timeout, too many
/// requests, or a server error). No answer at all, as when offline or the fetch timed out,
/// settles nothing.
public func settledAnswer(_ outcome: FetchOutcome?) -> Bool {
  if let outcome {
    return outcome.insecure
      || (outcome.status != 0 && outcome.status < 500 && !laterStatuses.contains(outcome.status))
  } else {
    return false
  }
}

private func normalTitle(_ title: String) -> String {
  title.lowercased()
    .split(whereSeparator: { character in
      character.unicodeScalars.allSatisfy { scalar in
        [" ", "\t", "\n", "\u{0B}", "\u{0C}", "\r"].contains(scalar)
      }
    })
    .joined(separator: " ")
}

private func withoutScheme(_ address: String) -> String {
  schemePattern.replacing(in: address, with: "")
}

private func siteHost(_ address: String) -> String {
  if let host = HttpUrl(address)?.host {
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  } else {
    return ""
  }
}

/// Whether a feed read over https looks like the plain http one it stands in for: the same name
/// (ignoring capitals and spacing), an article in common (by guid or link, ignoring the scheme),
/// or a site on the same host as the known site or, failing that, as the http address itself
/// (ignoring `www.`).
public func sameFeed(_ known: KnownFeed, _ found: ParsedFeed) -> Bool {
  let title = normalTitle(known.title)
  let guids = Set(known.guids.map(withoutScheme))
  let links = Set(known.links.filter { link in !link.isEmpty }.map(withoutScheme))
  let shared = found.entries.contains { entry in
    guids.contains(withoutScheme(entry.guid))
      || (!entry.url.isEmpty && links.contains(withoutScheme(entry.url)))
  }
  let knownSite = siteHost(known.siteUrl)
  let knownHost = knownSite.isEmpty ? siteHost(known.url) : knownSite
  let foundHost = siteHost(found.siteUrl)
  return (!title.isEmpty && title == normalTitle(found.title)) || shared
    || (!foundHost.isEmpty && foundHost == knownHost)
}

/// Try a plain http feed at its https address. It counts only when the answer is a 200 that stays
/// on https, parses as a feed and passes ``sameFeed(_:_:)``; otherwise, or when `known` is not
/// plain http or not ``probeAllowed(_:)``, there is no match, and then nothing is fetched.
public func probeHttps(_ known: KnownFeed, fetcher: some FeedFetcher) async -> HttpsMatch? {
  let url =
    isPlainHttp(known.url) && probeAllowed(known.url) ? upgradedAddress(known.url) : ""
  if !url.isEmpty {
    let outcome = await fetcher.fetch(url, etag: "", lastModified: "")
    if outcome.status == 200, !outcome.insecure,
      let feed = try? parseFeed(outcome.text, feedUrl: outcome.url.isEmpty ? url : outcome.url),
      sameFeed(known, feed)
    {
      return HttpsMatch(url: url, feed: feed, outcome: outcome)
    } else {
      return nil
    }
  } else {
    return nil
  }
}

/// Run `work` on every item, at most `limit` at once, keeping the order.
public func mapConcurrently<Item: Sendable, Result: Sendable>(
  _ items: [Item], limit: Int, work: @escaping @Sendable (Item) async -> Result
) async -> [Result] {
  let permits = AsyncSemaphore(permits: limit)
  return await withTaskGroup(of: (Int, Result).self) { group in
    for (index, item) in items.enumerated() {
      group.addTask {
        await permits.withPermit { (index, await work(item)) }
      }
    }
    var results: [Int: Result] = [:]
    for await (index, result) in group {
      results[index] = result
    }
    return items.indices.compactMap { index in results[index] }
  }
}
