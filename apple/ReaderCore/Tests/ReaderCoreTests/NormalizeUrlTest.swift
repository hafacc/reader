import Testing

@testable import ReaderCore

/// Addresses written out as the web app writes them, so both make the same feed ids.
///
/// `normalizeUrl` lives with the reader model, outside this package, so its two steps are
/// repeated here over ``webAddress(_:)``.
struct NormalizeUrlTest {
  private let scheme = Pattern("^[a-z][a-z0-9+.-]*://", ignoreCase: true)

  private func normalizeUrl(_ input: String) -> String {
    let trimmed = jsTrim(input)
    return webAddress(scheme.contains(in: trimmed) ? trimmed : "https://\(trimmed)")
  }

  // What the web's `normalizeUrl` (web/src/lib/urls.ts) returned for each input, run in bun.
  private let webResults: [(String, String)] = [
    ("https://Example.com", "https://example.com/"),
    ("HTTPS://example.com/a b", "https://example.com/a%20b"),
    ("example.com", "https://example.com/"),
    ("  http://example.com/feed  ", "http://example.com/feed"),
    ("http://example.com:80/x", "http://example.com/x"),
    ("http://example.com:8080/x", "http://example.com:8080/x"),
    ("https://example.com:443/x", "https://example.com/x"),
    ("https://EXAMPLE.com/Path?Q=1#Frag", "https://example.com/Path?Q=1#Frag"),
    ("https://example.com/a%20b", "https://example.com/a%20b"),
    ("https://example.com/über", "https://example.com/%C3%BCber"),
    ("https://bücher.example/feed", "https://xn--bcher-kva.example/feed"),
    ("https://example.com/?q=a b&x='y'", "https://example.com/?q=a%20b&x=%27y%27"),
    ("https://example.com/a|b{c}", "https://example.com/a|b%7Bc%7D"),
    ("https://example.com/./a/../b", "https://example.com/b"),
    ("https://example.com\\a\\b", "https://example.com/a/b"),
    ("ftp://example.com/feed", ""),
    ("", ""),
    ("not a url", ""),
    // a user name or password is refused, as the shared webAddress fixture says
    ("https://user:pass@example.com/", ""),
    ("https://example.com.", "https://example.com./"),
    ("https://example.com/feed?x=%7e", "https://example.com/feed?x=%7e"),
    ("mailto:x@example.com", ""),
    ("https://example.com/a^b`c", "https://example.com/a%5Eb%60c"),
    ("https://[::1]:8443/feed", "https://[::1]:8443/feed"),
    ("https://example.com/a?b=c|d#e|f", "https://example.com/a?b=c|d#e|f"),
    ("https://example.com/a%7Cb", "https://example.com/a%7Cb"),
    ("https://exa|mple.com/", ""),
    ("https://example.com/a?q=\"x\"<y>", "https://example.com/a?q=%22x%22%3Cy%3E"),
    ("https://example.com/a#x y`z", "https://example.com/a#x%20y%60z"),
    ("https://example.com/{x}?{y}#{z}", "https://example.com/%7Bx%7D?{y}#{z}"),
    ("https://example.com/a#über \"q\"<>", "https://example.com/a#%C3%BCber%20%22q%22%3C%3E"),
    ("https://example.com/a#x%20y", "https://example.com/a#x%20y"),
  ]

  @Test("matches the web app")
  func matchesTheWebApp() {
    let differences = webResults.compactMap { input, expected -> String? in
      let actual = normalizeUrl(input)
      return actual == expected ? nil : "\(input): web \(expected), apple \(actual)"
    }
    #expect(differences == [])
  }

  @Test("feed search addresses are written the same way")
  func feedSearchAddresses() {
    let hits = parseFeedSearch(
      #"{"results":[{"feedId":"feed/http://Example.com","iconUrl":"http://Example.com/i.png"},{"feedId":"feed/https://example.com/"}]}"#
    )
    #expect(hits.map(\.url) == ["http://example.com/", "https://example.com/"])
    #expect(hits.first?.icon == "https://example.com/i.png")
  }
}
