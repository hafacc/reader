# apple/ — Reader for iPhone

- xcodegen: `project.yml` is the source; `Reader.xcodeproj` is generated and committed (Xcode Cloud
  builds it). Run `xcodegen generate --use-cache` after adding, moving or deleting a file or
  editing `project.yml`. CI pins xcodegen 2.46.0; generate with the same version.
- One app target and scheme, `Reader`, with `ReaderTests` (app-hosted). iOS 26, iPhone only, Swift
  6, warnings are errors. `App/Shared` compiles for every platform, `App/iOS` only for iOS (a
  `destinationFilters` entry), so an iPad or Mac destination can be added later.
- Bundle id `cc.hafa.reader`; team in `Config/Signing.xcconfig`; version in
  `Config/Versions.xcconfig` (one `MARKETING_VERSION[sdk=iphone*]` line, which `ios-cut.yml`
  rewrites). Xcode Cloud supplies the build number.
- Rules live in `ReaderCore` (ports of Android's `:core`, with the same tests against
  `../shared/fixtures`); the app only calls them. A behavior change goes to `shared/`, Android's
  `:core` and `ReaderCore` together. `ReaderSync` and `ReaderState` run on the main actor, as the
  Kotlin they port serializes on one dispatcher; heavy work leaves it inside the model.
- SwiftSoup holds a parent only weakly: keep the `Document` alive while walking up from an element
  you selected.
- Storage is SQLite through the system `SQLite3` module; Firebase (Auth, Firestore) is configured
  in code from `App/Shared/Sync/SyncConfig.swift`, never from a `GoogleService-Info.plist`. Values
  starting `PLACEHOLDER_` turn sign-in off.
- Package pins: commit both `ReaderCore/Package.resolved` and
  `Reader.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`; after changing a
  package, build once and commit what changed.
- Resources come from the repo, not copies: the fonts from `../android/app/src/main/res/font`, the
  policies from `../shared/policy`.
- iOS patterns, Reader's features: Mail-like navigation (feeds, list, article), swipe actions,
  system sheets and forms, controls in the bottom toolbar as the other apps put them at the bottom.
  Wording comes from `web/src/lib/copy.ts` through `App/Shared/Copy.swift`.
- The demo (`-demo`, debug only) uses made-up feeds at `example.com` and `example.org` only.
- Formatting: `swift format` with `.swift-format` (2 spaces, 100 columns). Lint, which must
  be clean: `swift format lint --recursive --strict App ReaderTests ReaderCore/Sources
  ReaderCore/Tests ReaderCore/Package.swift`; format with `swift format --in-place --recursive`
  and the same paths.
- Tests: `swift test` in `ReaderCore`, and the app's with `xcodebuild -project Reader.xcodeproj
  -scheme Reader -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test`.
- Check a change on the iPhone 18 Pro simulator, which other sessions share: build for
  `generic/platform=iOS Simulator`, then install, launch with `-demo -demoScreen <name>` and take
  a screenshot (`xcrun simctl io booted screenshot`). Never create, erase or shut down a
  simulator.
