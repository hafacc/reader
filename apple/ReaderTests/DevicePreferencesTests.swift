import Foundation
import ReaderState
import Testing

@testable import Reader

/// Fresh user defaults of their own, so tests never touch the app's.
private func freshDefaults() -> UserDefaults {
  let name = "reader-tests-\(UUID().uuidString)"
  let defaults = UserDefaults(suiteName: name)!
  defaults.removePersistentDomain(forName: name)
  return defaults
}

@MainActor
@Test func readerPreferencesDefaultAndPersist() {
  let defaults = freshDefaults()
  let preferences = DeviceReaderPreferences(defaults: defaults)
  #expect(preferences.unreadOnly)
  #expect(preferences.lastView == "all")
  #expect(preferences.readingFont == .literata)
  #expect(!preferences.delayPending)

  preferences.unreadOnly = false
  preferences.lastView = "folder:News"
  preferences.readingFont = .publicSans
  preferences.delayPending = true
  let reopened = DeviceReaderPreferences(defaults: defaults)
  #expect(!reopened.unreadOnly)
  #expect(reopened.lastView == "folder:News")
  #expect(reopened.readingFont == .publicSans)
  #expect(reopened.delayPending)
  #expect(defaults.string(forKey: "reading-font") == "public-sans")

  reopened.readingFont = .literata
  #expect(defaults.string(forKey: "reading-font") == "literata")
}

@MainActor
@Test func syncPreferencesStoreAndRemove() {
  let defaults = freshDefaults()
  let preferences = DeviceSyncPreferences(defaults: defaults)
  #expect(preferences.get("h-reader:sync-account") == nil)
  preferences.set("h-reader:sync-account", "uid")
  #expect(DeviceSyncPreferences(defaults: defaults).get("h-reader:sync-account") == "uid")
  preferences.set("h-reader:sync-account", nil)
  #expect(preferences.get("h-reader:sync-account") == nil)
}
