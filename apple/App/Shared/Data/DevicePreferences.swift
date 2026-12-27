import Foundation
import ReaderState
import ReaderSync

private let unreadKey = "unread-only"
private let viewKey = "view"
private let readingFontKey = "reading-font"
private let delayPendingKey = "delay-pending"
// stored values, the same as the web's and Android's
private let literataValue = "literata"
private let publicSansValue = "public-sans"

/// The reader's small choices in user defaults, under the keys Android keeps them by.
@MainActor
final class DeviceReaderPreferences: ReaderPreferences {
  private let defaults: UserDefaults

  /// Choices kept in `defaults`.
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// The unread-only switch; on until changed.
  var unreadOnly: Bool {
    get { defaults.object(forKey: unreadKey) as? Bool ?? true }
    set { defaults.set(newValue, forKey: unreadKey) }
  }

  /// Key of the last view shown; `all` until one is chosen.
  var lastView: String {
    get { defaults.string(forKey: viewKey) ?? "all" }
    set { defaults.set(newValue, forKey: viewKey) }
  }

  /// The font for article text and titles; Literata until changed.
  var readingFont: ReadingFont {
    get { defaults.string(forKey: readingFontKey) == publicSansValue ? .publicSans : .literata }
    set {
      defaults.set(
        newValue == .publicSans ? publicSansValue : literataValue, forKey: readingFontKey)
    }
  }

  /// Whether a late check probably missed articles and the person has not been told.
  var delayPending: Bool {
    get { defaults.bool(forKey: delayPendingKey) }
    set { defaults.set(newValue, forKey: delayPendingKey) }
  }
}

/// Sync's small values in user defaults; its keys carry their own `h-reader:` prefix.
@MainActor
final class DeviceSyncPreferences: SyncPreferences {
  private let defaults: UserDefaults

  /// Values kept in `defaults`.
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  /// A stored value, or nil.
  func get(_ key: String) -> String? {
    defaults.string(forKey: key)
  }

  /// Store a value; nil removes it.
  func set(_ key: String, _ value: String?) {
    if let value {
      defaults.set(value, forKey: key)
    } else {
      defaults.removeObject(forKey: key)
    }
  }
}
