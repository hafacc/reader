# Reader for iPhone

The Reader app for iPhone, in Swift and SwiftUI, iOS 26. It works on its own: it fetches feeds
itself and keeps everything on the device. Signing in with Google turns on sync with the web app,
Android and other devices, through the same Firebase project.

```
App/Shared/      Views, the app's model glue, SQLite storage, Firebase sync
App/iOS/         iOS-only code: Google sign-in, background checks, web views
App/Resources/   Asset catalog (icon, colors) and privacy manifest
Config/          Info.plist, xcconfigs (version, signing), icon script
ReaderCore/      Swift package: ports of Android's :core, tested against ../shared/fixtures
ReaderTests/     The app's own tests, run inside it
project.yml      xcodegen spec → Reader.xcodeproj (committed)
```

`ReaderCore` has three modules: `ReaderCore` (feeds, dates, pictures, filters, sections, the
schedule, fetching and discovery), `ReaderSync` (the account's documents, merge rule and sync
steps, behind protocols) and `ReaderState` (`ReaderModel`, the reader's state rules, and the
loading screen's `LoadGate`). The fonts come from `../android/app/src/main/res/font` and the
policies from `../shared/policy`, referenced in place. The icon is made from
`../design/icons/logo.svg` by `sh Config/make-icons.sh` (needs `rsvg-convert`).

## Build

Needs Xcode 26.2 or later and `xcodegen` (`brew install xcodegen`).

```sh
cd apple
# after adding, moving or deleting files, or editing project.yml
xcodegen generate --use-cache
# build and test the app (ReaderTests), or open Reader.xcodeproj and run the Reader scheme
xcodebuild -project Reader.xcodeproj -scheme Reader \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
# ReaderCore's tests
(cd ReaderCore && swift test)
# lint, strict; `swift format --in-place --recursive` with the same paths formats
swift format lint --recursive --strict App ReaderTests ReaderCore/Sources ReaderCore/Tests \
  ReaderCore/Package.swift
```

Package versions are pinned by the committed `Package.resolved` files (the app's in
`Reader.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/`, ReaderCore's in `ReaderCore/`).

## Try it without feeds or an account

Debug builds have a demo with made-up feeds: launch with `-demo`. A second argument,
`-demoScreen <name>`, opens a screen straight away:

```sh
xcrun simctl launch booted cc.hafa.reader -demo -demoScreen list
```

## Sync setup

Sync needs the iOS app's ids in `App/Shared/Sync/SyncConfig.swift`; until they are filled in
(they start `PLACEHOLDER_`), the app says sign-in isn't set up.

1. Firebase console, project `hafa-reader`, Project settings, Your apps, Add app, Apple: bundle id
   `cc.hafa.reader`, App Store id once the app has one. Download its `GoogleService-Info.plist`
   and copy `API_KEY` into `apiKey`, `GOOGLE_APP_ID` into `applicationID` and `CLIENT_ID` (the iOS
   OAuth client Firebase makes for the app, since Google sign-in is on) into `iOSClientID`. The
   plist itself isn't used; the app configures Firebase in code.
2. If `CLIENT_ID` is missing from the plist, make the client by hand: Google Cloud console,
   project `hafa-reader`, APIs & Services, Credentials, Create credentials, OAuth client ID, iOS,
   bundle id `cc.hafa.reader`.

Sign-in is Google's page in the system's sign-in sheet (the code flow with PKCE against the iOS
client, ending at its reversed client id), whose id token signs in to Firebase. It needs no
Google SDK and no server.

## Releases (Xcode Cloud)

The `ios-cut` workflow (or `cut` with its iOS box) tests the app, bumps `MARKETING_VERSION` in
`Config/Versions.xcconfig`, and pushes the bump with an `ios-v*` tag. Xcode Cloud archives the tag
and uploads it to TestFlight, supplying the build number; submitting for review is done in App
Store Connect. The workflow fails if Xcode Cloud doesn't start on the tag.

Set up once, by hand:

1. In Xcode, open `Reader.xcodeproj`, Integrate, Create Workflow, and grant Xcode Cloud access to
   the `hafacc/reader` repository on GitHub. With no app in App Store Connect yet, Xcode offers to
   create it (needs the App Manager, Admin or Account Holder role): bundle id `cc.hafa.reader`,
   which automatic signing registers, and SKU `reader` if it asks.
2. Workflow: start condition Tag Changes, tags beginning `ios-v`, in place of the default branch
   condition; Archive action, platform iOS, scheme `Reader`, deployment preparation TestFlight and
   App Store; post-action TestFlight Internal Testing to the team's group.
3. Commit the `Reader.xcodeproj/xcshareddata/xcodecloud/manifest.json` Xcode writes.

Regenerate and commit `Reader.xcodeproj` after every `project.yml` change: Xcode Cloud builds the
committed project, and CI (`.github/workflows/apple.yml`) fails when it is out of date.
