# Reader — project context

An RSS reader that works with no account: every client fetches feeds itself
and keeps everything on the device. Google or Apple sign-in (Firebase Auth) only turns
on sync through Firestore. No server code. The design, data model and sync
algorithm are in `PLAN.md`; read it before changing behavior.

## Layout

- `web/` — Svelte 5 single-page app (SvelteKit, Tailwind, bun), static on
  GitHub Pages at https://reader.hafa.cc. Needs the extension in desktop
  Chrome to fetch feeds.
- `extension/` — Chrome MV3 extension: fetches feeds and runs the per-feed
  schedule for the web app (`externally_connectable`). No UI.
- `android/` — Android Studio project: Kotlin + Compose, `:core` (JVM, ports
  of `shared/src` and the web's sync) + `:app`. Works on its own; signing
  in with Google or Apple turns on sync (Firebase settings in `SyncConfig.kt`, steps in
  `android/README.md`).
- `apple/` — the iPhone app: SwiftUI, iOS 26, XcodeGen (`project.yml`; the
  generated `Reader.xcodeproj` is committed, since Xcode Cloud builds it).
  `ReaderCore/` is a Swift package of ports of Android's `:core`, tested
  against `shared/fixtures`. Works on its own; signing in with Google or Apple turns on sync
  (settings in `App/Shared/Sync/SyncConfig.swift`, steps in `apple/README.md`).
  See `apple/CLAUDE.md`.
- `shared/` — TypeScript the web app and extension import directly, and
  fixtures every client's tests read. Install it first: its dependencies
  resolve from `shared/node_modules`.
- `firebase/` — Firestore rules and the manual setup steps; `firebase.json` at
  the root points into it.
- `design/icons/logo.svg` — the logo; the web and extension icons are made
  from it (`web/scripts/icons.ts`, `bun icons` in `extension/`).

## Conventions

- Public config (extension id, store page, Firebase web config) is committed
  in `web/src/lib/config.ts`, Android's Firebase config in
  `android/app/.../sync/SyncConfig.kt` and the iPhone app's in
  `apple/App/Shared/Sync/SyncConfig.swift`. No environment variables, no `.env`
  files.
- User-facing wording lives in `web/src/lib/copy.ts`.
- The phone web app, the Android app and the iPhone app stay at parity: a
  behavior change to one goes to the others in the same pass. The iPhone app
  follows iOS's own patterns and controls where Android follows Material's.
- The privacy policy and terms (`shared/policy/`, shown by the web pages and
  the Android and iPhone apps) must stay true:
  update them when what is fetched, stored or synced changes.
- Lint treats warnings as errors everywhere (`bun lint`, Android lint and
  Kotlin, Swift with `swift format lint --strict` in `apple/`).

## Gotchas

- `~/.gitignore` is `*`. Outside a repository Tailwind reads it and generates
  no utilities; if the built CSS lacks `.flex`, look there first.
- An unpacked extension build is "Reader (dev)", with its own id from the `key`
  in `extension/manifest.dev.json`, so it installs beside the store's; `bun dev`
  talks only to the dev id, a built site only to the store's
  (`extension/README.md`).
