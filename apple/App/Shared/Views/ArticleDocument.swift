import Foundation
import ReaderCore
import ReaderState

/// The reading fonts and the page's look, shared by the article and the policy pages. Text sizes
/// follow Dynamic Type through `-apple-system-body`; colors follow light and dark.
private func pageStyle(_ font: ReadingFont) -> String {
  """
  @font-face { font-family: "Literata"; src: url("\(readerAssetScheme):///literata.ttf"); \
  font-weight: 200 900; font-style: normal; }
  @font-face { font-family: "Literata"; src: url("\(readerAssetScheme):///literata_italic.ttf"); \
  font-weight: 200 900; font-style: italic; }
  @font-face { font-family: "Public Sans"; src: url("\(readerAssetScheme):///public_sans.ttf"); \
  font-weight: 100 900; font-style: normal; }
  @font-face { font-family: "Public Sans"; \
  src: url("\(readerAssetScheme):///public_sans_italic.ttf"); font-weight: 100 900; \
  font-style: italic; }
  :root { color-scheme: light dark; --accent: #2f6fd0; --muted: #666b63; }
  @media (prefers-color-scheme: dark) { :root { --accent: #7aa8ee; --muted: #9ba096; } }
  html { font: -apple-system-body; -webkit-text-size-adjust: none; }
  body { margin: 0; padding: 12px 20px 120px; font-family: "\(font.familyName)", serif; \
  line-height: 1.65; color: -apple-system-label; background: transparent; \
  overflow-wrap: break-word; -webkit-hyphens: auto; }
  a { color: var(--accent); }
  h1, h2, h3, h4, h5, h6 { line-height: 1.25; margin: 1.4em 0 0.5em; }
  h1 { font-size: 1.6em; } h2 { font-size: 1.35em; } h3 { font-size: 1.15em; } \
  h4, h5, h6 { font-size: 1em; }
  p, ul, ol, figure, table, pre, blockquote { margin: 0 0 1em; }
  img, video { max-width: 100%; height: auto; border-radius: 4px; }
  figure { margin-left: 0; margin-right: 0; }
  figcaption, .\(altTextClass) { font-size: 0.875em; line-height: 1.45; \
  color: -apple-system-secondary-label; }
  .\(altTextClass) { font-style: italic; border-left: 2px solid -apple-system-separator; \
  padding-left: 12px; margin-top: 0.25em; }
  blockquote { margin-left: 0; padding-left: 14px; border-left: 2px solid \
  -apple-system-separator; color: -apple-system-secondary-label; }
  pre { overflow-x: auto; padding: 12px; border-radius: 8px; font-size: 0.8em; line-height: 1.5; \
  background: -apple-system-quaternary-fill; }
  code, kbd, samp { font-family: ui-monospace, monospace; font-size: 0.9em; }
  table { display: block; overflow-x: auto; border-collapse: collapse; font-size: 0.875em; }
  td, th { border: 0.5px solid -apple-system-separator; padding: 6px 8px; vertical-align: top; }
  hr { border: 0; border-top: 1px solid -apple-system-separator; margin: 1.5em 0; }
  """
}

private func escaped(_ text: String) -> String {
  text.replacingOccurrences(of: "&", with: "&amp;")
    .replacingOccurrences(of: "<", with: "&lt;")
    .replacingOccurrences(of: ">", with: "&gt;")
    .replacingOccurrences(of: "\"", with: "&quot;")
}

/// An article's date and time, such as "Oct 12, 2026 at 8:06 AM", in the device's format.
func articleDate(_ published: Int64) -> String {
  Date(timeIntervalSince1970: Double(published) / 1000)
    .formatted(date: .abbreviated, time: .shortened)
}

/// The page an article shows: its feed, author and date, its lead picture unless the body already
/// shows it, and its sanitized `body`. The title is in the navigation bar.
@MainActor
func articleDocument(entry: Entry, feedTitle: String, body: String, font: ReadingFont) -> String {
  let meta = [feedTitle, entry.author, entry.dated ? articleDate(entry.published) : ""]
    .filter { part in !part.isEmpty }
    .map(escaped)
    .joined(separator: " · ")
  let lead =
    !entry.imageUrl.isEmpty && showsLeadImage(entry.imageUrl, body)
    ? "<img class=\"lead\" src=\"\(escaped(entry.imageUrl))\" alt=\"\">" : ""
  let page = """
    <!doctype html><html><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="referrer" content="no-referrer">
    <style>\(pageStyle(font))
    .meta { font: -apple-system-footnote; font-family: ui-monospace, monospace; \
    color: -apple-system-secondary-label; margin: 0 0 1.25em; }
    img.lead { display: block; max-height: 384px; border-radius: 8px; margin: 0 0 1.25em; }
    </style></head><body>
    <p class="meta">\(meta)</p>
    \(lead)
    <article>\(body)</article>
    </body></html>
    """
  return localPictures(page)
}

/// The privacy policy or terms page from the bundled `shared/policy` HTML.
func policyDocument(_ html: String, font: ReadingFont) -> String {
  """
  <!doctype html><html><head><meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <style>\(pageStyle(font))
  body { font-family: -apple-system, sans-serif; line-height: 1.5; }
  h2 { font-family: "\(font.familyName)", serif; font-weight: 600; }
  .updated { color: -apple-system-secondary-label; font-size: 0.875em; }
  li { margin-bottom: 0.5em; }
  </style></head><body>\(html)</body></html>
  """
}

/// `html` with the pictures the app serves itself, such as the demo's, written in as data.
@MainActor
private func localPictures(_ html: String) -> String {
  var page = html
  for (address, data) in ImageLoader.shared.localPictures {
    page = page.replacingOccurrences(
      of: address, with: "data:image/png;base64,\(data.base64EncodedString())")
  }
  return page
}
