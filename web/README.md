# Reader web

The Reader web app, live at [reader.hafa.cc](https://reader.hafa.cc/). It
runs in desktop Chrome with the [Reader extension](../extension), which
fetches its feeds.

```sh
cd ../shared && bun install   # the web app imports shared/src
cd ../web
bun install
bun dev      # http://localhost:5173
bun test
bun export   # static site in build/
```

`bun dev` talks to the unpacked "Reader (dev)" build of the extension
(`bun export` in `../extension`), a built site to the Web Store's, which
answers only reader.hafa.cc; so `bun preview` finds no extension.

Public settings (the extension's ids, the Firebase web config) are committed in
`src/lib/config.ts`; there are no environment variables. The privacy policy and
terms are plain pages in `src/routes/(policy)/`, built without script; the
delete account page there (`/delete`) is the one with script.
The app page is built as an empty shell, so `src/hooks.server.ts` writes its
title, description, link-preview tags and a no-script description into it.
`static/og.png` is the link-preview picture.
`bun scripts/icons.ts` regenerates `static/` icons from
`../design/icons/logo.svg` (needs rsvg-convert and ImageMagick).
