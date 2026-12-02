/*
 * Public client config; safe to commit. Every visitor's browser receives
 * these values, and none of them grants anything on its own: Firestore's
 * rules (firebase/firestore.rules) are what protect the data. There are no
 * environment variables; change a value here.
 */

/** The Chrome extension's id, fixed by the `key` in `extension/manifest.json`. */
export const extensionId = "ehmpednijaggcbpmjldkdookepbjindc";

/** Support's email address. */
export const supportEmail = "support@reader.hafa.cc";

/** Where the web pages are, for links to them from the app. */
export const siteUrl = "https://reader.hafa.cc";

/** The issues on GitHub, where feedback goes. */
export const feedbackUrl = "https://github.com/hafacc/reader/issues";

/** The source code on GitHub. */
export const sourceUrl = "https://github.com/hafacc/reader";

/** The extension's Chrome Web Store listing page. */
export const chromeWebStoreUrl =
  "https://chromewebstore.google.com/detail/ehmpednijaggcbpmjldkdookepbjindc";

/** The Google Group whose members can test every hafa Android app. */
export const betaGroupUrl = "https://groups.google.com/g/hafa-beta";

/** The Android app's Google Play testing page, where a group member becomes a tester. */
export const playTestingUrl =
  "https://play.google.com/apps/testing/cc.hafa.reader";

/** What the Firebase SDK needs to reach a project. */
export interface FirebaseSettings {
  /** Web API key. */
  apiKey: string;
  /** Domain that hosts the sign-in helper. */
  authDomain: string;
  /** Project id. */
  projectId: string;
  /** Web app id. */
  appId: string;
}

/**
 * The Firebase web app's public config, from the Firebase console (Project
 * settings, General, Your apps).
 */
export const firebaseConfig: FirebaseSettings = {
  apiKey: "AIzaSyDvhp2F4uVXCL-BaN8WoJw-WEYxXnLn6WY",
  authDomain: "hafa-reader.firebaseapp.com",
  projectId: "hafa-reader",
  appId: "1:508750223929:web:40573d9ec3373a6d240be8",
};
