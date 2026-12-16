import Foundation
import Testing

@testable import ReaderCore

struct PolicyTest {
  private func policy(_ name: String) throws -> [PolicyBlock] {
    parsePolicy(
      try String(
        contentsOf: sharedPolicy.appendingPathComponent("\(name).html"), encoding: .utf8))
  }

  @Test("reads the terms as the web shows them")
  func readsTheTerms() throws {
    let terms = try policy("terms")
    #expect(
      terms[0]
        == .paragraph([PolicyRun(text: "Last updated October 12, 2026")], updated: true))
    let body = terms[1].runs
    #expect(
      body.first?.text.hasPrefix(
        "Reader is a free app for reading the feeds you choose. The feeds") == true)
    #expect(body[1] == PolicyRun(text: "privacy policy", href: "\(readerSiteUrl)/privacy"))
    #expect(
      body[3]
        == PolicyRun(text: "support@reader.hafa.cc", href: "mailto:support@reader.hafa.cc"))
    #expect(body[5] == PolicyRun(text: "contact page", href: "\(readerSiteUrl)/contact"))
    #expect(body.last == PolicyRun(text: "."))
  }

  @Test("reads the privacy policy's headings and lists")
  func readsThePrivacyPolicy() throws {
    let privacy = try policy("privacy")
    #expect(privacy[2] == .heading([PolicyRun(text: "What Reader reads")]))
    if case .bullet = privacy[3] {
    } else {
      Issue.record("expected a bullet, got \(privacy[3])")
    }
    let links = privacy.flatMap(\.runs).map(\.href).filter { href in !href.isEmpty }
    #expect(links.contains("\(readerSiteUrl)/delete"))
    #expect(links.contains("https://policies.google.com/privacy"))
    #expect(
      privacy.allSatisfy { block in
        block.runs.allSatisfy { run in !run.text.contains("  ") && !run.text.contains("\n") }
      })
  }
}
