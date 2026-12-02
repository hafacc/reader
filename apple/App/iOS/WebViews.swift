import SafariServices
import SwiftUI
import WebKit

/// The scheme the app's own files are served at inside web views, such as the reading fonts.
let readerAssetScheme = "reader-asset"

/// Serves the app's bundled files at `reader-asset:///<name>` to web views.
private final class AssetSchemeHandler: NSObject, WKURLSchemeHandler {
  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    guard let url = task.request.url,
      let file = Bundle.main.url(forResource: url.lastPathComponent, withExtension: nil),
      let data = try? Data(contentsOf: file)
    else {
      task.didFailWithError(URLError(.fileDoesNotExist))
      return
    }
    let type =
      switch file.pathExtension {
      case "ttf": "font/ttf"
      case "html": "text/html"
      default: "application/octet-stream"
      }
    task.didReceive(
      URLResponse(
        url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: nil))
    task.didReceive(data)
    task.didFinish()
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

// The address app-made pages load at, so they can reach `readerAssetScheme` files.
private let pageBaseURL = URL(string: "\(readerAssetScheme):///")

/// Web views for app-made pages, made ahead and reused. Each new web view waits seconds for WebKit
/// to start a process for it, so the pool keeps spare ones with a page loaded, and pages that go
/// off screen hand theirs back.
@MainActor
enum WebViewPool {
  // How many loaded web views wait: an opened article builds its page and the two beside it.
  private static let spareCount = 3
  private static var spares: [WKWebView] = []

  private static let configuration: WKWebViewConfiguration = {
    let configuration = WKWebViewConfiguration()
    configuration.setURLSchemeHandler(AssetSchemeHandler(), forURLScheme: readerAssetScheme)
    configuration.dataDetectorTypes = []
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.websiteDataStore = .nonPersistent()
    return configuration
  }()

  /// Fills the pool, so the first article shows at once.
  static func warm() {
    while spares.count < spareCount {
      let webView = WKWebView(frame: .zero, configuration: configuration)
      webView.isOpaque = false
      webView.backgroundColor = .clear
      webView.scrollView.backgroundColor = .clear
      webView.allowsLinkPreview = true
      webView.loadHTMLString("", baseURL: pageBaseURL)
      spares.append(webView)
    }
  }

  /// A web view to show a page in; a spare is made to replace it.
  static func take() -> WKWebView {
    warm()
    let webView = spares.removeFirst()
    Task { warm() }
    return webView
  }

  /// Keeps `webView`, no longer shown, for another page.
  static func giveBack(_ webView: WKWebView) {
    webView.navigationDelegate = nil
    webView.loadHTMLString("", baseURL: pageBaseURL)
    webView.scrollView.contentOffset = .zero
    if spares.count < spareCount {
      spares.append(webView)
    }
  }
}

/// A web view showing a page of HTML the app made, transparent over the screen's background.
/// Following a link calls `onLink` instead of leaving the page.
struct HTMLView: UIViewRepresentable {
  /// The page.
  let html: String
  /// Called with the address of a link the person follows.
  let onLink: (URL) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeUIView(context: Context) -> WKWebView {
    let webView = WebViewPool.take()
    webView.navigationDelegate = context.coordinator
    return webView
  }

  func updateUIView(_ webView: WKWebView, context: Context) {
    context.coordinator.onLink = onLink
    if context.coordinator.shown != html {
      context.coordinator.shown = html
      webView.loadHTMLString(html, baseURL: pageBaseURL)
    }
  }

  static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
    WebViewPool.giveBack(webView)
  }

  /// Keeps what the view shows and sends followed links out.
  final class Coordinator: NSObject, WKNavigationDelegate {
    /// The page last loaded.
    var shown = ""
    /// Called with followed links.
    var onLink: (URL) -> Void = { _ in }

    func webView(
      _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
      if action.navigationType == .linkActivated, let url = action.request.url {
        decisionHandler(.cancel)
        onLink(url)
      } else {
        decisionHandler(.allow)
      }
    }
  }
}

/// A web page shown inside the app in Safari's own view.
struct SafariView: UIViewControllerRepresentable {
  /// The page.
  let url: URL

  func makeUIViewController(context: Context) -> SFSafariViewController {
    let configuration = SFSafariViewController.Configuration()
    configuration.entersReaderIfAvailable = false
    return SFSafariViewController(url: url, configuration: configuration)
  }

  func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

/// An address the app opens in Safari's view.
struct WebPage: Identifiable, Hashable {
  /// The page's address.
  let url: URL

  /// The address, which tells pages apart.
  var id: URL { url }
}
