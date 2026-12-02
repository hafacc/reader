import Foundation
import SwiftSoup

private let minAltLength = 12
/// Longest excerpt, in UTF-16 code units.
public let excerptLength = 220

/// Class of the paragraph added under a picture to show its title or alt text.
public let altTextClass = "alt-text"

private func makeSafelist() throws -> Whitelist {
  try Whitelist.relaxed()
    .addTags(
      "abbr", "article", "aside", "del", "details", "figcaption", "figure", "footer",
      "header", "hr", "ins", "main", "mark", "s", "section", "summary", "time"
    )
    .addTags("picture", "source")
    .addAttributes("img", "srcset")
    .addProtocols("img", "src", "data")
    .addAttributes("source", "srcset", "type", "media")
    .addAttributes(":all", "dir", "lang")
}

/// The address attribute of each tag whose scheme the safelist checks.
private let protocolChecked = [
  "a": "href", "blockquote": "cite", "cite": "cite", "img": "src", "q": "cite",
]

private let protocolCheckedSelector = protocolChecked.map { tag, attribute in
  "\(tag)[\(attribute)]"
}
.joined(separator: ", ")

private func caption(_ image: Element) -> String {
  let title = ((try? image.attr("title")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  let alt = ((try? image.attr("alt")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
  return title.isEmpty ? (alt.utf16Length > minAltLength ? alt : "") : title
}

/// The nearest of an element and its ancestors with a tag name.
func closest(_ element: Element, _ tagName: String) -> Element? {
  var current: Element? = element
  while let found = current {
    if found.tagNameNormal() == tagName {
      return found
    }
    current = found.parent()
  }
  return nil
}

/// Make article HTML safe to show, with links and pictures resolved against `baseUrl`. An image's
/// title or longer alt text, where web comics hide their jokes, is added beneath it as plain text.
public func sanitize(_ html: String, baseUrl: String = "") -> String {
  onLargeStack { sanitizeOnStack(html, baseUrl: baseUrl) }
}

/// The work of ``sanitize(_:baseUrl:)`` on the thread it runs on.
private func sanitizeOnStack(_ html: String, baseUrl: String) -> String {
  do {
    let dirty = try parseBodyCapped(html, baseUrl)
    // SwiftSoup's cleaner keeps a relative address as written where jsoup's makes it absolute, or
    // drops it with no base, so the checked addresses are resolved first.
    for element in try dirty.select(protocolCheckedSelector).array() {
      if let attribute = protocolChecked[element.tagNameNormal()] {
        try element.attr(attribute, try element.absUrl(attribute))
      }
    }
    let clean = try Cleaner(headWhitelist: nil, bodyWhitelist: makeSafelist()).clean(dirty)
    // Printed as parsed: SwiftSoup's pretty printing breaks lines inside short blocks.
    clean.outputSettings().prettyPrint(pretty: false)
    for image in try clean.select("img[srcset], source[srcset]").array() {
      try image.attr("srcset", absoluteSrcset(try image.attr("srcset"), base: baseUrl))
    }
    // Plain http is never used, so pictures and links move to https.
    for image in try clean.select("img[src]").array() {
      try image.attr("src", httpsOnly(try image.attr("src")))
    }
    for link in try clean.select("a[href]").array() {
      try link.attr("href", httpsOnly(try link.attr("href")))
    }
    for image in try clean.select("img").array() {
      let text = caption(image)
      if !text.isEmpty {
        let note = Element(try Tag.valueOf("p"), "")
        try note.addClass(altTextClass)
        try note.text(text)
        _ = try (closest(image, "a") ?? image).after(note)
      }
    }
    return try clean.body()?.html() ?? ""
  } catch {
    return ""
  }
}

/// Plain text as one paragraph of HTML, for an article with no stored body; empty for no text.
public func plainBody(_ text: String) -> String {
  let escaped = text.trimmingCharacters(in: .whitespacesAndNewlines)
    .replacingOccurrences(of: "&", with: "&amp;")
    .replacingOccurrences(of: "<", with: "&lt;")
    .replacingOccurrences(of: ">", with: "&gt;")
  return escaped.isEmpty ? "" : "<p>\(escaped)</p>"
}

/// A `srcset` with each candidate's address made absolute against a web base and moved to https;
/// `data:` pictures stay, and any other kind is dropped.
public func absoluteSrcset(_ srcset: String, base: String) -> String {
  let usable = HttpUrl(base)
  let kept = srcsetCandidates(srcset).compactMap { candidate -> SrcsetCandidate? in
    let address = candidate.address
    let resolved: String? =
      if address.hasPrefix("data:") {
        address
      } else {
        (usable.flatMap { url in url.resolve(address) } ?? HttpUrl(address))
          .map { url in httpsOnly(url.description) }
      }
    return resolved.map { found in SrcsetCandidate(address: found, descriptor: candidate.descriptor)
    }
  }
  return joinSrcset(kept)
}

private let whitespaceRun = Pattern("[ \\t\\n\\u000B\\f\\r]+")

/// The start of an article's text with markup removed, at most `limit` characters.
public func excerpt(_ html: String, limit: Int = excerptLength) -> String {
  onLargeStack { excerptOnStack(html, limit: limit) }
}

/// The work of ``excerpt(_:limit:)`` on the thread it runs on.
private func excerptOnStack(_ html: String, limit: Int) -> String {
  if let document = try? parseCapped(html) {
    _ = try? document.select("style, script, noscript, template").remove()
    let text = (try? document.text()) ?? ""
    return whitespaceRun.replacing(in: text, with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .prefixUTF16(limit)
  } else {
    return ""
  }
}
