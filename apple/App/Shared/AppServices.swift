import FirebaseCore
import Foundation
import Observation
import ReaderCore
import ReaderState
import ReaderSync
import os

private let logger = Logger(subsystem: "cc.hafa.reader", category: "services")

/// Everything the app runs on, made once: the database, the device's choices, the feed fetcher,
/// the reader, sync, and on iOS the background checks; the counterpart of Android's
/// `ReaderApplication`.
///
/// Make it in the app's initializer, since iOS wants the background refresh registered before
/// launch ends. The reader is ready at once and loads its data on first use; sync starts once that
/// data is loaded, as it compares against it, so ``sync`` is nil until then. When the database
/// cannot be opened, ``model`` stays nil and nothing starts, so nothing runs on an empty reader;
/// ``openStore()`` tries again. Sync listens to the
/// account only once a scene has come to the foreground; a launch just for a background refresh
/// only uploads.
///
/// While ``SyncConfig`` is not filled in, Firebase is not started: sync shows as off and signing in
/// fails at once (``signInAvailable`` is false).
///
/// ```swift
/// @main
/// struct ReaderApp: App {
///   @State private var services = AppServices()
///   var body: some Scene {
///     WindowGroup {
///       if let model = services.model { ContentView(model: model, sync: services.sync) }
///     }
///   }
/// }
/// ```
@MainActor
@Observable
final class AppServices {
  /// The reader: feeds, articles, views and checks; nil while the database cannot be opened.
  private(set) var model: ReaderModel?

  /// The reader's small choices on this device.
  let preferences: DeviceReaderPreferences

  /// Whether this build can sign in, which needs ``SyncConfig`` filled in.
  let signInAvailable: Bool

  /// Sign-in and sync, once the reader has loaded; nil until then, or when loading failed.
  private(set) var sync: SyncEngine?

  /// Whether sync could not start, so signing in cannot work.
  private(set) var syncFailed = false

  @ObservationIgnored private let network: NetworkMonitor
  #if os(iOS)
    /// Background refreshes and the foreground timer of due checks.
    @ObservationIgnored let backgroundChecks: BackgroundChecks
  #endif

  /// Register the background checks, then open the database and start the reader and sync.
  init() {
    network = NetworkMonitor()
    preferences = DeviceReaderPreferences()
    signInAvailable = SyncConfig.isSetUp
    #if os(iOS)
      // registered even when the database cannot be opened, since iOS allows it only at launch
      backgroundChecks = BackgroundChecks()
      backgroundChecks.onForeground = { [weak self] in
        self?.sync?.enterForeground()
      }
      backgroundChecks.onBackground = { [weak self] in
        await self?.sync?.flushAndWait()
      }
    #endif
    openStore()
  }

  /// Open the database and start the reader and sync on it; does nothing once it is open. When it
  /// cannot be opened, ``model`` stays nil.
  func openStore() {
    if model == nil {
      do {
        start(try SQLiteStore())
      } catch {
        logger.error("database could not be opened: \(String(describing: error))")
      }
    }
  }

  private func start(_ store: SQLiteStore) {
    let network = network
    #if os(iOS)
      let checks = backgroundChecks
      checks.earliestCheck = {
        let feeds = (try? await store.loadFeeds()) ?? []
        return feeds.filter { feed in !isPlainHttp(feed.url) }.map(\.schedule.nextFetch).min()
      }
      let onBackgroundWork: @MainActor () -> Void = { [weak checks] in
        checks?.finishInBackground()
      }
    #else
      let onBackgroundWork: @MainActor () -> Void = {}
    #endif
    let model = ReaderModel(
      store: store, preferences: preferences, fetcher: HttpFeedFetcher(),
      onBackgroundWork: onBackgroundWork,
      savingData: { network.savesData },
      online: { network.isOnline })
    self.model = model
    #if os(iOS)
      checks.model = model
    #endif
    Task {
      await startSync(model)
    }
  }

  private func startSync(_ model: ReaderModel) async {
    do {
      try await model.load()
      let (auth, backend) = syncServices()
      let engine = SyncEngine(
        auth: auth, backend: backend, host: model.syncHost,
        preferences: DeviceSyncPreferences(), inBackground: true)
      model.sync = engine
      sync = engine
      #if os(iOS)
        if backgroundChecks.shown {
          engine.enterForeground()
        }
      #else
        engine.enterForeground()
      #endif
    } catch {
      logger.error("sync could not start: \(String(describing: error))")
      // drops the changes kept for sync
      model.sync = nil
      syncFailed = true
    }
  }

  /// Firebase, started from ``SyncConfig``; nil while that is not filled in.
  private static func startFirebase() -> FirebaseApp? {
    if SyncConfig.isSetUp {
      let options = FirebaseOptions(
        googleAppID: SyncConfig.applicationID, gcmSenderID: SyncConfig.gcmSenderID)
      options.apiKey = SyncConfig.apiKey
      options.projectID = SyncConfig.projectID
      options.clientID = SyncConfig.iOSClientID
      FirebaseApp.configure(options: options)
      return FirebaseApp.app()
    } else {
      return nil
    }
  }

  /// Sign-in and the account's documents: Firebase's, or stand-ins while it is not set up.
  private func syncServices() -> (auth: any AccountAuth, backend: any SyncBackend) {
    #if os(iOS)
      if let firebase = Self.startFirebase() {
        return (
          FirebaseAccountAuth(app: firebase), FirebaseSyncBackend(app: firebase, network: network)
        )
      } else {
        let unavailable = UnavailableSync()
        return (unavailable, unavailable)
      }
    #else
      let unavailable = UnavailableSync()
      return (unavailable, unavailable)
    #endif
  }
}
