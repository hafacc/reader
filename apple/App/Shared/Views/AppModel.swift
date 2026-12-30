import Foundation
import ReaderCore
import ReaderState
import ReaderSync
import SwiftUI

/// A screen pushed onto the navigation stack over the feed list.
enum Route: Hashable {
  /// The article list of the current view.
  case list
  /// The open article.
  case article
  /// Sign-in and sync.
  case account
  /// How to reach support.
  case contact
  /// The privacy policy.
  case privacy
  /// The terms of service.
  case terms
}

/// A short message, with a button when there is something to do about it.
struct Notice: Equatable {
  /// What it says.
  let text: String
  /// What its button does; nil for no button.
  var action: NoticeAction?
}

/// What a notice's button does.
enum NoticeAction {
  /// Opens the app's page in Settings.
  case openSettings
}

/// A sheet over the current screen.
enum Sheet: String, Identifiable {
  /// The current view's settings.
  case settings
  /// Adding a feed.
  case add
  /// The open article's filters.
  case filters

  /// The sheet's name, which tells sheets apart.
  var id: String { rawValue }
}

/// Holds the reader for the screens: what they show, where the person is, the loading screen and
/// sync. Views act through it, never on the store.
@MainActor
@Observable
final class AppModel {
  /// The reader.
  let model: ReaderModel
  /// What the sync section shows instead of the engine's, as the demo's made-up account.
  var syncOverride: SyncUi?
  /// Opens sheets that have several heights at their largest, for the demo's screenshots.
  var sheetsStartLarge = false
  /// Holds the loading screen up while true, for the demo's loading screen.
  var holdLoading = false
  /// The screens over the feed list.
  private(set) var path: [Route] = [.list]
  /// The sheet on show.
  var sheet: Sheet?
  /// A web page open in Safari's view.
  var webPage: WebPage?
  /// A short message shown at the bottom for a moment.
  private(set) var notice: Notice?
  /// The loading screen.
  let loading: LoadingScreen
  /// The font for article titles and text on this device.
  private(set) var readingFont: ReadingFont

  private let preferences: any ReaderPreferences
  private let services: AppServices?
  // Refreshes started here and not yet ended, so the list shows one at once.
  private var refreshesStarted = 0
  // Whether the account's data holds the loading screen: from opening and from signing in or
  // replacing this device's data, until the screen lets the person in.
  private var accountAwaited = true
  // Whether opening still waits for the checks of feeds past due.
  private var openingChecks = true
  private var noticeTask: Task<Void, Never>?

  /// Screens for the app's reader and sync; nil while the database cannot be opened.
  convenience init?(services: AppServices) {
    if let model = services.model {
      self.init(model: model, preferences: services.preferences, services: services)
    } else {
      return nil
    }
  }

  /// Screens for `model`, whose small choices are kept in `preferences`, with sync from
  /// `services` when given.
  init(model: ReaderModel, preferences: any ReaderPreferences, services: AppServices? = nil) {
    self.model = model
    self.preferences = preferences
    self.services = services
    readingFont = preferences.readingFont
    let relay = LetInRelay()
    loading = LoadingScreen { relay.target?.letIn() }
    relay.target = self
  }

  /// The latest state with what the screens show of it, worked out off the main actor.
  var snapshot: Snapshot { model.snapshot ?? Snapshot(state: model.state, view: model.view()) }

  /// Everything the reader holds, as the screens show it.
  var state: ReaderState { snapshot.state }

  /// What the screens show.
  var view: ReaderView { snapshot.view }

  /// Sign-in and sync, once started; nil until then and when it could not start.
  var syncEngine: SyncEngine? { services?.sync }

  /// Whether sync could not start, so signing in cannot work.
  var syncBroken: Bool { services?.syncFailed ?? true }

  /// What the sync section shows: connecting until sync has started, and signed out if it could
  /// not.
  var syncUi: SyncUi {
    if let syncOverride {
      syncOverride
    } else if let syncEngine {
      syncEngine.ui.value
    } else if syncBroken {
      SyncUi(report: SyncReport(status: .off))
    } else {
      SyncUi(report: SyncReport(status: .connecting))
    }
  }

  /// Whether this build can sign in at all.
  var signInAvailable: Bool { services?.signInAvailable == true || syncOverride != nil }

  /// Whether feeds are being checked, from the moment a refresh is asked for here.
  var refreshing: Bool { model.state.refreshing || refreshesStarted > 0 }

  /// Whether the logo broadcasts: loading, refreshing or adding.
  var busy: Bool { !model.state.loaded || model.state.refreshing || model.state.adding }

  /// Whether something that can still change the lists is loading, which holds the loading screen.
  var gateBusy: Bool {
    holdLoading || openingChecks
      || loadingBusy(model.state, syncUi.report, awaited: accountAwaited)
  }

  /// Whether the loading screen covers what the screens draw now; see `covers`.
  var covered: Bool { covers(loading.gate, drawn: state, letIns: model.state.letIns) }

  /// Start the opening checks; call once, when the app shows.
  func start() {
    Task {
      try? await model.openChecks()
      openingChecks = false
      updateGate()
    }
  }

  /// Tell the loading screen whether it still has something to wait for.
  func updateGate() {
    loading.setBusy(gateBusy)
  }

  // Letting the person in stops the account's data from holding them again until they next sign
  // in.
  private func letIn() {
    accountAwaited = false
    model.letIn()
  }

  /// Show `text` at the bottom for a few seconds, longer with a button that does `action`.
  func notify(_ text: String, action: NoticeAction? = nil) {
    notice = Notice(text: text, action: action)
    noticeTask?.cancel()
    noticeTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(action == nil ? 4 : 10))
      if !Task.isCancelled {
        self?.notice = nil
      }
    }
  }

  /// Do what the notice's button says and take the notice away.
  func act(on action: NoticeAction) {
    noticeTask?.cancel()
    notice = nil
    switch action {
    case .openSettings:
      if let settings = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(settings)
      }
    }
  }

  /// Say that articles may be missed when a late check probably missed some while Background App
  /// Refresh is off for the app; call it while the app is on screen.
  func promptIfDelayed() {
    let denied = UIApplication.shared.backgroundRefreshStatus == .denied
    if model.takeDelayPrompt(restricted: denied) {
      notify(Copy.checksDelayed, action: .openSettings)
    }
  }

  /// Change the navigation stack, as Back and swipes do; leaving the article closes it.
  func setPath(_ next: [Route]) {
    let hadArticle = path.contains(.article)
    path = next
    if hadArticle, !next.contains(.article), !model.state.currentId.isEmpty {
      model.close()
    }
  }

  /// Go to `route` over the feed list, after the article list when it is the article.
  func show(_ route: Route) {
    closeArticle()
    setPath(route == .article ? [.list, .article] : [route])
  }

  /// Show the feed list.
  func showFeeds() {
    setPath([])
  }

  /// Show a view's article list.
  func pick(_ selection: Selection) {
    model.select(selection)
    sheet = nil
    setPath([.list])
  }

  /// Go to All items and check every feed.
  func goHome() {
    pick(.all)
    Task { await refreshAll() }
  }

  /// Open an article from the list or the pager.
  func openEntry(_ id: String) {
    model.open(id)
    if path.last != .article {
      setPath([.list, .article])
    }
  }

  /// Leave the open article for the list.
  func closeArticle() {
    if path.last == .article {
      setPath(Array(path.dropLast()))
    } else if !model.state.currentId.isEmpty {
      model.close()
    }
  }

  /// Open the article after (`step` 1) or before (-1) the open one in the list; past either end,
  /// close it.
  func step(_ step: Int) {
    let rows = view.visible
    if let index = rows.firstIndex(where: { entry in entry.id == model.state.currentId }),
      rows.indices.contains(index + step)
    {
      openEntry(rows[index + step].id)
    } else {
      closeArticle()
    }
  }

  /// Check the feeds of the view on show; ends once the list shows what came.
  func refreshView() async {
    refreshesStarted += 1
    defer { refreshesStarted -= 1 }
    try? await model.refreshView()
    await model.awaitSnapshot()
  }

  /// Check every feed; ends once the lists show what came.
  func refreshAll() async {
    refreshesStarted += 1
    defer { refreshesStarted -= 1 }
    try? await model.refresh()
    await model.awaitSnapshot()
  }

  /// Choose the reading font, and remember it.
  func chooseReadingFont(_ font: ReadingFont) {
    readingFont = font
    preferences.readingFont = font
  }

  /// Sign in with `provider` and start syncing.
  func signIn(with provider: AccountProvider) {
    if let syncEngine {
      accountAwaited = true
      syncEngine.signIn(with: provider)
    } else {
      show(.account)
    }
  }

  /// Add this device's data to the account that signed in.
  func addLocal() {
    accountAwaited = true
    syncEngine?.addLocal()
  }

  /// Replace this device's data with that of the account that signed in.
  func replaceLocal() {
    accountAwaited = true
    syncEngine?.replaceLocal()
  }

  /// Whether nothing is over the screens, so a question can show.
  private var canAsk: Bool { sheet == nil && webPage == nil && !covered }

  /// Whether to ask what to do with this device's feeds.
  var asksAboutFeeds: Bool { canAsk && syncUi.missingFeeds != nil }

  /// Whether to ask about signing out before every change has reached the account.
  var asksAboutUnsent: Bool { canAsk && syncUi.unsent }

  /// Open `url` in Safari's view, or a mail link in Mail.
  func open(_ url: URL) {
    if url.scheme == "https" {
      webPage = WebPage(url: url)
    } else {
      UIApplication.shared.open(url)
    }
  }

  /// Open a link from one of the info pages: another of them in the app, anything else outside.
  func openInfoLink(_ url: URL) {
    let site = SyncConfig.siteURL.absoluteString
    var address = url.absoluteString
    if address.hasPrefix("\(readerAssetScheme):") {
      address = site + url.path
    }
    while address.hasSuffix("/") {
      address.removeLast()
    }
    switch address {
    case "\(site)/privacy": setPath(path + [.privacy])
    case "\(site)/terms": setPath(path + [.terms])
    case "\(site)/contact": setPath(path + [.contact])
    default: open(URL(string: address) ?? url)
    }
  }

  /// Subscribe to `input`; throws why when no feed is found. Leaves the add sheet and shows the
  /// list once added.
  func addFeed(_ input: String) async throws {
    try await model.addFeed(input)
    if sheet == .add {
      sheet = nil
      setPath([.list])
    }
  }

  /// Import OPML text into `group` (nil keeps the file's folders, empty is no group), then show
  /// the list when anything was new; says so when nothing was, when http feeds were left out, or
  /// when the file cannot be read.
  func importOpml(_ source: String?, group: String?) async {
    var result: ImportResult?
    if let source {
      result = try? await model.importOpml(source, group: group)
    }
    if let result {
      if result.found == 0 {
        notify(Copy.importNone)
      } else if result.skipped > 0 {
        notify(Copy.importSkippedHttp(result.skipped))
      } else if result.added == 0 {
        notify(Copy.importNothingNew)
      }
      if result.added > 0, sheet == .add {
        sheet = nil
        setPath([.list])
      }
    } else {
      notify(Copy.importFailed)
    }
  }
}

/// Passes the loading screen's letting the person in on to the screens, which it is made before.
@MainActor
private final class LetInRelay {
  weak var target: AppModel?
}
