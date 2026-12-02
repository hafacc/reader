import Foundation
import SwiftSoup

/// A feed listed in an OPML file.
public struct OpmlFeed: Sendable, Hashable {
  /// The feed's address as the file gives it.
  public var url: String
  /// The name the file gives the feed; empty if none.
  public var title: String
  /// The folder the feed sits in; empty for none.
  public var folder: String
  /// Address of the feed's site; empty when the file gives none.
  public var siteUrl: String

  /// A listed feed.
  public init(url: String, title: String, folder: String, siteUrl: String = "") {
    self.url = url
    self.title = title
    self.folder = folder
    self.siteUrl = siteUrl
  }
}

/// An attribute's value whatever the case of its name, as exporters vary; nil when absent.
private func attribute(_ element: Element, _ name: String) -> String? {
  element.getAttributes()?.asList()
    .first { candidate in candidate.getKey().lowercased() == name.lowercased() }?
    .getValue()
}

private func collect(_ parent: Element, _ folder: String, _ feeds: inout [OpmlFeed]) {
  for child in parent.children().array() {
    if child.tagName().lowercased() == "outline" {
      let url = attribute(child, "xmlUrl") ?? ""
      let named = attribute(child, "title") ?? ""
      let title = named.isEmpty ? attribute(child, "text") ?? "" : named
      if url.isEmpty {
        collect(child, title, &feeds)
      } else {
        feeds.append(
          OpmlFeed(
            url: url, title: title, folder: folder,
            siteUrl: attribute(child, "htmlUrl")?.trimmingCharacters(in: .whitespacesAndNewlines)
              ?? ""))
        // the lenient parse nests outlines that follow an unclosed one inside it
        collect(child, folder, &feeds)
      }
    } else {
      // wrappers such as head and body, which a damaged file may move or drop
      collect(child, folder, &feeds)
    }
  }
}

/// List the feeds in OPML text, with the folder each sits in. The parser is lenient, so the
/// outlines of most damaged files are still read.
public func parseOpml(_ source: String) -> [OpmlFeed] {
  if let document = try? SwiftSoup.parse(source, "", Parser.xmlParser()) {
    var feeds: [OpmlFeed] = []
    let root = (try? document.getElementsByTag("opml").first()) ?? document
    collect(root, "", &feeds)
    return feeds
  } else {
    return []
  }
}

private func escapeAttribute(_ text: String) -> String {
  text.replacingOccurrences(of: "&", with: "&amp;")
    .replacingOccurrences(of: "\"", with: "&quot;")
    .replacingOccurrences(of: "<", with: "&lt;")
    .replacingOccurrences(of: ">", with: "&gt;")
}

private func outlineOf(_ feed: OpmlFeed, _ indent: String) -> String {
  let title = escapeAttribute(feed.title)
  let site = feed.siteUrl.isEmpty ? "" : " htmlUrl=\"\(escapeAttribute(feed.siteUrl))\""
  return
    "\(indent)<outline type=\"rss\" text=\"\(title)\" title=\"\(title)\" xmlUrl=\"\(escapeAttribute(feed.url))\"\(site)/>"
}

/// Write feeds as OPML text, listing each group's feeds inside a folder outline and loose feeds
/// after.
public func buildOpml(_ feeds: [OpmlFeed]) -> String {
  var folders: [String] = []
  for feed in feeds where !feed.folder.isEmpty && !folders.contains(feed.folder) {
    folders.append(feed.folder)
  }
  let groups = folders.stableSorted { first, second in compareCollated(first, second) < 0 }
    .map { name in
      let label = escapeAttribute(name)
      let inside = feeds.filter { feed in feed.folder == name }.map { feed in
        outlineOf(feed, "      ")
      }
      return (["    <outline text=\"\(label)\" title=\"\(label)\">"] + inside + ["    </outline>"])
        .joined(separator: "\n")
    }
  let loose = feeds.filter { feed in feed.folder.isEmpty }.map { feed in outlineOf(feed, "    ") }
  return
    ([
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
      "<opml version=\"2.0\">",
      "  <head><title>Reader</title></head>",
      "  <body>",
    ] + groups + loose + ["  </body>", "</opml>", ""])
    .joined(separator: "\n")
}

/// The feeds to export, with their names and groups.
public func opmlFeedsOf(_ feeds: [Feed]) -> [OpmlFeed] {
  feeds.map { feed in
    OpmlFeed(url: feed.url, title: feed.title, folder: feed.folder, siteUrl: feed.siteUrl)
  }
}
