import Foundation
import SwiftSoup

/// Whether an article's lead image is shown above its body: only when the body does not already
/// show it, compared after decoding entities in both the stored address and the body's picture
/// addresses.
public func showsLeadImage(_ imageUrl: String, _ bodyHtml: String) -> Bool {
  onLargeStack { showsLeadImageOnStack(imageUrl, bodyHtml) }
}

/// The work of ``showsLeadImage(_:_:)`` on the thread it runs on.
private func showsLeadImageOnStack(_ imageUrl: String, _ bodyHtml: String) -> Bool {
  let address = decodeHtmlEntities(imageUrl)
  if address.isEmpty {
    return false
  } else {
    let written =
      bodyHtml.contains(address)
      || bodyHtml.contains(address.replacingOccurrences(of: "&", with: "&amp;"))
    let found =
      (try? parseBodyCapped(bodyHtml).select("img[src], source[srcset], img[srcset]")
        .array()) ?? []
    let pictures = found.flatMap { picture in
      [(try? picture.attr("src")) ?? ""] + srcsetAddresses((try? picture.attr("srcset")) ?? "")
    }
    return !written && !pictures.contains(address)
  }
}

// picture types every Android version shows; a `source` of another type may not decode
private let decodableTypes: Set<String> = [
  "", "image/jpeg", "image/jpg", "image/png", "image/webp", "image/gif",
]

/// The picture the app loads for an `img`, with what sizes it as a browser would.
public struct PictureChoice: Sendable, Hashable {
  /// Picture address; empty when the image has none.
  public var address: String
  /// The image's `width` attribute in CSS pixels; 0 when it has none.
  public var declaredWidth: Double
  /// Pixel density of the chosen picture: its `x` descriptor, else 1.
  public var density: Double

  /// A choice.
  public init(address: String, declaredWidth: Double, density: Double) {
    self.address = address
    self.declaredWidth = declaredWidth
    self.density = density
  }

  /// Width to show the picture at in CSS pixels (points), before fitting it to the screen, given
  /// the loaded file's `naturalWidth` in pixels: the declared width when there is one, else the
  /// natural width over the density.
  public func displayWidth(_ naturalWidth: Double) -> Double {
    declaredWidth > 0 ? declaredWidth : naturalWidth / density
  }
}

/// The picture the app loads for a sanitized `img`, since it cannot pick from a `srcset` as a
/// browser does: the largest candidate among the image's `srcset` and those of its `picture`'s
/// `source`s that apply on every screen in a type the app shows, else its `src`.
public func pictureChoice(_ image: Element) -> PictureChoice {
  let sources: [Element]
  if let parent = image.parent(), parent.tagNameNormal() == "picture" {
    sources = parent.children().array().filter { child in
      child.tagNameNormal() == "source" && !child.hasAttr("media")
        && decodableTypes.contains(
          ((try? child.attr("type")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased())
    }
  } else {
    sources = []
  }
  let candidates = (sources + [image]).flatMap { picture in
    srcsetCandidates((try? picture.attr("srcset")) ?? "")
  }
  let widthText = ((try? image.attr("width")) ?? "").trimmingCharacters(
    in: .whitespacesAndNewlines)
  let declaredWidth = Int(widthText).flatMap { width in width > 0 ? Double(width) : nil } ?? 0.0
  if let chosen = largestOf(candidates, declaredWidth: declaredWidth) {
    let density = candidateSize(chosen.descriptor, declaredWidth: declaredWidth).density
    return PictureChoice(
      address: chosen.address, declaredWidth: declaredWidth, density: density > 0 ? density : 1.0)
  } else {
    let absolute = (try? image.absUrl("src")) ?? ""
    return PictureChoice(
      address: absolute.isEmpty ? (try? image.attr("src")) ?? "" : absolute,
      declaredWidth: declaredWidth, density: 1.0)
  }
}

/// The address ``pictureChoice(_:)`` picks for a sanitized `img`.
public func pictureAddress(_ image: Element) -> String {
  pictureChoice(image).address
}

/// Most pictures fetched ahead for one article, its lead picture included.
public let picturesPerArticle = 4

/// The pictures an article shows first, at the addresses the article view loads: its lead picture
/// when the body does not show it, then the body's first pictures (as ``pictureAddress(_:)``
/// picks them); https only, at most `limit`. `body` must be the sanitized body the article shows.
public func aheadPictures(_ imageUrl: String, _ body: String, limit: Int = picturesPerArticle)
  -> [String]
{
  onLargeStack { aheadPicturesOnStack(imageUrl, body, limit: limit) }
}

/// The work of ``aheadPictures(_:_:limit:)`` on the thread it runs on.
private func aheadPicturesOnStack(_ imageUrl: String, _ body: String, limit: Int) -> [String] {
  let address = decodeHtmlEntities(imageUrl)
  let lead = showsLeadImage(imageUrl, body) && isSecure(address) ? [address] : []
  if let document = try? parseBodyCapped(body) {
    // An element only weakly holds its parent, which pictureAddress reads, so the document is kept.
    let pictures = withExtendedLifetime(document) {
      ((try? document.select("img").array()) ?? []).map(pictureAddress).filter(isSecure)
    }
    return Array((lead + pictures).prefix(limit))
  } else {
    return Array(lead.prefix(limit))
  }
}

private func isSecure(_ address: String) -> Bool {
  address.lowercased().hasPrefix("https://")
}

/// How many rows from the open article one that is ready is kept, so turning back and forth never
/// prepares it again.
public let keepDistance = 2

/// The rows on either side of `openId`, the next one first; none when the list no longer holds it.
public func neighborsOf(_ rows: [Entry], _ openId: String) -> [Entry] {
  if let index = rows.firstIndex(where: { row in row.id == openId }) {
    [index + 1, index - 1].filter(rows.indices.contains).map { position in rows[position] }
  } else {
    []
  }
}

/// The ids of the rows at most ``keepDistance`` from `openId`, itself included; nil when the list no
/// longer holds it.
public func withinReach(_ rows: [Entry], _ openId: String) -> Set<String>? {
  if let index = rows.firstIndex(where: { row in row.id == openId }) {
    let near = max(0, index - keepDistance)...min(rows.count - 1, index + keepDistance)
    return Set(rows[near].map(\.id))
  } else {
    return nil
  }
}
