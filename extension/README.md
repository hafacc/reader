# Reader Chrome extension

Fetches feeds for the Reader web app, which can't read most sites itself, and
checks them on a schedule in the background. No UI of its own; the page talks
to it with `chrome.runtime.sendMessage` (message types in
`../shared/src/protocol.ts`).

## Build

```sh
cd ../shared && bun install   # the extension imports shared/src
cd ../extension
bun install
bun export      # development build in dist/
bun lint        # type-check and biome
bun pack        # reader-extension.zip for the Web Store
bun icons       # icons/ from ../design/icons/logo.svg; needs rsvg-convert
```

## https only

The manifest's `content_security_policy` adds `upgrade-insecure-requests` to
the service worker, so when a feed redirects to `http://` Chrome asks for the
`https://` address instead and never sends the plain request. It covers only
the extension's own requests, needs no permission, and the final-address
check in `outcomeOf` stays as a backstop.

## Load unpacked

1. Open `chrome://extensions` and turn on **Developer mode**.
2. **Load unpacked** → pick `extension/dist`.
3. The card shows the extension as "Reader (dev)", with the **ID**
   `cgpafkjcjgfopjjjooccdcfkepmlpmjo`.

## The ID

The store version's ID is `ehmpednijaggcbpmjldkdookepbjindc`, the Chrome Web
Store listing's. An unpacked build, named "Reader (dev)", has its own ID,
`cgpafkjcjgfopjjjooccdcfkepmlpmjo`, fixed by the public key `manifest.dev.json`
carries as `key` (no private key is kept; an unpacked build needs none), so
both can be installed at once. The web app's dev server (`bun dev`) talks to
the dev ID, a built site to the store's, so `bun preview` finds no extension:
the store's answers only https://reader.hafa.cc. `bun export` merges
`manifest.dev.json` over `manifest.json`, adding that key, the name and
`http://localhost/*` to the pages that may message it; `bun pack` uploads
`manifest.json` as it is.
