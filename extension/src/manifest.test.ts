import { expect, test } from "bun:test";
import devManifest from "../manifest.dev.json" with { type: "json" };
import manifest from "../manifest.json" with { type: "json" };

const SITE = "https://reader.hafa.cc/*";

test("the dev build lets in the site and localhost under a name and key of its own", () => {
  expect(devManifest.externally_connectable.matches).toEqual([
    "http://localhost/*",
    SITE,
  ]);
  expect(devManifest.name).toBe("Reader (dev)");
  expect(devManifest.key).not.toBe("");
});

test("the store build lets in only the site and carries no key", () => {
  expect(manifest.externally_connectable.matches).toEqual([SITE]);
  expect(manifest.name).toBe("Reader");
  expect(manifest).not.toHaveProperty("key");
});
