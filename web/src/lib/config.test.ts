import { expect, test } from "bun:test";
import devManifest from "../../../extension/manifest.dev.json" with {
  type: "json",
};
import {
  chromeWebStoreUrl,
  devExtensionId,
  extensionIdFor,
  storeExtensionId,
} from "./config.ts";

/** The id Chrome gives an extension with this `key`: its SHA-256's first 16 bytes, written in a to p. */
function idOf(key: string): string {
  const digest = new Bun.CryptoHasher("sha256")
    .update(Buffer.from(key, "base64"))
    .digest("hex");
  return Array.from(digest.slice(0, 32), (digit) =>
    String.fromCharCode("a".charCodeAt(0) + Number.parseInt(digit, 16)),
  ).join("");
}

test("the dev id is the one the dev manifest's key gives", () => {
  expect(devExtensionId).toBe(idOf(devManifest.key));
});

test("on the dev server the app talks to the development build", () => {
  expect(extensionIdFor(true)).toBe(devExtensionId);
});

test("outside the dev server the app talks to the store's extension", () => {
  expect(extensionIdFor(false)).toBe(storeExtensionId);
  expect(chromeWebStoreUrl).toEndWith(`/${storeExtensionId}`);
});
