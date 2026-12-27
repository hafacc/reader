import Testing

@testable import Reader

@MainActor
@Test func webViewsHandedBackKeepTheirPage() {
  let (first, firstLoaded) = WebViewPool.take(for: "<p>pool one</p>")
  let (second, secondLoaded) = WebViewPool.take(for: "<p>pool two</p>")
  #expect(!firstLoaded && !secondLoaded)
  #expect(first !== second)
  WebViewPool.giveBack(first, showing: "<p>pool one</p>")
  WebViewPool.giveBack(second, showing: "<p>pool two</p>")
  let (again, loaded) = WebViewPool.take(for: "<p>pool one</p>")
  #expect(again === first)
  #expect(loaded)
  WebViewPool.giveBack(again, showing: "<p>pool one</p>")
}

@MainActor
@Test func theWebViewKeptLongestLosesItsPage() {
  let pages = (0...4).map { number in "<p>page \(number)</p>" }
  let taken = pages.map { page in WebViewPool.take(for: page).webView }
  for (page, webView) in zip(pages, taken) {
    WebViewPool.giveBack(webView, showing: page)
  }
  #expect(!WebViewPool.take(for: pages[0]).loaded)
  #expect(WebViewPool.take(for: pages[4]).loaded)
}
