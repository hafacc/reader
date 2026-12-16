import ReaderState
import SwiftUI

/// The Reader app: feeds fetched and kept on the device, with optional sync.
///
/// Debug builds launched with `-demo` (and optionally `-demoScreen <name>`) run on made-up feeds
/// in memory instead; see `DemoLaunch`.
@main
struct ReaderApp: App {
  @State private var launch = Self.makeLaunch()

  var body: some Scene {
    WindowGroup {
      if let app = launch.app {
        RootView()
          .environment(app)
      } else {
        StoreFailedScreen(readingFont: launch.readingFont) { launch.retry() }
      }
    }
  }

  private static func makeLaunch() -> AppLaunch {
    #if DEBUG
      if let demo = DemoLaunch.make() {
        return demo
      }
    #endif
    return AppLaunch(services: AppServices())
  }
}

/// What the app opens on: the reader's screens, or, while the database cannot be opened, a message
/// with a way to try again.
@MainActor
@Observable
final class AppLaunch {
  /// The screens, once the database is open; nil while it cannot be.
  private(set) var app: AppModel?
  /// The font for titles on this device.
  let readingFont: ReadingFont

  @ObservationIgnored private let services: AppServices?

  /// The app's screens on `services`, made once its database is open.
  init(services: AppServices) {
    self.services = services
    readingFont = services.preferences.readingFont
    app = AppModel(services: services)
  }

  /// Fixed screens `app`, or the message when nil, as the demo shows them.
  init(app: AppModel?, readingFont: ReadingFont) {
    services = nil
    self.app = app
    self.readingFont = readingFont
  }

  /// Try again to open the database, and show the screens if it opens.
  func retry() {
    if app == nil, let services {
      services.openStore()
      app = AppModel(services: services)
    }
  }
}
