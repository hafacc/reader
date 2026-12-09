import SwiftSoup
import Testing

@testable import ReaderCore

struct OrderAndPicturesTest {
  private func entry(_ id: String, _ published: Int64, _ addedAt: Int64, _ position: Int) -> Entry {
    Entry(
      id: id, feedId: "f", guid: id, title: id, url: "", published: published, dated: true,
      author: "", imageUrl: "", excerpt: "", summary: "", categories: [], read: false,
      starred: false, addedAt: addedAt, position: position)
  }

  /// The `img`s of `body` mapped by `transform`, while their document, which their parents
  /// only weakly reference, is still held.
  private func images<Result>(_ body: String, _ transform: (Element) -> Result) throws -> [Result] {
    let document = try SwiftSoup.parseBodyFragment(body)
    return withExtendedLifetime(document) {
      ((try? document.select("img").array()) ?? []).map(transform)
    }
  }

  @Test("equal dates go by later sighting, then place in the feed, then id")
  func equalDates() {
    let entries = [
      entry("d", 100, 1, 0),
      entry("c", 100, 2, 1),
      entry("b", 100, 2, 0),
      entry("a", 200, 1, 5),
      entry("e", 100, 2, 1),
    ]
    let sorted = entries.sortedWith(newestFirst)
    #expect(sorted.map(\.id) == ["a", "b", "c", "e", "d"])
    #expect(
      entries.sortedWith { first, second in newestFirst(second, first) }.map(\.id) == [
        "d", "e", "c", "b", "a",
      ])
    #expect(sorted == entries.reversed().sortedWith(newestFirst))
  }

  @Test("the same date, sighting and place fall back to guid and address before id")
  func guidAndAddress() {
    func item(_ id: String, _ guid: String, _ url: String) -> Entry {
      var made = entry(id, 100, 1, 0)
      made.guid = guid
      made.url = url
      return made
    }
    let entries = [item("a", "g2", "u1"), item("b", "g1", "u2"), item("c", "g1", "u1")]
    #expect(entries.sortedWith(newestFirst).map(\.id) == ["c", "b", "a"])
  }

  @Test("a lead image the body already shows is hidden, however its address is written")
  func leadImageShown() {
    let image = "https://i.example/x.png?w=1&#038;h=2"
    #expect(!showsLeadImage(image, #"<p><img src="https://i.example/x.png?w=1&amp;h=2"></p>"#))
    #expect(
      !showsLeadImage(
        "https://i.example/y.png",
        #"<picture><source srcset="https://i.example/y.png 2x"></picture>"#))
    #expect(showsLeadImage(image, #"<p><img src="https://i.example/other.png"></p>"#))
    #expect(showsLeadImage("https://i.example/z.png", ""))
    #expect(!showsLeadImage("", "<p>text</p>"))
  }

  @Test("a lead image stored as the body picture's largest candidate is hidden")
  func largestCandidateHidden() {
    let body = sanitize(
      #"<img width="300" src="/three-300.jpg" srcset="/three-300.jpg 300w, /three-1024.jpg 1024w">"#,
      baseUrl: "https://pictures.example.com/wider-body")
    #expect(!showsLeadImage("https://pictures.example.com/three-1024.jpg", body))
  }

  @Test("the largest srcset picture is chosen")
  func largestSrcset() {
    #expect(
      bestSrcsetCandidate(
        "https://i.example/s.png 320w, https://i.example/l.png 1280w, https://i.example/m.png 640w")
        == "https://i.example/l.png")
    #expect(bestSrcsetCandidate("a.png 1x, b.png 2x") == "b.png")
    #expect(bestSrcsetCandidate("") == "")
  }

  @Test("a picture's sources that fit every screen are weighed with its srcset")
  func pictureSources() throws {
    let body = """
      <picture>
        <source media="(min-width: 900px)" srcset="https://i.example/wide.jpg 2400w">
        <source type="image/jxl" srcset="https://i.example/big.jxl 2000w">
        <source type="image/webp" srcset="https://i.example/big.webp 1600w, https://i.example/small.webp 400w">
        <img src="https://i.example/small.jpg" srcset="https://i.example/medium.jpg 800w">
      </picture>
      <img src="https://i.example/plain.jpg" width="300" srcset="https://i.example/double.jpg 2x">
      <img src="https://i.example/only.jpg">
      """
    #expect(
      try images(body, pictureAddress) == [
        "https://i.example/big.webp", "https://i.example/double.jpg", "https://i.example/only.jpg",
      ])
  }

  @Test("a picture is sized by its declared width, else by its density")
  func pictureSized() throws {
    let body = """
      <img width="300" srcset="https://i.example/a.jpg 1x, https://i.example/a@2x.jpg 2x">
      <img width="100" src="https://i.example/800px.jpg">
      <img srcset="https://i.example/b.jpg 1x, https://i.example/b@2x.jpg 2x">
      <img srcset="https://i.example/c.jpg 640w">
      <img src="https://i.example/d.jpg">
      <img srcset="https://i.example/e.jpg 0x">
      """
    let choices = try images(body, pictureChoice)
    #expect(
      choices == [
        PictureChoice(address: "https://i.example/a@2x.jpg", declaredWidth: 300, density: 2),
        PictureChoice(address: "https://i.example/800px.jpg", declaredWidth: 100, density: 1),
        PictureChoice(address: "https://i.example/b@2x.jpg", declaredWidth: 0, density: 2),
        PictureChoice(address: "https://i.example/c.jpg", declaredWidth: 0, density: 1),
        PictureChoice(address: "https://i.example/d.jpg", declaredWidth: 0, density: 1),
        PictureChoice(address: "https://i.example/e.jpg", declaredWidth: 0, density: 1),
      ])
    #expect(
      choices.map { choice in choice.displayWidth(600) } == [300, 100, 300, 600, 600, 600])
  }
}
