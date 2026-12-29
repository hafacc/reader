import Foundation
import SwiftSoup

/// One article from a feed.
public struct FeedEntry: Sendable, Hashable {
  /// Identifier unique within the feed.
  public var guid: String
  /// Headline.
  public var title: String
  /// Link to the original article.
  public var url: String
  /// Milliseconds since the epoch; zero when the feed gives no readable date.
  public var published: Int64
  /// Writer's name.
  public var author: String
  /// Lead image address.
  public var imageUrl: String
  /// The feed's short description of the article, as plain text.
  public var summary: String
  /// Sections, topics and tags the feed lists for the article.
  public var categories: [String]
  /// Article body as HTML, not yet sanitized.
  public var html: String
  /// The scheme of each of ``categories`` (RSS `domain`, Atom `scheme`), at the same index; empty
  /// for none.
  public var categorySchemes: [String]
  /// Address of the story's source (RSS `<source url>`); empty for none.
  public var sourceUrl: String

  /// An article; with no schemes given, each category has none.
  public init(
    guid: String,
    title: String,
    url: String,
    published: Int64,
    author: String,
    imageUrl: String,
    summary: String,
    categories: [String],
    html: String,
    categorySchemes: [String]? = nil,
    sourceUrl: String = ""
  ) {
    self.guid = guid
    self.title = title
    self.url = url
    self.published = published
    self.author = author
    self.imageUrl = imageUrl
    self.summary = summary
    self.categories = categories
    self.html = html
    self.categorySchemes = categorySchemes ?? categories.map { _ in "" }
    self.sourceUrl = sourceUrl
  }
}

/// A feed's own details and its current entries.
public struct ParsedFeed: Sendable, Hashable {
  /// The feed's name.
  public var title: String
  /// Address of the site the feed belongs to.
  public var siteUrl: String
  /// Address of the feed's own small picture; empty if it names none.
  public var iconUrl: String
  /// Articles the feed lists now.
  public var entries: [FeedEntry]

  /// A feed.
  public init(title: String, siteUrl: String, iconUrl: String, entries: [FeedEntry]) {
    self.title = title
    self.siteUrl = siteUrl
    self.iconUrl = iconUrl
    self.entries = entries
  }
}

/// Thrown when text is none of the supported feed formats.
public struct NotAFeedError: Error, Sendable {
  /// An error.
  public init() {}
}

private let tagPattern = Pattern("<[^>]*>")
private let decimalPattern = Pattern("&#([0-9]+);")
private let hexPattern = Pattern("&#x([0-9a-f]+);", ignoreCase: true)
private let namedPattern = Pattern("&([a-z]+);", ignoreCase: true)
private let namedEntities = [
  "amp": "&",
  "lt": "<",
  "gt": ">",
  "quot": "\"",
  "apos": "'",
  "nbsp": " ",
]
private let maxCodePoint: Int64 = 0x10FFFF
private let imageTag = Pattern("<img\\b[^>]*>", ignoreCase: true)

// an attribute of an image tag the lead image is chosen from, its value quoted or bare
private let imageAttribute = Pattern(
  "[\\t\\n\\f\\r ](srcset|src|width)[\\t\\n\\f\\r ]*=[\\t\\n\\f\\r ]*"
    + "(?:\"([^\"]*)\"|'([^']*)'|([^\\t\\n\\f\\r \"'>]+))",
  ignoreCase: true)
private let pixelsPattern = Pattern("^[0-9]+$")

private func codePointOr(_ code: Int64?, _ fallback: String) -> String {
  if let code, code > 0, code <= maxCodePoint, let scalar = Unicode.Scalar(UInt32(code)) {
    String(scalar)
  } else if let code, code > 0, code <= maxCodePoint {
    // A lone surrogate, which Kotlin keeps as one broken character.
    "\u{FFFD}"
  } else {
    fallback
  }
}

private func decodeDecimal(_ text: String) -> String {
  decimalPattern.replacing(in: text) { match in
    codePointOr(Int64(match.group(1)), match.value)
  }
}

private func decodeHex(_ text: String) -> String {
  hexPattern.replacing(in: text) { match in
    codePointOr(Int64(match.group(1), radix: 16), match.value)
  }
}

private func decodeNamed(_ text: String) -> String {
  namedPattern.replacing(in: text) { match in
    namedEntities[match.group(1).lowercased()] ?? match.value
  }
}

/// The text up to its last `>`, for finding tags in: one that starts after it never ends, and each
/// such start would search the whole rest in vain.
func closedMarkup(_ html: String) -> String {
  String(html[..<closedEnd(html)])
}

// by code unit, since a mark after a `>` joins it to one character
private func closedEnd(_ html: String) -> String.Index {
  html.utf16.lastIndex(of: 0x3E).map { last in html.utf16.index(after: last) } ?? html.startIndex
}

private func withoutTags(_ html: String) -> String {
  let end = closedEnd(html)
  return tagPattern.replacing(in: String(html[..<end]), with: " ") + html[end...]
}

/// Text of an HTML snippet with tags removed and common entities decoded.
public func plainText(_ html: String) -> String {
  jsTrim(
    collapseJsSpace(
      decodeNamed(decodeHex(decodeDecimal(withoutTags(html))))))
}

private let htmlEntityPattern = Pattern("&([a-z][a-z0-9]*);", ignoreCase: true)
// tags a browser starts a new line at; the words around any other stay together
private let breakTagPattern = Pattern(
  "</?(?:br|p|div|li|ul|ol|h[1-6]|tr|td|th)(?![a-z0-9-])[^>]*>", ignoreCase: true)
// a `<` in running text, as in "a < b", starts no tag
private let htmlTagPattern = Pattern("<[a-z/!?][^>]*>", ignoreCase: true)

/// What a title given as HTML reads as: its markup removed and every named character decoded.
private func htmlTitle(_ html: String) -> String {
  let end = closedEnd(html)
  let broken = breakTagPattern.replacing(in: String(html[..<end]), with: " ")
  let words = htmlTagPattern.replacing(in: broken, with: "") + html[end...]
  let decoded = htmlEntityPattern.replacing(in: displayText(words)) { match in
    let name = match.group(1)
    return namedEntities[name.lowercased()]
      ?? Entities.EscapeMode.extended.codepointForName(name).map { scalar in String(scalar) }
      ?? match.value
  }
  return jsTrim(collapseJsSpace(decoded))
}

/// An address resolved against a base, kept only when it is a web address.
func resolveWebAddress(_ address: String, _ base: String) -> String {
  if address.isEmpty {
    ""
  } else {
    HttpUrl(base)?.resolve(address).map { url in httpsOnly(url.description) } ?? ""
  }
}

private func localName(_ element: Element) -> String {
  let name = element.tagName()
  return name.firstIndex(of: ":").map { _ in
    String(name.split(separator: ":", omittingEmptySubsequences: false).last ?? "")
  } ?? name
}

private func childrenNamed(_ parent: Element, _ name: String) -> [Element] {
  parent.children().array().filter { child in localName(child) == name }
}

// Deepest nesting read for text; deeper markup is ignored rather than overflowing the stack.
private let maxTextDepth = 64

/// An element's own text, or else its children's texts joined, as the web parser reads a node.
private func textOf(_ element: Element, depth: Int = 0) -> String {
  let own = jsTrim(raw(element.textNodes().map { node in node.getWholeText() }.joined()))
  if !own.isEmpty || depth >= maxTextDepth {
    return own
  } else {
    return element.children().array().map { child in textOf(child, depth: depth + 1) }
      .filter { part in !part.isEmpty }
      .joined(separator: " ")
  }
}

// The XML parser would decode numeric character references, which must stay in guids as the web's
// parser leaves them; they are hidden from it behind this character and put back after.
private let referenceMark = "\u{E000}"

/// Text with numeric character references put back as written.
private func raw(_ text: String) -> String {
  text.replacingOccurrences(of: referenceMark, with: "&")
}

/// An attribute's value with numeric character references as written.
private func attrOf(_ element: Element, _ name: String) -> String {
  raw((try? element.attr(name)) ?? "")
}

/// Numeric character references decoded, as text is shown; guids keep them.
private func displayText(_ text: String) -> String {
  decodeHex(decodeDecimal(text))
}

/// The first non-empty text among the children with a name.
private func childText(_ parent: Element, _ name: String) -> String {
  childrenNamed(parent, name).lazy.map { child in textOf(child) }.first { part in !part.isEmpty }
    ?? ""
}

private func firstDate(_ node: Element, _ fields: [String]) -> Int64 {
  var found: Int64 = 0
  for field in fields where found == 0 {
    found = parseFeedDate(childText(node, field))
  }
  return found
}

/// A picture that could lead an article, with its width in pixels when the feed says (else 0).
private struct LeadCandidate {
  var address: String
  var size: CandidateSize
}

private let unknownSize = CandidateSize(width: 0.0, density: 1.0)

private func pixels(_ value: String) -> Double {
  let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
  return pixelsPattern.matches(trimmed) ? Double(trimmed) ?? 0.0 : 0.0
}

/// The lead picture among candidates in order of preference: the first, given up for a later one
/// only when both widths are known and the later is wider.
private func widestLead(_ candidates: [LeadCandidate]) -> String {
  var chosen = LeadCandidate(address: "", size: unknownSize)
  for candidate in candidates
  where !candidate.address.isEmpty
    && (chosen.address.isEmpty
      || (chosen.size.width > 0 && candidate.size.width > chosen.size.width))
  {
    chosen = candidate
  }
  return chosen.address
}

/// The first `img` of article HTML as a lead candidate: the largest of its `src` and `srcset`
/// candidates (`width` turns densities into widths), the `src` winning ties.
private func firstImage(_ html: String, _ base: String) -> LeadCandidate {
  let tag = imageTag.firstMatch(in: closedMarkup(html))?.value ?? ""
  var attributes: [String: String] = [:]
  for match in imageAttribute.allMatches(in: tag) {
    let value = match.groups[2] ?? match.groups[3] ?? match.groups[4] ?? ""
    let name = match.group(1).lowercased()
    if attributes[name] == nil {
      attributes[name] = decodeEntities(value)
    }
  }
  let declaredWidth = pixels(attributes["width"] ?? "")
  let source = attributes["src"] ?? ""
  let resolvedSource = source.isEmpty ? "" : resolveWebAddress(source, base)
  var largest =
    resolvedSource.isEmpty
    ? LeadCandidate(address: "", size: unknownSize)
    : LeadCandidate(
      address: resolvedSource, size: candidateSize("", declaredWidth: declaredWidth))
  for candidate in srcsetCandidates(attributes["srcset"] ?? "") {
    let resolved = resolveWebAddress(candidate.address, base)
    let size = candidateSize(candidate.descriptor, declaredWidth: declaredWidth)
    if !resolved.isEmpty && (largest.address.isEmpty || isLarger(size, largest.size)) {
      largest = LeadCandidate(address: resolved, size: size)
    }
  }
  return largest
}

/// The lead picture: the feed's own unless the body's first picture is known to be wider.
private func leadImage(_ feedImages: [LeadCandidate], _ html: String, _ base: String) -> String {
  widestLead(feedImages + [firstImage(html, base)])
}

/// Text with common HTML entities decoded, as an attribute value reads in a browser.
public func decodeHtmlEntities(_ text: String) -> String {
  decodeEntities(text)
}

private func decodeEntities(_ text: String) -> String {
  decodeNamed(decodeHex(decodeDecimal(text)))
}

/// An article's categories and the scheme of each, at the same index.
private struct Categories {
  var names: [String]
  var schemes: [String]
}

/// A category name with its scheme.
private struct NamedCategory: Hashable {
  let name: String
  let scheme: String
}

/// Category names with their schemes, from the attribute that names the scheme; each pair once.
private func categoryNames(_ elements: [Element], _ schemeAttribute: String) -> Categories {
  var pairs: [NamedCategory] = []
  var seen = Set<NamedCategory>()
  for element in elements {
    let term = attrOf(element, "term").trimmingCharacters(in: .whitespacesAndNewlines)
    let name = displayText(term.isEmpty ? textOf(element) : term)
    if !name.isEmpty {
      let pair = NamedCategory(name: name, scheme: jsTrim(attrOf(element, schemeAttribute)))
      if seen.insert(pair).inserted {
        pairs.append(pair)
      }
    }
  }
  return Categories(names: pairs.map(\.name), schemes: pairs.map(\.scheme))
}

/// The address an RSS item's `<source>` names; empty for none.
private func sourceAddress(_ item: Element, _ base: String) -> String {
  childrenNamed(item, "source").first.map { source in
    resolveWebAddress(jsTrim(attrOf(source, "url")), base)
  } ?? ""
}

/// The raw `href` of the alternate link among Atom links; empty if none.
private func atomHref(_ links: [Element]) -> String {
  let alternate =
    links
    .filter { link in (link.getAttributes()?.size() ?? 0) > 0 }
    .first { link in !link.hasAttr("rel") || attrOf(link, "rel") == "alternate" }
  if let alternate, alternate.hasAttr("href") {
    return attrOf(alternate, "href")
  } else {
    return ""
  }
}

private func atomLink(_ links: [Element], _ base: String) -> String {
  resolveWebAddress(atomHref(links), base)
}

/// The Media RSS groups of an item, which YouTube and others put its picture and description in.
private func mediaGroups(_ item: Element) -> [Element] {
  childrenNamed(item, "group")
}

/// A Media RSS picture's address and declared width.
private func mediaCandidate(_ node: Element, _ base: String) -> LeadCandidate {
  LeadCandidate(
    address: node.hasAttr("url") ? resolveWebAddress(attrOf(node, "url"), base) : "",
    size: CandidateSize(width: pixels(attrOf(node, "width")), density: 1.0)
  )
}

/// An item's pictures in order of preference: Media RSS image contents and image enclosures (the
/// picture itself), then thumbnails, then those of its Media RSS groups.
private func mediaImages(_ item: Element, _ base: String, depth: Int = 0) -> [LeadCandidate] {
  let contents = childrenNamed(item, "content")
    .filter { content in (attrOf(content, "medium") + attrOf(content, "type")).contains("image") }
    .map { content in mediaCandidate(content, base) }
  let enclosures = childrenNamed(item, "enclosure")
    .filter { enclosure in attrOf(enclosure, "type").hasPrefix("image/") }
    .map { enclosure in
      LeadCandidate(address: mediaCandidate(enclosure, base).address, size: unknownSize)
    }
  let thumbnails = childrenNamed(item, "thumbnail").map { thumbnail in
    mediaCandidate(thumbnail, base)
  }
  let groups =
    depth < maxTextDepth
    ? mediaGroups(item).flatMap { group in mediaImages(group, base, depth: depth + 1) } : []
  return contents + enclosures + thumbnails + groups
}

/// An item's Media RSS description as a body and a summary; empty when it has none.
private struct MediaText {
  var html: String
  var summary: String
}

/// An item's Media RSS description. `ownDescription` also reads a description on the item itself,
/// which in RSS would be the item's own description instead.
private func mediaDescription(_ item: Element, ownDescription: Bool) -> MediaText {
  let candidates =
    (ownDescription ? childrenNamed(item, "description") : [])
    + mediaGroups(item).flatMap { group in childrenNamed(group, "description") }
  if let description = candidates.first(where: { candidate in !textOf(candidate).isEmpty }) {
    if (try? description.attr("type")) == "html" {
      let html = textOf(description)
      return MediaText(html: html, summary: plainText(html))
    } else {
      let shown = displayText(textOf(description))
      return MediaText(html: plainTextHtml(shown), summary: jsTrim(collapseJsSpace(shown)))
    }
  } else {
    return MediaText(html: "", summary: "")
  }
}

private func orElse(_ text: String, _ fallback: @autoclosure () -> String) -> String {
  text.isEmpty ? fallback() : text
}

private func parseRssItem(_ item: Element, _ base: String) -> FeedEntry {
  let link = resolveWebAddress(childText(item, "link"), base)
  let title = childText(item, "title")
  let media = mediaDescription(item, ownDescription: false)
  let html = orElse(
    orElse(childText(item, "encoded"), childText(item, "description")), media.html)
  let published = firstDate(
    item, ["pubDate", "date", "published", "issued", "created", "updated", "modified"])
  let categories = categoryNames(childrenNamed(item, "category"), "domain")
  return FeedEntry(
    guid: orElse(orElse(childText(item, "guid"), link), title),
    title: orElse(displayText(title), link),
    url: link,
    published: published,
    author: displayText(orElse(childText(item, "creator"), childText(item, "author"))),
    imageUrl: leadImage(mediaImages(item, base), html, base),
    summary: orElse(plainText(childText(item, "description")), media.summary),
    categories: categories.names,
    html: html,
    categorySchemes: categories.schemes,
    sourceUrl: sourceAddress(item, base)
  )
}

/// An Atom text construct; XHTML keeps its markup rather than only its words.
private func atomText(_ element: Element) -> String {
  if (try? element.attr("type")) == "xhtml" {
    jsTrim(
      raw(element.children().array().map { child in (try? child.outerHtml()) ?? "" }.joined()))
  } else {
    textOf(element)
  }
}

/// An Atom entry's own content: not a Media RSS content, which has an address.
private func atomContent(_ entry: Element) -> String {
  childrenNamed(entry, "content").first { content in !content.hasAttr("url") }.map(atomText)
    ?? ""
}

/// An Atom entry's summary.
private func atomSummary(_ entry: Element) -> String {
  childrenNamed(entry, "summary").lazy.map(atomText).first { part in !part.isEmpty } ?? ""
}

/// The title of an Atom feed or entry as shown, by its `type`: markup given as HTML or XHTML is
/// removed, while plain text that mentions a tag stays as written.
private func atomTitle(_ parent: Element) -> String {
  let title = childrenNamed(parent, "title").first { candidate in !textOf(candidate).isEmpty }
  guard let title else {
    return ""
  }
  return switch try? title.attr("type") {
  case "html", "xhtml": htmlTitle(atomText(title))
  default: displayText(textOf(title))
  }
}

private func parseAtomEntry(_ entry: Element, _ base: String) -> FeedEntry {
  let link = atomLink(childrenNamed(entry, "link"), base)
  let title = childText(entry, "title")
  let media = mediaDescription(entry, ownDescription: true)
  let summary = atomSummary(entry)
  let html = orElse(orElse(atomContent(entry), summary), media.html)
  let published = firstDate(entry, ["published", "issued", "created", "updated", "modified"])
  let author = childrenNamed(entry, "author").first
  let categories = categoryNames(childrenNamed(entry, "category"), "scheme")
  return FeedEntry(
    guid: orElse(orElse(childText(entry, "id"), link), title),
    title: orElse(atomTitle(entry), link),
    url: link,
    published: published,
    author: author.map { found in displayText(childText(found, "name")) } ?? "",
    imageUrl: leadImage(mediaImages(entry, base), html, base),
    summary: orElse(plainText(summary), media.summary),
    categories: categories.names,
    html: html,
    categorySchemes: categories.schemes
  )
}

/// A JSON number as a browser writes it; empty for anything else.
private func numberText(_ literal: String) -> String {
  let javaSuffixes: Set<Character> = ["f", "F", "d", "D"]
  let number =
    literal.last.map(javaSuffixes.contains) == true ? String(literal.dropLast()) : literal
  if let whole = Int64(literal) {
    return String(whole)
  } else if let fraction = Double(number), fraction.isFinite {
    if fraction == fraction.rounded() && abs(fraction) < 1e21 {
      return String(saturatingInt64(fraction))
    } else {
      return javaDoubleText(fraction)
    }
  } else {
    return ""
  }
}

/// A whole double as a 64-bit integer, held at the type's ends as Kotlin's `toLong` holds it.
private func saturatingInt64(_ value: Double) -> Int64 {
  if value >= 9_223_372_036_854_775_807.0 {
    Int64.max
  } else if value <= -9_223_372_036_854_775_808.0 {
    Int64.min
  } else {
    Int64(value)
  }
}

/// A double as Kotlin's `toString` writes it: plain from 0.001 up to ten million, else in
/// scientific form such as `1.5E-7`.
private func javaDoubleText(_ value: Double) -> String {
  let magnitude = abs(value)
  let text = "\(magnitude)"
  var digits: String
  var exponent: Int
  if let marker = text.firstIndex(of: "e") {
    let mantissa = text[..<marker].split(separator: ".", omittingEmptySubsequences: false)
    digits = mantissa.joined()
    exponent = Int(text[text.index(after: marker)...]) ?? 0
  } else {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    let whole = String(parts[0])
    let fraction = parts.count > 1 ? String(parts[1]) : ""
    if whole != "0" {
      digits = whole + fraction
      exponent = whole.count - 1
    } else {
      let zeros = fraction.prefix { character in character == "0" }.count
      digits = String(fraction.dropFirst(zeros))
      exponent = -(zeros + 1)
    }
  }
  while digits.count > 1 && digits.hasSuffix("0") {
    digits.removeLast()
  }
  let sign = value < 0 ? "-" : ""
  if magnitude >= 1e-3 && magnitude < 1e7 {
    if exponent >= 0 {
      let padded = digits.padding(
        toLength: max(digits.count, exponent + 1), withPad: "0", startingAt: 0)
      let fraction = String(padded.dropFirst(exponent + 1))
      return sign + padded.prefix(exponent + 1) + "." + (fraction.isEmpty ? "0" : fraction)
    } else {
      return sign + "0." + String(repeating: "0", count: -exponent - 1) + digits
    }
  } else {
    let rest = String(digits.dropFirst())
    return sign + digits.prefix(1) + "." + (rest.isEmpty ? "0" : rest) + "E\(exponent)"
  }
}

/// HTML that shows plain text as it is, line breaks included.
private func plainTextHtml(_ source: String) -> String {
  lineBreakPattern.replacing(
    in:
      source
      .replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
      .replacingOccurrences(of: "\"", with: "&quot;")
      .replacingOccurrences(of: "'", with: "&#39;"),
    with: "<br>")
}

private let lineBreakPattern = Pattern("\r\n?|\n")
private let jsonFeedVersionPattern = Pattern("^https?://jsonfeed\\.org/version/")

/// Whether a JSON object is a JSON Feed: it names the version or lists items.
private func isJsonFeed(_ source: JsonValue) -> Bool {
  if case .array = source["items"] {
    return true
  } else if let version = source["version"]?.stringValue {
    return jsonFeedVersionPattern.contains(in: version)
  } else {
    return false
  }
}

/// Text of a JSON value the way the web parser reads it: strings and numbers, first of a list.
private func jsonText(_ value: JsonValue?, depth: Int = 0) -> String {
  if depth <= maxTextDepth, let value {
    switch value {
    case .string(let text):
      return jsTrim(text)
    case .literal(let text):
      return numberText(text)
    case .object:
      return (value.objectValues ?? []).map { part in jsonText(part, depth: depth + 1) }
        .filter { part in !part.isEmpty }
        .joined(separator: " ")
    case .array(let items):
      return items.lazy.map { part in jsonText(part, depth: depth + 1) }
        .first { part in !part.isEmpty } ?? ""
    case .null:
      return ""
    }
  } else {
    return ""
  }
}

private func jsonList(_ value: JsonValue?) -> [JsonValue] {
  switch value {
  case .array(let items): items
  case nil, .null: []
  case let other?: [other]
  }
}

private func isObject(_ value: JsonValue) -> Bool {
  if case .object = value {
    true
  } else {
    false
  }
}

private func parseJsonFeed(_ source: JsonValue, _ base: String) -> ParsedFeed {
  var entries: [FeedEntry] = []
  for item in jsonList(source["items"]) where isObject(item) {
    let url = resolveWebAddress(jsonText(item["url"]), base)
    let html = orElse(jsonText(item["content_html"]), plainTextHtml(jsonText(item["content_text"])))
    let title = jsonText(item["title"])
    let dates = ["date_published", "date_modified"].map { field in
      parseFeedDate(jsonText(item[field]))
    }
    let published = dates.first { date in date != 0 } ?? 0
    let authors = jsonList(item["authors"]).filter(isObject)
    entries.append(
      FeedEntry(
        guid: orElse(orElse(jsonText(item["id"]), url), title),
        title: orElse(title, url),
        url: url,
        published: published,
        author: authors.first.map { author in jsonText(author["name"]) } ?? "",
        imageUrl: leadImage(
          [
            LeadCandidate(
              address: resolveWebAddress(jsonText(item["image"]), base), size: unknownSize)
          ], html, base),
        summary: plainText(jsonText(item["summary"])),
        categories: jsonList(item["tags"]).map { tag in jsonText(tag) }.filter { tag in
          !tag.isEmpty
        },
        html: html
      ))
  }
  return ParsedFeed(
    title: jsonText(source["title"]),
    siteUrl: resolveWebAddress(jsonText(source["home_page_url"]), base),
    iconUrl: resolveWebAddress(
      orElse(jsonText(source["favicon"]), jsonText(source["icon"])), base),
    entries: entries
  )
}

private func parseXml(_ source: String, _ feedUrl: String) throws -> ParsedFeed {
  let document: Document
  do {
    document = try SwiftSoup.parse(
      source.replacingOccurrences(of: "&#", with: "\(referenceMark)#"), "", Parser.xmlParser())
  } catch {
    throw NotAFeedError()
  }
  // No feed nests so deep, and SwiftSoup's writing out of such markup overflows the stack.
  if tooDeep(document) {
    throw NotAFeedError()
  }
  document.outputSettings().prettyPrint(pretty: false)
  let roots = document.children().array()
  let rss = roots.first { root in localName(root) == "rss" }
  let channel = rss.flatMap { root in childrenNamed(root, "channel").first }
  let rdf = roots.first { root in localName(root) == "RDF" }
  let atom = roots.first { root in localName(root) == "feed" }
  if let channel {
    let image = childrenNamed(channel, "image").first
    return ParsedFeed(
      title: displayText(childText(channel, "title")),
      siteUrl: resolveWebAddress(childText(channel, "link"), feedUrl),
      iconUrl: resolveWebAddress(image.map { found in childText(found, "url") } ?? "", feedUrl),
      entries: childrenNamed(channel, "item").map { item in parseRssItem(item, feedUrl) }
    )
  } else if let rdf {
    let rdfChannel = childrenNamed(rdf, "channel").first
    return ParsedFeed(
      title: rdfChannel.map { found in displayText(childText(found, "title")) } ?? "",
      siteUrl: resolveWebAddress(
        rdfChannel.map { found in childText(found, "link") } ?? "", feedUrl),
      iconUrl: "",
      entries: childrenNamed(rdf, "item").map { item in parseRssItem(item, feedUrl) }
    )
  } else if let atom {
    return ParsedFeed(
      title: atomTitle(atom),
      siteUrl: atomLink(childrenNamed(atom, "link"), feedUrl),
      iconUrl: resolveWebAddress(
        orElse(childText(atom, "icon"), childText(atom, "logo")), feedUrl),
      entries: childrenNamed(atom, "entry").map { entry in parseAtomEntry(entry, feedUrl) }
    )
  } else {
    throw NotAFeedError()
  }
}

/// Parse RSS 2.0, RSS 1.0, Atom or JSON Feed text.
///
/// Relative links are resolved against `feedUrl`. An entry whose date is missing or unreadable has
/// `published` zero. Throws ``NotAFeedError`` when the text is none of the supported formats.
public func parseFeed(_ source: String, feedUrl: String) throws -> ParsedFeed {
  let trimmed = jsTrim(source)
  var result: ParsedFeed
  if trimmed.hasPrefix("{") {
    guard let json = try? parseJson(trimmed), isObject(json), isJsonFeed(json) else {
      throw NotAFeedError()
    }
    result = parseJsonFeed(json, feedUrl)
  } else {
    result = try onLargeStack { Result { try parseXml(trimmed, feedUrl) } }.get()
  }
  result.entries = result.entries.filter { entry in !entry.guid.isEmpty }
  return result
}
