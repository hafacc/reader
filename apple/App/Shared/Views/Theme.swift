import ReaderCore
import ReaderState
import ReaderSync
import SwiftUI

extension Color {
  /// Tinted background behind accented things.
  static let accentSoft = Color("AccentSoft")
  /// A set star, and sync needing attention.
  static let star = Color("Star")
  /// Sync up to date.
  static let syncOk = Color("SyncOk")
  /// Titles of read articles, topics on a row, and the empty list's icon.
  static let readTitle = Color("ReadTitle")
  /// The loading screen behind the logo.
  static let launchPage = Color("LaunchPage")
}

extension ReadingFont {
  /// The font's family name, as its bundled file registers it.
  var familyName: String {
    switch self {
    case .literata: "Literata"
    case .publicSans: "Public Sans"
    }
  }

  /// The font's name in the settings.
  var label: String {
    switch self {
    case .literata: Copy.fontLiterata
    case .publicSans: Copy.fontPublicSans
    }
  }

  /// The family at `size` points, scaling with Dynamic Type like `style`.
  func font(size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
    .custom(familyName, size: size, relativeTo: style)
  }
}

private struct ReadingFontKey: EnvironmentKey {
  static let defaultValue = ReadingFont.literata
}

extension EnvironmentValues {
  /// The font for article titles and text, and the large headings.
  var readingFont: ReadingFont {
    get { self[ReadingFontKey.self] }
    set { self[ReadingFontKey.self] = newValue }
  }
}

/// Words for why a feed cannot be read, in the web app's wording.
func problemText(_ problem: FeedProblem) -> String {
  switch problem {
  case .noAnswer: Copy.errorNoAnswer
  case .notAFeed: Copy.errorNotAFeed
  case .notWebAddress: Copy.errorNotHttps
  case .notHttps: Copy.errorNotHttpsFeed
  case .httpRefused: Copy.errorHttpRefused
  case .httpFeed: Copy.errorHttpFeed
  case .unreadable: Copy.errorUnreadable
  case .status(let status):
    switch status {
    case 401, 403: Copy.errorRefused
    case 404, 410: Copy.errorMissing
    case 429: Copy.errorTooMany
    case 500...599: Copy.errorSiteTrouble
    default: Copy.errorStatus(status)
    }
  }
}

/// Words for a stored problem code; empty for none.
func problemText(code: String) -> String {
  feedProblemFromCode(code).map(problemText) ?? ""
}

/// Words for a sync status; signed out reads as the way to sign in.
func syncStatusText(_ status: SyncStatus) -> String {
  switch status {
  case .off: Copy.syncSignIn
  case .connecting: Copy.syncConnecting
  case .syncing: Copy.syncSyncing
  case .synced: Copy.syncSynced
  case .offline: Copy.syncOffline
  case .error: Copy.syncError
  case .waiting: Copy.syncWaiting
  }
}

/// The SF Symbol for a sync status.
func syncStatusSymbol(_ status: SyncStatus) -> String {
  switch status {
  case .connecting, .syncing: "arrow.triangle.2.circlepath.icloud"
  case .synced: "checkmark.icloud"
  case .offline: "icloud.slash"
  case .error: "exclamationmark.icloud"
  case .off, .waiting: "icloud"
  }
}

/// The color of a sync status: green synced, accent at work, amber needing attention, gray
/// otherwise.
func syncStatusColor(_ status: SyncStatus) -> Color {
  switch status {
  case .synced: .syncOk
  case .syncing, .connecting: .accentColor
  case .error, .waiting: .star
  case .offline, .off: .secondary
  }
}

/// The name of a view in the reader's words.
func viewTitleText(_ title: ViewTitle) -> String {
  switch title {
  case .allItems: Copy.allItems
  case .starred: Copy.starred
  case .named(let name): name
  }
}
