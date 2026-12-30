// swift-tools-version: 6.2
import PackageDescription

// The iOS app's rules, ported from Android's `:core` (itself a port of `../../shared/src` and the
// web's sync), tested against `../../shared/fixtures`. Three modules, so each layer builds and tests
// on its own:
// - ReaderCore: feeds, dates, pictures, filters, sections, the schedule, fetching and discovery.
// - ReaderSync: the account's documents, merge rule and sync steps, behind protocols tests fake.
// - ReaderState: the reader's state rules (`ReaderModel`), which use both.
let package = Package(
  name: "ReaderCore",
  platforms: [.iOS(.v26), .macOS(.v26)],
  products: [
    .library(name: "ReaderCore", targets: ["ReaderCore", "ReaderSync", "ReaderState"])
  ],
  dependencies: [
    // HTML parsing for article bodies and feed discovery, as Android's :core uses jsoup.
    .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.14.5")
  ],
  targets: [
    .target(name: "ReaderCore", dependencies: ["SwiftSoup"]),
    .target(name: "ReaderSync", dependencies: ["ReaderCore"]),
    .target(name: "ReaderState", dependencies: ["ReaderCore", "ReaderSync"]),
    .testTarget(
      name: "ReaderCoreTests", dependencies: ["ReaderCore"],
      // links into the repo's shared/, whose files the build copies into the test bundle
      resources: [.copy("fixtures"), .copy("policy")]),
    .testTarget(name: "ReaderSyncTests", dependencies: ["ReaderCore", "ReaderSync"]),
    .testTarget(
      name: "ReaderStateTests", dependencies: ["ReaderCore", "ReaderSync", "ReaderState"]),
  ]
)
