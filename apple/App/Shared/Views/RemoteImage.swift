import SwiftUI
import UIKit

/// Loads pictures from their sites once and keeps them in memory, so rows scrolling back show them
/// at once. Requests carry no referrer and no cookies.
@MainActor
final class ImageLoader {
  /// The app's loader.
  static let shared = ImageLoader()

  /// Pictures served without the network, by address; the demo's made-up pictures.
  var localPictures: [String: Data] = [:]

  private let cache = NSCache<NSString, UIImage>()
  // Addresses that will never give a picture: refused, missing or not a picture. One the network
  // failed is tried again the next time it shows.
  private var failed = Set<String>()
  private var loading: [String: Task<Loaded, Never>] = [:]
  private let session: URLSession = {
    let configuration = URLSessionConfiguration.default
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    configuration.requestCachePolicy = .returnCacheDataElseLoad
    return URLSession(configuration: configuration)
  }()

  private init() {
    cache.countLimit = 400
  }

  /// The picture at `address` if it is already in memory.
  func cached(_ address: String) -> UIImage? {
    cache.object(forKey: address as NSString)
  }

  /// The picture at `address`, loaded once; nil when it cannot be loaded now. Only https and data
  /// addresses are fetched.
  func image(_ address: String) async -> UIImage? {
    if let image = cached(address) {
      return image
    } else if failed.contains(address) {
      return nil
    } else if let running = loading[address] {
      return await running.value.image
    } else {
      let local = localPictures[address]
      let session = session
      let task = Task.detached(priority: .utility) { () -> Loaded in
        if let local {
          return Loaded(UIImage(data: local))
        } else if let url = URL(string: address), url.scheme == "https" || url.scheme == "data" {
          return await Self.download(url, session)
        } else {
          return Loaded(nil)
        }
      }
      loading[address] = task
      let loaded = await task.value
      loading[address] = nil
      if let image = loaded.image {
        cache.setObject(image, forKey: address as NSString)
      } else if loaded.lasting {
        failed.insert(address)
      }
      return loaded.image
    }
  }

  /// The picture at `url`, fetched with `session`.
  nonisolated private static func download(_ url: URL, _ session: URLSession) async -> Loaded {
    if let (data, response) = try? await session.data(from: url) {
      if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        // a timeout, too many requests or a server's trouble may pass
        let lasting =
          (400..<500).contains(http.statusCode) && ![408, 429].contains(http.statusCode)
        return lasting ? Loaded(nil) : .unreachable
      } else {
        // Preparing gives nil for some pictures that draw fine, such as palette PNGs.
        return Loaded(UIImage(data: data).map { image in image.preparingForDisplay() ?? image })
      }
    } else {
      return .unreachable
    }
  }

  /// What one load gave: the picture, or whether its failure will last.
  private struct Loaded: Sendable {
    /// The picture; nil when it failed.
    var image: UIImage?
    /// Whether a failure will last, so the address is not tried again.
    var lasting: Bool

    /// A failure that may pass, such as no network.
    static let unreachable = Loaded(image: nil, lasting: false)

    /// A picture, or a failure that will last for nil.
    init(_ image: UIImage?) {
      self.image = image
      lasting = image == nil
    }

    private init(image: UIImage?, lasting: Bool) {
      self.image = image
      self.lasting = lasting
    }
  }
}

/// A picture from an address, filling its frame (or fitting in it), with `placeholder` until it
/// loads and when it fails; `onFail` hears of a failure.
struct RemoteImage<Placeholder: View>: View {
  /// The picture's address.
  let address: String
  /// Whether it fits whole in its frame rather than filling it.
  var fits = false
  /// What shows until it loads, and instead when it fails.
  @ViewBuilder let placeholder: () -> Placeholder
  /// Called when the picture fails to load.
  var onFail: () -> Void = {}

  @State private var image: UIImage?

  var body: some View {
    Group {
      if let image = image ?? ImageLoader.shared.cached(address) {
        Image(uiImage: image)
          .resizable()
          .aspectRatio(contentMode: fits ? .fit : .fill)
      } else {
        placeholder()
      }
    }
    .task(id: address) {
      image = ImageLoader.shared.cached(address)
      if image == nil, !address.isEmpty {
        image = await ImageLoader.shared.image(address)
        if image == nil {
          onFail()
        }
      }
    }
  }
}
