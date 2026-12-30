import { siteUrl, sourceUrl } from "#lib/config.ts";
import { copy } from "#lib/copy.ts";

/** The landing page's title, which search results and link previews show. */
export const siteTitle = "Reader: a simple RSS reader with optional sync";

/** What the site is, for search results and link previews. */
export const siteDescription =
  "An RSS reader that keeps your feeds and articles on your device, with optional sync when you sign in with Google or Apple. Runs in desktop Chrome and on Android.";

/** The link-preview picture, 1200 by 630. */
export const ogImage = {
  url: `${siteUrl}/og.png`,
  width: 1200,
  height: 630,
  alt: "Reader: a simple RSS reader with optional sync",
} as const;

/** A page's absolute address; Pages serves `privacy.html` at `/privacy`, with no trailing slash. */
export function pageUrl(path: string): string {
  return `${siteUrl}/${path}`;
}

/** The title a page shows beyond the site: its own, with the app's name added when it lacks it. */
export function fullTitle(title: string): string {
  return title.includes(copy.appName) ? title : `${title} · ${copy.appName}`;
}

/** What the landing page tells search engines the app is. */
export const siteJsonLd = {
  "@context": "https://schema.org",
  "@type": "WebApplication",
  name: copy.appName,
  url: pageUrl(""),
  description: siteDescription,
  applicationCategory: "UtilitiesApplication",
  operatingSystem: "Windows, macOS, Linux, ChromeOS",
  browserRequirements: "Requires JavaScript and desktop Chrome",
  isAccessibleForFree: true,
  offers: { "@type": "Offer", price: "0", priceCurrency: "USD" },
  image: ogImage.url,
  sameAs: [sourceUrl],
  license: `${sourceUrl}/blob/main/LICENSE`,
} as const;
