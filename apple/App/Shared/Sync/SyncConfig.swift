import Foundation

/// Public client config, safe to commit, mirroring `web/src/lib/config.ts` and Android's
/// `SyncConfig.kt`: none of these values grants anything on its own; Firestore's rules
/// (`firebase/firestore.rules`) protect the data. Change a value here.
///
/// The ids are the `hafa-reader` project's iOS app. A value starting `PLACEHOLDER_` counts as not
/// set (see `apple/README.md`, Sync setup); while any does, ``isSetUp`` is false and the app
/// offers no sign-in.
enum SyncConfig {
  /// The iOS app's Firebase API key (`API_KEY` in its `GoogleService-Info.plist`).
  static let apiKey = "AIzaSyCtnCfuuQhoyliMeDW4h4X7TTOt1HX-2pU"

  /// The iOS app's Firebase app id, `1:…:ios:…` (`GOOGLE_APP_ID`).
  static let applicationID = "1:508750223929:ios:f264f802114a4f14240be8"

  /// Firebase project id.
  static let projectID = "hafa-reader"

  /// The Firebase project's sender id, the number that starts the app id.
  static let gcmSenderID = "508750223929"

  /// The iOS OAuth client Google sign-in asks tokens of (`CLIENT_ID`), whose id tokens Firebase
  /// accepts since it is in the same project.
  static let iOSClientID =
    "508750223929-si14bq9e10mu9bp4srvppqgmfai9hd3c.apps.googleusercontent.com"

  /// Whether every id above is filled in.
  static var isSetUp: Bool {
    ![apiKey, applicationID, iOSClientID].contains { value in value.hasPrefix("PLACEHOLDER_") }
  }

  /// The issues on GitHub, where feedback goes.
  static let feedbackURL = URL(string: "https://github.com/hafacc/reader/issues")!

  /// The source code on GitHub.
  static let sourceURL = URL(string: "https://github.com/hafacc/reader")!

  /// The web app's site, where the policy and contact pages are.
  static let siteURL = URL(string: "https://reader.hafa.cc")!

  /// The support address.
  static let supportEmail = "support@reader.hafa.cc"
}
