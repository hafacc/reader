#if DEBUG
  import Foundation
  import ReaderCore
  import ReaderState
  import ReaderSync

  /// A screen the demo opens at launch (`-demoScreen <name>`), for checking and screenshots.
  enum DemoScreen: String {
    /// The feed list.
    case feeds
    /// All items' article list.
    case list
    /// An article with pictures.
    case article
    /// Harbor Daily's view settings.
    case settings
    /// All items with the message about delayed checks.
    case delayed
    /// An article's filters.
    case filters
    /// Adding a feed.
    case add
    /// The account, signed in with Google.
    case account
    /// The account, signed in with Apple with its email address and name withheld, just after
    /// trying to connect another account's Google sign-in.
    case accountApple = "account-apple"
    /// The account, with Google and Apple connected.
    case accountBoth = "account-both"
    /// The account, just after trying to connect a sign-in whose email address is another account's.
    case accountEmailTaken = "account-email-taken"
    /// The account, asking about this device's feeds just after signing in.
    case joining
    /// The account, signing in offline on a device with feeds.
    case joiningOffline = "joining-offline"
    /// The account, asking about changes that could not be sent when signing out.
    case unsent
    /// The account, signing out.
    case signingOut = "signing-out"
    /// The account, signed out.
    case signedOut = "signed-out"
    /// The account, signed out after deleting it stopped halfway.
    case deleteUnfinished = "delete-unfinished"
    /// First run: no feeds.
    case empty
    /// A list with nothing unread in it.
    case caughtUp = "caught-up"
    /// The loading screen.
    case loading
    /// The contact page.
    case contact
    /// The privacy policy.
    case privacy
    /// A failing feed's list.
    case failing
    /// The database could not be opened.
    case storeFailed
  }

  /// Runs the app on made-up feeds in memory when launched with `-demo` or `-demoScreen <name>`.
  @MainActor
  enum DemoLaunch {
    /// The demo's screens, or nil when the launch asks for no demo.
    static func make() -> AppLaunch? {
      let arguments = ProcessInfo.processInfo.arguments
      var screen: DemoScreen?
      if let index = arguments.firstIndex(of: "-demoScreen"), index + 1 < arguments.count {
        screen = DemoScreen(rawValue: arguments[index + 1])
      }
      if !arguments.contains("-demo") && screen == nil {
        return nil
      } else if screen == .storeFailed {
        return AppLaunch(app: nil, readingFont: DemoPreferences().readingFont)
      } else {
        return launch(screen)
      }
    }

    /// The demo's app, opened at `screen`.
    private static func launch(_ screen: DemoScreen?) -> AppLaunch {
      ImageLoader.shared.localPictures = DemoPictures.all()
      let (entries, bodies) = DemoData.entries()
      let store =
        screen == .empty
        ? DemoStore(feeds: [], entries: [], bodies: [:], settings: [:])
        : DemoStore(
          feeds: DemoData.feeds(), entries: entries, bodies: bodies,
          settings: DemoData.settings())
      let preferences = DemoPreferences()
      let model = ReaderModel(store: store, preferences: preferences, fetcher: DemoData.fetcher)
      let app = AppModel(model: model, preferences: preferences)
      app.holdLoading = screen == .loading
      app.sheetsStartLarge = screen == .settings
      if screen == .empty || screen == .signedOut {
        app.syncOverride = SyncUi(report: SyncReport(status: .off))
      } else if screen == .account {
        app.syncOverride = SyncUi(
          report: SyncReport(
            status: .synced, email: "reader@example.com", retention: 90, feedsKnown: true,
            caughtUp: true, signedIn: true, providers: [.google]))
      } else if screen == .accountApple {
        app.syncOverride = SyncUi(
          report: SyncReport(
            status: .synced, feedsKnown: true, caughtUp: true, signedIn: true, providers: [.apple]),
          connectProblem: .inUse)
      } else if screen == .accountEmailTaken {
        app.syncOverride = SyncUi(
          report: SyncReport(
            status: .synced, feedsKnown: true, caughtUp: true, signedIn: true, providers: [.apple]),
          connectProblem: .emailInUse)
      } else if screen == .joining || screen == .joiningOffline {
        app.syncOverride = SyncUi(
          report: SyncReport(
            status: screen == .joining ? .waiting : .offline, email: "reader@example.com",
            signedIn: true, providers: [.google]),
          joining: true, missingFeeds: screen == .joining ? DemoData.feeds().count : nil)
      } else if screen == .unsent || screen == .signingOut {
        app.syncOverride = SyncUi(
          report: SyncReport(
            status: screen == .unsent ? .offline : .syncing, email: "reader@example.com",
            retention: 90, feedsKnown: true, caughtUp: true, signedIn: true, providers: [.google]),
          signingOut: screen == .signingOut, unsent: screen == .unsent)
      } else if screen == .deleteUnfinished {
        app.syncOverride = SyncUi(report: SyncReport(status: .off), deleteFailed: true)
      } else if screen == .accountBoth {
        app.syncOverride = SyncUi(
          report: SyncReport(
            status: .synced, email: "x7k2m9q4wz@privaterelay.appleid.com", feedsKnown: true,
            caughtUp: true, signedIn: true, name: "Sam Reader", providers: [.google, .apple]))
      }
      Task {
        try? await model.load()
        open(screen, app: app)
      }
      return AppLaunch(app: app, readingFont: preferences.readingFont)
    }

    private static func open(_ screen: DemoScreen?, app: AppModel) {
      let harbor = feedId("https://news.example.com/feed.xml")
      switch screen {
      case .feeds: app.showFeeds()
      case .article:
        app.pick(.all)
        if let entry = app.model.view().visible.first(where: { entry in !entry.imageUrl.isEmpty }) {
          app.openEntry(entry.id)
        }
      case .settings:
        app.pick(.feedView(harbor))
        app.sheet = .settings
      case .filters:
        app.pick(.feedView(harbor))
        if let entry = app.model.view().visible.first {
          app.openEntry(entry.id)
          app.sheet = .filters
        }
      case .delayed:
        app.pick(.all)
        app.notify(Copy.checksDelayed, action: .openSettings)
      case .add: app.sheet = .add
      case .account, .accountApple, .accountBoth, .accountEmailTaken, .signedOut,
        .deleteUnfinished, .joining, .joiningOffline, .unsent, .signingOut:
        app.show(.account)
      case .contact: app.show(.contact)
      case .privacy: app.show(.privacy)
      case .failing: app.pick(.feedView(feedId("https://signal.example.org/feed")))
      case .caughtUp:
        app.pick(.all)
        app.model.markAllRead()
        app.model.letIn()
      case .list, .empty, .loading, .storeFailed, nil: app.pick(.all)
      }
    }
  }
#endif
