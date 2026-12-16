import Foundation
import Testing

@testable import ReaderCore

struct DecodeTest {
  // "café" in windows-1252.
  private let cafe: [UInt8] = [0x63, 0x61, 0x66, 0xE9]

  @Test("the Content-Type charset decides the text")
  func contentTypeCharset() {
    #expect(decodeBody(cafe, contentType: "application/rss+xml; charset=windows-1252") == "café")
  }

  @Test("an XML declaration's encoding is used when the header names none")
  func xmlDeclarationEncoding() {
    let bytes = Array("<?xml version=\"1.0\" encoding=\"ISO-8859-1\"?><t>".utf8) + cafe
    #expect(decodeBody(bytes, contentType: "text/xml").hasSuffix("<t>café"))
  }

  @Test("latin1 and ASCII labels read as windows-1252, as browsers do")
  func latinLabelsReadAsWindows1252() {
    let quote: [UInt8] = [0x93, 0x68, 0x69, 0x94]
    #expect(decodeBody(quote, contentType: "text/xml; charset=iso-8859-1") == "\u{201C}hi\u{201D}")
    #expect(decodeBody(quote, contentType: "text/xml; charset=US-ASCII") == "\u{201C}hi\u{201D}")
    #expect(decodeBody(quote, contentType: "text/xml; charset=latin1") == "\u{201C}hi\u{201D}")
  }

  @Test("UTF-8 is the default, a byte order mark wins and unknown names fall through")
  func utf8Default() {
    let utf8 = Array("café".utf8)
    #expect(decodeBody(utf8, contentType: "") == "café")
    #expect(decodeBody(utf8, contentType: "text/xml; charset=no-such-set") == "café")
    let marked: [UInt8] = [0xEF, 0xBB, 0xBF] + utf8
    #expect(decodeBody(marked, contentType: "text/xml; charset=windows-1252") == "café")
  }
}
