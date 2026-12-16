import Foundation
import Testing

@testable import ReaderCore

/// The fetcher against ``StubProtocol``, which stands in for a server.
struct HttpFeedFetcherTest {
  private let fetcher = HttpFeedFetcher(configuration: StubProtocol.configuration)

  @Test("validators are sent, and one a request cannot carry is dropped")
  func validatorsSent() async {
    let host = "validators.example"
    StubProtocol.enqueue(host, StubAnswer(status: 304))
    StubProtocol.enqueue(host, StubAnswer(status: 304))
    #expect(
      await fetcher.fetch("https://\(host)/feed", etag: "\"v1\"", lastModified: "").status == 304)
    #expect(
      await fetcher.fetch("https://\(host)/feed", etag: "\"caf\u{E9}\"", lastModified: "").status
        == 304)
    let requests = StubProtocol.requests(host)
    #expect(requests.count == 2)
    #expect(requests.first?.value(forHTTPHeaderField: "If-None-Match") == "\"v1\"")
    #expect(requests.last?.value(forHTTPHeaderField: "If-None-Match") == nil)
  }

  @Test("plain http addresses are refused without a request")
  func plainHttpRefused() async {
    let host = "plain.example"
    let outcome = await fetcher.fetch("http://\(host)/feed", etag: "", lastModified: "")
    #expect(outcome.status == 0)
    #expect(StubProtocol.requests(host).isEmpty)
  }

  @Test("requests say they come from a browser and take any type")
  func browserHeaders() async {
    let host = "headers.example"
    StubProtocol.enqueue(host, StubAnswer(status: 304))
    _ = await fetcher.fetch("https://\(host)/feed", etag: "", lastModified: "")
    let request = StubProtocol.requests(host).first
    #expect(request?.value(forHTTPHeaderField: "User-Agent") == userAgent)
    #expect(request?.value(forHTTPHeaderField: "Accept") == "*/*")
  }

  @Test("an answer over the size limit has no text")
  func overSizeLimit() async {
    let host = "size.example"
    StubProtocol.enqueue(
      host, StubAnswer(body: [UInt8](repeating: UInt8(ascii: "x"), count: Int(maxBodyBytes) + 1)))
    StubProtocol.enqueue(host, .text("<rss/>"))
    let large = await fetcher.fetch("https://\(host)/large", etag: "", lastModified: "")
    #expect(large.status == 200)
    #expect(large.text == "")
    #expect(
      await fetcher.fetch("https://\(host)/small", etag: "", lastModified: "").text == "<rss/>")
  }
}

/// Redirects off https, against ``StubProtocol``.
struct HttpsRedirectTest {
  private let fetcher = HttpFeedFetcher(configuration: StubProtocol.configuration)

  private func schemes(_ host: String) -> [String] {
    StubProtocol.requests(host).compactMap { request in request.url?.scheme }
  }

  @Test("a redirect from https to plain http is followed at https, never at http")
  func redirectFollowedAtHttps() async {
    let host = "downgrade.example"
    StubProtocol.enqueue(host, .redirect("http://\(host)/moved"))
    StubProtocol.enqueue(host, .text("<rss/>"))
    let outcome = await fetcher.fetch("https://\(host)/feed", etag: "", lastModified: "")
    #expect(outcome.status == 200)
    #expect(outcome.url == "https://\(host)/moved")
    #expect(
      StubProtocol.requests(host).map { request in request.url?.path } == ["/feed", "/moved"])
    #expect(schemes(host) == ["https", "https"])
  }

  @Test("a redirect to plain http with no https behind it fails without a plain request")
  func redirectWithNoHttpsBehind() async {
    let host = "away.example"
    let plain = "plain-only.example"
    StubProtocol.enqueue(host, .redirect("http://\(plain)/feed"))
    let outcome = await fetcher.fetch("https://\(host)/feed", etag: "", lastModified: "")
    #expect(outcome.status == 0)
    #expect(!outcome.insecure)
    #expect(schemes(plain) == ["https"])
  }

  @Test("a redirect within https is followed and its address kept")
  func redirectWithinHttps() async {
    let host = "within.example"
    StubProtocol.enqueue(host, .redirect("/moved", status: 301))
    StubProtocol.enqueue(host, .text("<rss/>"))
    let outcome = await fetcher.fetch("https://\(host)/feed", etag: "", lastModified: "")
    #expect(outcome.status == 200)
    #expect(outcome.url == "https://\(host)/moved")
  }
}
