import Testing

@testable import ReaderCore

struct AheadPicturesTest {
  @Test("the lead picture comes first unless the body shows it")
  func leadPictureFirst() {
    let body = "<p>x</p><img src=\"https://a.example/1.png\">"
    #expect(
      aheadPictures("https://a.example/lead.png", body) == [
        "https://a.example/lead.png", "https://a.example/1.png",
      ])
    #expect(aheadPictures("https://a.example/1.png", body) == ["https://a.example/1.png"])
  }

  @Test("only https pictures are taken, the largest srcset candidate first, at most four")
  func onlyHttpsPictures() {
    let body =
      "<img src=\"http://a.example/plain.png\">"
      + "<img src=\"data:image/png;base64,AAAA\">"
      + "<img src=\"https://a.example/small.png\" srcset=\"https://a.example/small.png 320w, https://a.example/big.png 1280w\">"
      + (1...5).map { number in "<img src=\"https://a.example/\(number).png\">" }.joined()
    #expect(
      aheadPictures("", body) == [
        "https://a.example/big.png", "https://a.example/1.png", "https://a.example/2.png",
        "https://a.example/3.png",
      ])
  }

  @Test("neighbors follow the way the reader is moving")
  func neighborsFollowTheReader() {
    let rows = ["a", "b", "c"].map { id in
      Entry(
        id: id, feedId: "f", guid: id, title: id, url: "", published: 0, dated: false,
        author: "", imageUrl: "", excerpt: "", summary: "", categories: [], read: false,
        starred: false, addedAt: 0)
    }
    #expect(neighborsOf(rows, "b", 1) == Neighbors(ahead: rows[2], behind: rows[0]))
    #expect(neighborsOf(rows, "b", -1) == Neighbors(ahead: rows[0], behind: rows[2]))
    #expect(neighborsOf(rows, "c", 1) == Neighbors(ahead: nil, behind: rows[1]))
    #expect(neighborsOf(rows, "missing", 1) == Neighbors(ahead: nil, behind: nil))
  }
}
