import Foundation

private let linkTagPattern = Pattern("<link\\b[^>]*>", ignoreCase: true)
// a name is looked for only where one starts, not again from each of its letters
private let attributePattern = Pattern(
  "(?<![A-Za-z0-9_:-])([A-Za-z0-9_:-]+)[ \\t\\n\\u000B\\f\\r]*=[ \\t\\n\\u000B\\f\\r]*"
    + "(?:\"([^\"]*)\"|'([^']*)'|([^ \\t\\n\\u000B\\f\\r\"'<>`]+))")
private let feedTypes = [
  "application/rss+xml",
  "application/atom+xml",
  "application/feed+json",
  "application/json",
]
private let commonPaths = ["/feed", "/rss", "/feed.xml", "/rss.xml", "/atom.xml", "/index.xml"]
private let youtubeChannelPattern = Pattern("^/channel/(UC[A-Za-z0-9_-]{20,})")
private let mastodonPathPattern = Pattern("^/@[A-Za-z0-9_.-]+/?$")
private let blueskyPathPattern = Pattern("^/profile/([^/]+)/?$")
private let redditPathPattern = Pattern("^/(r|user|u)/([A-Za-z0-9_-]+)/?$")
private let githubPathPattern = Pattern("^/([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)/?$")
private let whitespacePattern = Pattern("[ \\t\\n\\u000B\\f\\r]+")
private let trailingSlashPattern = Pattern("/$")
private let pipeStandIn = "\u{E001}"
private let escapedPipeStandIn = "%EE%80%81"
private let mediumPathPattern = Pattern("^/(@?[A-Za-z0-9_.-]+)/?$")

/// An address with plain http upgraded to https, written out the one way every client writes it
/// (lower-case host, default port dropped, unsafe characters escaped), as the shared
/// `upgradedAddress` does; empty when it is not a web address.
public func upgradedAddress(_ address: String) -> String {
  browserWritten(httpsOnly(address)) { url in url.isHttps }
}

/// An http or https address that `accept` takes, written out as browsers write it; empty for
/// anything else.
func browserWritten(_ address: String, accept: (HttpUrl) -> Bool) -> String {
  // OkHttp escapes "|" where browsers keep it, so it is carried through as a private character.
  let written =
    HttpUrl(address.replacingOccurrences(of: "|", with: pipeStandIn))
    .flatMap { url in accept(url) ? url.description : nil } ?? ""
  let whole: String
  if let hash = written.firstIndex(of: "#") {
    whole =
      String(written[...hash]) + browserFragment(String(written[written.index(after: hash)...]))
  } else {
    whole = written
  }
  return whole.replacingOccurrences(of: escapedPipeStandIn, with: "|")
    .replacingOccurrences(of: pipeStandIn, with: "|")
}

/// A fragment escaped as browsers escape it, which OkHttp leaves alone.
private func browserFragment(_ fragment: String) -> String {
  var result = ""
  for character in fragment.unicodeScalars {
    if String(character) == pipeStandIn {
      result.unicodeScalars.append(character)
    } else if character.value <= 0x20 || "\"<>`".unicodeScalars.contains(character)
      || character.value >= 0x7F
    {
      for byte in String(character).utf8 {
        result += String(format: "%%%02X", byte)
      }
    } else {
      result.unicodeScalars.append(character)
    }
  }
  return result
}

/// An address moved to https: plain http is never used, so `http://` becomes `https://` (its
/// default port with it). Other text is returned unchanged.
public func httpsOnly(_ address: String) -> String {
  if let url = HttpUrl(address), url.scheme != "https" {
    return upgradedUrl(url).description
  } else {
    return address
  }
}

/// `url` at https, its port moved from http's default to https's, as a browser upgrading an
/// insecure request does.
func upgradedUrl(_ url: HttpUrl) -> HttpUrl {
  if url.isHttps {
    url
  } else {
    url.with(
      scheme: "https",
      port: url.port == HttpUrl.defaultPort("http") ? HttpUrl.defaultPort("https") : url.port)
  }
}

private func hostIs(_ host: String, _ domain: String) -> Bool {
  host == domain || host.hasSuffix(".\(domain)")
}

private func youtube(_ url: HttpUrl) -> [String] {
  let channel = youtubeChannelPattern.firstMatch(in: url.encodedPath)?.group(1)
  let playlist = url.queryParameter("list")
  if let channel {
    return ["https://www.youtube.com/feeds/videos.xml?channel_id=\(channel)"]
  } else if url.encodedPath == "/playlist", let playlist, !playlist.isEmpty {
    return ["https://www.youtube.com/feeds/videos.xml?playlist_id=\(playlist)"]
  } else {
    return []
  }
}

private func medium(_ url: HttpUrl) -> [String] {
  if url.host == "medium.com" {
    let name = mediumPathPattern.firstMatch(in: url.encodedPath)?.group(1)
    return name.map { found in ["https://medium.com/feed/\(found)"] } ?? []
  } else {
    return ["\(url.origin())/feed"]
  }
}

/// Feed addresses a service is known to offer for a page on it, most likely first. Nothing here is
/// checked; the caller tries each in turn.
public func knownFeedUrls(_ url: HttpUrl) -> [String] {
  let host = url.host.lowercased()
  let path = url.encodedPath
  let reddit = redditPathPattern.firstMatch(in: path)
  let github = githubPathPattern.firstMatch(in: path)
  let bluesky = blueskyPathPattern.firstMatch(in: path)
  if hostIs(host, "youtube.com") {
    return youtube(url)
  } else if hostIs(host, "reddit.com"), let reddit {
    return ["https://www.reddit.com/\(reddit.group(1))/\(reddit.group(2))/.rss"]
  } else if host == "github.com", let github {
    let base = "https://github.com/\(github.group(1))/\(github.group(2))"
    return ["\(base)/releases.atom", "\(base)/commits.atom"]
  } else if hostIs(host, "medium.com") {
    return medium(url)
  } else if hostIs(host, "tumblr.com") {
    return ["\(url.origin())/rss"]
  } else if host == "bsky.app", let bluesky {
    return ["https://bsky.app/profile/\(bluesky.group(1))/rss"]
  } else if mastodonPathPattern.contains(in: path) {
    return ["\(url.origin())\(trailingSlashPattern.replacing(in: path, with: "")).rss"]
  } else {
    return []
  }
}

private func attributesOf(_ tag: String) -> [String: String] {
  var attributes: [String: String] = [:]
  for match in attributePattern.allMatches(in: tag) {
    attributes[match.group(1).lowercased()] =
      match.groups[2] ?? match.groups[3] ?? match.groups[4] ?? ""
  }
  return attributes
}

private func relOf(_ attributes: [String: String]) -> [String] {
  let rel = (attributes["rel"] ?? "").lowercased()
  var pieces: [String] = []
  var cursor = rel.startIndex
  for match in whitespacePattern.allMatches(in: rel) {
    pieces.append(String(rel[cursor..<match.range.lowerBound]))
    cursor = match.range.upperBound
  }
  pieces.append(String(rel[cursor...]))
  return pieces
}

private func feedLinkOf(_ tag: String, _ base: String) -> String? {
  let attributes = attributesOf(tag)
  let kind = (attributes["type"] ?? "").lowercased()
  let href = attributes["href"] ?? ""
  if !href.isEmpty && relOf(attributes).contains("alternate") && feedTypes.contains(kind) {
    return HttpUrl(base)?.resolve(href.replacingOccurrences(of: "&amp;", with: "&"))
      .map { url in httpsOnly(url.description) }
  } else {
    return nil
  }
}

/// Feed addresses a web page announces in its head.
public func discoverFeedLinks(_ html: String, base: String) -> [String] {
  linkTagPattern.allMatches(in: closedMarkup(html)).compactMap { match in
    feedLinkOf(match.value, base)
  }
}

private func iconRank(_ rel: [String]) -> Double {
  if rel.contains("apple-touch-icon") {
    0.0
  } else if rel.contains("apple-touch-icon-precomposed") {
    1.0
  } else if rel.contains("icon") {
    rel.contains("shortcut") ? 3.0 : 2.0
  } else {
    -1.0
  }
}

private func iconAddress(_ tag: String, _ base: String) -> (String, Double)? {
  let attributes = attributesOf(tag)
  let href = attributes["href"] ?? ""
  let rank = iconRank(relOf(attributes))
  let url =
    !href.isEmpty && rank != -1.0
    ? HttpUrl(base)?.resolve(href.replacingOccurrences(of: "&amp;", with: "&")) : nil
  return url.map { found in
    (httpsOnly(found.description), rank + (found.encodedPath.hasSuffix(".svg") ? 0.0 : 0.5))
  }
}

/// Small pictures a web page announces in its head, best first: touch icons (large and sharp),
/// then icons, with the SVG ones ahead of the rest.
public func discoverIconLinks(_ html: String, base: String) -> [String] {
  var seen = Set<String>()
  return linkTagPattern.allMatches(in: closedMarkup(html))
    .compactMap { match in iconAddress(match.value, base) }
    .stableSorted { first, second in first.1 < second.1 }
    .map { href, _ in href }
    .filter { href in seen.insert(href).inserted }
}

/// Paths many sites serve their feed at.
public func commonFeedUrls(_ url: HttpUrl) -> [String] {
  commonPaths.map { path in "\(url.origin())\(path)" }
}

/// Addresses to try, in order, when someone pastes `input` and asks for its feed: the address
/// itself, what its service is known to offer, what the page announces (when its `html` is
/// given), then common paths. Plain http is upgraded to https; empty when `input` is not a web
/// address.
public func feedCandidates(_ input: String, html: String = "") -> [String] {
  if let url = HttpUrl(httpsOnly(input)) {
    let ordered =
      [url.description] + knownFeedUrls(url) + discoverFeedLinks(html, base: url.description)
      + commonFeedUrls(url)
    var seen = Set<String>()
    return ordered.filter { address in seen.insert(address).inserted }
  } else {
    return []
  }
}

/// The address a site usually serves its small picture at.
public func faviconFor(_ address: String) -> String {
  HttpUrl(address).map { url in "\(url.origin())/favicon.ico" } ?? ""
}

/// The home page of the site an address belongs to.
public func siteAddress(_ address: String) -> String {
  HttpUrl(address).map { url in "\(url.origin())/" } ?? address
}
